-- ===========================================================================
-- PediHub — 101: O WHATSAPP DA LANCHONETE, CONECTADO PELA META
--
-- "O que eu quero é conectar o WhatsApp da lanchonete." Cada casa toca em
-- "Conectar WhatsApp" (Meu negócio → Notificações), entra com o Facebook,
-- escolhe o número da loja e lê um QR Code com o WhatsApp Business do
-- celular da loja (o "cadastro incorporado" da Meta, com a coexistência: o
-- app continua funcionando no celular). A partir daí os avisos do pedido
-- saem SOZINHOS, do número da própria casa: pedido aceito, saiu para
-- entrega, pronto para retirada e cancelado. A Meta cobra cada mensagem da
-- casa, no cartão dela; por isso a franquia do plano não vale aqui.
--
-- O PediHub é o "Provedor de tecnologia" da Meta: quem troca o código do
-- cadastro pelo token da casa, cria os modelos de mensagem na conta dela e
-- manda pela conta dela é a função `whatsapp-conectar` e o worker
-- `enviar-notificacoes` (supabase/functions/_wa/loja.js). O token da casa
-- mora AQUI, numa tabela que só o servidor lê: nenhuma função do painel
-- devolve o token.
--
--   1. whatsapp_lojas: a conexão de cada casa (a conta, o número, o token,
--      o estado, os modelos e quais avisos saem);
--   2. o painel lê sem o token (whatsapp_da_loja) e a gestão liga e desliga
--      cada aviso (whatsapp_avisos_gravar);
--   3. o servidor grava, lê e muda o estado (whatsapp_loja_*);
--   4. a fila da casa conectada (notificacao_proxima_loja): só os avisos do
--      pedido para o cliente, do número da casa; a fila de sempre
--      (notificacao_proxima) deixa de pegar os da casa conectada;
--   5. a franquia não segura a casa conectada (pode_enviar_tipo), e o que
--      sai pelo número da casa não conta nas mensagens do plano
--      (mensagens_no_mes);
--   6. "pedido novo" não vai para a casa conectada (seria o número dela
--      mandando para ele mesmo; o celular já toca pelo aviso no celular), e
--      o aviso desligado pela casa nem entra na fila (enfileirar_pedido);
--   7. o que saiu de cada pedido, para o cartão do pedido mostrar
--      "Avisado sozinho" (whatsapp_avisos_dos_pedidos).
--
-- Escondido no painel até a Meta aprovar o PediHub (WHATSAPP_LOJA_PRONTO no
-- app.html). Sem casa conectada, nada muda: a tabela fica vazia e todas as
-- funções de antes respondem igual.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

-- ── 1) A conexão de cada casa ───────────────────────────────────────────────
create table if not exists public.whatsapp_lojas (
  salao_id      uuid primary key references public.saloes(id) on delete cascade,
  waba_id       text not null check (waba_id ~ '^[0-9]{5,30}$'),
  phone_id      text not null check (phone_id ~ '^[0-9]{5,30}$'),
  telefone      text,                       -- como a Meta mostra: +55 11 98111-3310
  nome          text,                       -- o nome verificado do número
  token         text,                       -- ⚠ só o servidor lê
  pin           text,                       -- o PIN de duas etapas, quando o PediHub registrou o número
  coexistencia  boolean not null default false,  -- o WhatsApp Business continua no celular
  estado        text not null default 'ligado'
                check (estado in ('ligado','sem_cartao','erro')),
  erro          text,
  modelos       jsonb not null default '{}'::jsonb,   -- nome do modelo → status na Meta
  avisos        jsonb not null default
                '{"pedido_confirmado":true,"pedido_a_caminho":true,"pedido_pronto":true,"pedido_cancelado":true}'::jsonb,
  conectado_em  timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
alter table public.whatsapp_lojas enable row level security;
-- Sem política nenhuma: ninguém do painel lê a tabela. Só as funções abaixo.
revoke all on table public.whatsapp_lojas from public, anon, authenticated;

-- O que saiu pelo número da casa (para o cartão do pedido e para não contar na franquia).
alter table public.notificacoes add column if not exists pela_loja boolean not null default false;

-- Os quatro avisos do pedido para o cliente: os únicos que saem pelo número da casa.
create or replace function public.avisos_da_loja()
returns text[] language sql immutable set search_path = public as $$
  select array['pedido_confirmado','pedido_a_caminho','pedido_pronto','pedido_cancelado']
$$;

create or replace function public.whatsapp_conectado(p_salao uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.whatsapp_lojas w
                  where w.salao_id = p_salao and w.estado = 'ligado' and w.token is not null)
$$;
revoke all on function public.whatsapp_conectado(uuid) from public, anon, authenticated;

-- ── 2) O painel ─────────────────────────────────────────────────────────────
/* A equipe vê o estado (sem o token). Não conectada: {conectado:false}. */
create or replace function public.whatsapp_da_loja(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare w public.whatsapp_lojas;
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  select * into w from public.whatsapp_lojas where salao_id = p_salao;
  if w.salao_id is null then return jsonb_build_object('conectado', false); end if;
  return jsonb_build_object(
    'conectado', true, 'estado', w.estado, 'erro', w.erro,
    'telefone', w.telefone, 'nome', w.nome, 'coexistencia', w.coexistencia,
    'modelos', w.modelos, 'avisos', w.avisos, 'conectadoEm', w.conectado_em,
    'noMes', (select count(*) from public.notificacoes n
               where n.salao_id = p_salao and n.pela_loja
                 and n.status in ('enviado','entregue','lido')
                 and n.enviado_em >= date_trunc('month', now())));
end $$;

/* Quem pode conectar e desconectar: dono ou quem administra. */
create or replace function public.whatsapp_posso_conectar(p_salao uuid)
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Só o dono ou quem administra conecta o WhatsApp.' using errcode = 'insufficient_privilege';
  end if;
  return true;
end $$;

/* A gestão liga e desliga cada aviso. Só os quatro, só verdadeiro ou falso. */
create or replace function public.whatsapp_avisos_gravar(p_salao uuid, p_avisos jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v jsonb := '{}'::jsonb; k text;
begin
  perform public.whatsapp_posso_conectar(p_salao);
  foreach k in array public.avisos_da_loja() loop
    if jsonb_typeof(p_avisos -> k) = 'boolean' then v := v || jsonb_build_object(k, p_avisos -> k); end if;
  end loop;
  update public.whatsapp_lojas
     set avisos = avisos || v, atualizado_em = now()
   where salao_id = p_salao
  returning avisos into v;
  if v is null then raise exception 'O WhatsApp desta casa não está conectado.' using errcode = 'check_violation'; end if;
  return v;
end $$;

/* O que saiu pelo número da casa nos pedidos das últimas horas: o cartão do
   pedido mostra "Avisado sozinho" no lugar do botão. Casa sem conexão: []. */
create or replace function public.whatsapp_avisos_dos_pedidos(p_salao uuid, p_horas int default 24)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from public.whatsapp_lojas where salao_id = p_salao) then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('pedido', n.pedido_id, 'tipo', n.tipo, 'status', n.status,
             'enviadoEm', n.enviado_em, 'erro', n.erro_msg) order by n.quando)
      from public.notificacoes n
     where n.salao_id = p_salao and n.pedido_id is not null
       and n.tipo = any (public.avisos_da_loja())
       and (n.pela_loja or n.status in ('pendente','enviando'))
       and n.quando > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 72)))), '[]'::jsonb);
end $$;

-- ── 3) O servidor (função whatsapp-conectar) ────────────────────────────────
create or replace function public.whatsapp_loja_gravar(
  p_salao uuid, p_waba text, p_phone text, p_telefone text, p_nome text,
  p_token text, p_coexistencia boolean, p_pin text, p_modelos jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  if coalesce(p_token, '') = '' then
    raise exception 'Faltou o token da Meta.' using errcode = 'check_violation';
  end if;
  insert into public.whatsapp_lojas as w
    (salao_id, waba_id, phone_id, telefone, nome, token, coexistencia, pin, modelos)
  values (p_salao, p_waba, p_phone, left(p_telefone, 40), left(p_nome, 120), p_token,
          coalesce(p_coexistencia, false), p_pin, coalesce(p_modelos, '{}'::jsonb))
  on conflict (salao_id) do update
     set waba_id = excluded.waba_id, phone_id = excluded.phone_id,
         telefone = excluded.telefone, nome = excluded.nome, token = excluded.token,
         coexistencia = excluded.coexistencia, pin = coalesce(excluded.pin, w.pin),
         modelos = excluded.modelos, estado = 'ligado', erro = null,
         conectado_em = case when w.phone_id = excluded.phone_id then w.conectado_em else now() end,
         atualizado_em = now();
end $$;

create or replace function public.whatsapp_loja_ler(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('waba', w.waba_id, 'phone', w.phone_id, 'token', w.token, 'pin', w.pin,
           'estado', w.estado, 'modelos', w.modelos, 'telefone', w.telefone, 'nome', w.nome)
    from public.whatsapp_lojas w where w.salao_id = p_salao
$$;

/* Os modelos conferidos na Meta. Com p_religar, a casa que estava parada
   (sem cartão, ou com erro) volta a mandar: é o "Conferir de novo" do painel. */
create or replace function public.whatsapp_loja_modelos(p_salao uuid, p_modelos jsonb, p_religar boolean default false)
returns void language sql security definer set search_path = public as $$
  update public.whatsapp_lojas
     set modelos = coalesce(p_modelos, modelos),
         estado = case when p_religar then 'ligado' else estado end,
         erro   = case when p_religar then null else erro end,
         atualizado_em = now()
   where salao_id = p_salao
$$;

create or replace function public.whatsapp_loja_estado(p_salao uuid, p_estado text, p_erro text)
returns void language sql security definer set search_path = public as $$
  update public.whatsapp_lojas
     set estado = p_estado, erro = left(p_erro, 300), atualizado_em = now()
   where salao_id = p_salao and p_estado in ('ligado','sem_cartao','erro')
$$;

create or replace function public.whatsapp_loja_desligar(p_salao uuid)
returns void language sql security definer set search_path = public as $$
  delete from public.whatsapp_lojas where salao_id = p_salao
$$;

-- ── 4) A fila da casa conectada ─────────────────────────────────────────────
/* O mesmo desenho da fila de sempre (22): toma, marca 'enviando' com prazo, e
   o resultado volta por notificacao_resultado. Só os quatro avisos do
   cliente, só da casa ligada, só os avisos que a casa deixou ligados. Leva
   junto o número e o token da casa: quem chama é o worker, como service_role. */
/* ⚠ UMA VERSÃO SÓ. O 102 troca esta por (p_lote, p_salao). Colar o 101 de
   novo depois dele deixaria as duas, e a chamada do worker (só p_lote) ficaria
   ambígua: a fila da casa parava. Volta a esta, e o 102 colado de novo põe a
   completa no lugar. */
drop function if exists public.notificacao_proxima_loja(int, uuid);
create or replace function public.notificacao_proxima_loja(p_lote int default 1)
returns table (id uuid, salao_id uuid, destino text, corpo text, tipo text,
               modelo text, variaveis jsonb, phone_id text, token text)
language plpgsql security definer set search_path = public as $$
begin
  update public.notificacoes n
     set status = 'cancelado', motivo = 'venceu antes de ser enviada'
    from public.whatsapp_lojas w
   where w.salao_id = n.salao_id and n.status = 'pendente'
     and n.quando < now() - interval '6 hours';

  update public.notificacoes n
     set status = 'falhou', erro_codigo = 'sem_resposta',
         erro_msg = 'O envio começou e o servidor não respondeu. Não dá para '
                 || 'saber se chegou, por isso não foi repetida.'
    from public.whatsapp_lojas w
   where w.salao_id = n.salao_id and n.status = 'enviando' and n.pela_loja
     and coalesce(n.proxima_em, n.quando + interval '1 hour') < now();

  return query
  with alvo as (
    select n.id
      from public.notificacoes n
      join public.whatsapp_lojas w on w.salao_id = n.salao_id
     where n.status = 'pendente'
       and n.quando <= now()
       and (n.proxima_em is null or n.proxima_em <= now())
       and n.tipo = any (public.avisos_da_loja())
       and w.estado = 'ligado' and w.token is not null
       and coalesce((w.avisos ->> n.tipo)::boolean, true)
     order by n.quando
     limit greatest(1, p_lote)
     for update of n skip locked)
  update public.notificacoes n
     set status = 'enviando', tentativas = n.tentativas + 1,
         proxima_em = now() + interval '10 minutes', pela_loja = true
    from alvo, public.whatsapp_lojas w
   where n.id = alvo.id and w.salao_id = n.salao_id
  returning n.id, n.salao_id, n.destino, n.corpo, n.tipo, n.modelo, n.variaveis, w.phone_id, w.token;
end $$;

/* A fila de sempre (22), igual, menos a casa conectada: o aviso dela sai
   pelo número dela, e não pelo número central. */
create or replace function public.notificacao_proxima(p_lote int default 1)
returns table (id uuid, salao_id uuid, destino text, corpo text, tipo text,
               modelo text, variaveis jsonb)
language plpgsql security definer set search_path = public as $$
begin
  update public.notificacoes
     set status = 'cancelado', motivo = 'venceu antes de ser enviada'
   where status = 'pendente' and quando < now() - interval '6 hours';

  update public.notificacoes n
     set status = 'cancelado', motivo = 'o horário já passou'
    from public.agendamentos a
   where n.status = 'pendente'
     and n.tipo in ('confirmacao', 'lembrete', 'novo', 'lembrete_equipe')
     and n.agendamento_id = a.id
     and a.inicio <= now();

  update public.notificacoes
     set status = 'falhou', erro_codigo = 'sem_resposta',
         erro_msg = 'O envio começou e o servidor não respondeu. Não dá para '
                 || 'saber se chegou — por isso não foi repetida, para não '
                 || 'mandar duas vezes.'
   where status = 'enviando'
     and coalesce(proxima_em, quando + interval '1 hour') < now();

  return query
  with alvo as (
    select n.id
      from public.notificacoes n
     where n.status = 'pendente'
       and n.quando <= now()
       and (n.proxima_em is null or n.proxima_em <= now())
       and public.pode_enviar_tipo(n.salao_id, n.tipo)
       -- A casa que conectou o WhatsApp (mesmo parada, sem cartão) nunca sai pelo número central.
       and not (n.tipo = any (public.avisos_da_loja())
                and exists (select 1 from public.whatsapp_lojas w where w.salao_id = n.salao_id))
       and not (n.agendamento_id is not null
                and n.quando > now() - interval '1 minute'
                and not exists (select 1 from public.agendamento_servicos s
                                 where s.agendamento_id = n.agendamento_id))
     order by n.quando
     limit greatest(1, p_lote)
     for update skip locked)
  update public.notificacoes n
     set status = 'enviando', tentativas = n.tentativas + 1,
         proxima_em = now() + interval '10 minutes', pela_loja = false
    from alvo
   where n.id = alvo.id
  returning n.id, n.salao_id, n.destino, n.corpo, n.tipo,
            n.modelo, n.variaveis;
end $$;

-- ── 5) A franquia não segura a casa conectada, e o que ela manda não conta ──
create or replace function public.pode_enviar_tipo(p_salao uuid, p_tipo text)
returns boolean language sql stable security definer set search_path = public as $$
  select case
    when p_tipo = any (public.avisos_da_loja()) and public.whatsapp_conectado(p_salao) then true
    when p_tipo like 'crediario%'
      then coalesce(public.recurso_bool(p_salao, 'crediario'), false)
           and public.crediario_mensagens_no_mes(p_salao) < public.crediario_teto_mensagens(p_salao)
    when public.teto_mensagens(p_salao) is null then true
    when p_tipo in ('confirmacao', 'lembrete', 'pedido_confirmado',
                    'pedido_a_caminho', 'pedido_pronto', 'pedido_cancelado',
                    'pacote_renovar', 'pacote_pagamento', 'pacote_agenda', 'remarcado')
      then public.mensagens_no_mes(p_salao) < public.teto_mensagens(p_salao)
    else public.mensagens_no_mes(p_salao) < public.teto_mensagens_salao(p_salao)
  end
$$;

create or replace function public.mensagens_no_mes(p_salao uuid)
returns int language sql stable security definer set search_path = public as $$
  with mes as (select c.ini from public.ciclo_mensagens(p_salao) c)
  select ((select count(*)
             from public.notificacoes n, mes
            where n.salao_id = p_salao
              and n.status in ('enviado','entregue','lido')
              and n.enviado_em >= mes.ini
              and n.tipo not like 'crediario%'
              and not n.pela_loja)
        + (select count(*)
             from public.campanha_destinatarios d, mes
            where d.salao_id = p_salao
              and d.status = 'enviado'
              and d.enviado_em >= mes.ini))::int
$$;

-- ── 6) O que entra na fila (o do 37, mais as duas regras da casa conectada) ─
create or replace function public.enfileirar_pedido(p_pedido uuid, p_tipo text, p_destino text)
returns void language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido;
  if v.id is null or coalesce(public.so_digitos(p_destino), '') = ''
     or length(public.so_digitos(p_destino)) < 10 then
    return;
  end if;
  -- A casa conectada não recebe "pedido novo" do próprio número.
  if p_tipo = 'pedido_novo' and public.whatsapp_conectado(v.salao_id) then return; end if;
  -- O aviso que a casa desligou nem entra na fila.
  if exists (select 1 from public.whatsapp_lojas w
              where w.salao_id = v.salao_id and (w.avisos ->> p_tipo)::boolean is false) then
    return;
  end if;
  insert into public.notificacoes
    (salao_id, tipo, destino, cliente_id, pedido_id, quando, corpo, modelo, variaveis, chave)
  values (v.salao_id, p_tipo, public.so_digitos(p_destino),
          case when p_tipo = 'pedido_novo' then null else v.cliente_id end,
          v.id, now(), public.texto_pedido(v.id, p_tipo),
          public.modelo_de(p_tipo), public.variaveis_pedido(v.id, p_tipo),
          p_tipo || ':' || v.id)
  on conflict (salao_id, chave) do nothing;
end $$;

-- ── As portas ───────────────────────────────────────────────────────────────
revoke all on function public.whatsapp_da_loja(uuid) from public, anon;
revoke all on function public.whatsapp_posso_conectar(uuid) from public, anon;
revoke all on function public.whatsapp_avisos_gravar(uuid, jsonb) from public, anon;
revoke all on function public.whatsapp_avisos_dos_pedidos(uuid, int) from public, anon;
grant execute on function public.whatsapp_da_loja(uuid) to authenticated;
grant execute on function public.whatsapp_posso_conectar(uuid) to authenticated;
grant execute on function public.whatsapp_avisos_gravar(uuid, jsonb) to authenticated;
grant execute on function public.whatsapp_avisos_dos_pedidos(uuid, int) to authenticated;

revoke all on function public.whatsapp_loja_gravar(uuid, text, text, text, text, text, boolean, text, jsonb) from public, anon, authenticated;
revoke all on function public.whatsapp_loja_ler(uuid) from public, anon, authenticated;
revoke all on function public.whatsapp_loja_modelos(uuid, jsonb, boolean) from public, anon, authenticated;
revoke all on function public.whatsapp_loja_estado(uuid, text, text) from public, anon, authenticated;
revoke all on function public.whatsapp_loja_desligar(uuid) from public, anon, authenticated;
revoke all on function public.notificacao_proxima_loja(int) from public, anon, authenticated;
revoke all on function public.notificacao_proxima(int) from public, anon, authenticated;
revoke all on function public.pode_enviar_tipo(uuid, text) from public, anon, authenticated;
revoke all on function public.enfileirar_pedido(uuid, text, text) from public, anon, authenticated;
grant execute on function public.whatsapp_loja_gravar(uuid, text, text, text, text, text, boolean, text, jsonb) to service_role;
grant execute on function public.whatsapp_loja_ler(uuid) to service_role;
grant execute on function public.whatsapp_loja_modelos(uuid, jsonb, boolean) to service_role;
grant execute on function public.whatsapp_loja_estado(uuid, text, text) to service_role;
grant execute on function public.whatsapp_loja_desligar(uuid) to service_role;
grant execute on function public.notificacao_proxima_loja(int) to service_role;
grant execute on function public.notificacao_proxima(int) to service_role;
revoke all on function public.mensagens_no_mes(uuid) from public, anon, authenticated;
grant execute on function public.mensagens_no_mes(uuid) to service_role;
revoke all on function public.avisos_da_loja() from public, anon, authenticated;
