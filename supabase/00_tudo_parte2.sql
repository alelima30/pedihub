-- ===========================================================================
-- PediHub — INSTALAÇÃO COMPLETA, PARTE 2 DE 2
--
-- O 00_tudo.sql ficou grande demais para o SQL Editor do Supabase, então ele
-- vai em duas partes. É o mesmo conteúdo, na mesma ordem.
--
--   1. Cole a PARTE 1 inteira no SQL Editor e clique em Run.
--   2. Depois cole a PARTE 2 inteira e clique em Run.
--   3. Por fim, rode o CONFERIR.sql.
--
-- Pode rodar de novo quantas vezes precisar: nada é apagado.
-- ===========================================================================

-- A TRAVA DOS ACENTOS (a mesma do 00_tudo.sql). O aviso e escrito sem acento
-- de proposito: ele precisa sair legivel justamente quando os acentos
-- chegaram trocados.
do $$
begin
  if encode(convert_to('ã', 'UTF8'), 'hex') <> 'c3a3' then
    raise exception 'PAREI SEM GRAVAR NADA: os acentos deste arquivo chegaram trocados (arquivo aberto com a codificacao errada). Abra a parte 2 pelo link do GitHub (raw), copie tudo e cole de novo.';
  end if;
end $$;


-- ###########################################################################
-- ## 37_pedidos.sql
-- ###########################################################################

-- ===========================================================================
-- 37_pedidos.sql — o modo Pedidos: restaurante, pizzaria, lanchonete
--
-- O pedido: "se for um restaurante? fosse fazer pedido não teria que mudar
-- invés de agendar e ser pedido? ... no pedido tem que a pessoa faça a
-- confirmação". Escolhida a versão completa: o pedido fica GRAVADO, o
-- estabelecimento acompanha numa tela (Recebido → Em preparo → Saiu para
-- entrega → Entregue), a cliente recebe a confirmação no WhatsApp quando ele
-- aceita, com taxa de entrega por bairro e pagamento na entrega.
--
-- ── ⚠ ISTO NÃO MEXE NA LOJA QUE JÁ EXISTE ──────────────────────────────────
-- A loja do restaurante (25_loja) continua exatamente como era: carrinho no
-- navegador e o texto indo pelo WhatsApp DA CLIENTE, sem gravar nada. O modo
-- Pedidos vale só para o tipo `restaurante`, e usa o MESMO cadastro de
-- produtos — no restaurante eles são o cardápio.
--
-- ── ⚠ O PREÇO É O DO BANCO, NUNCA O DA TELA ───────────────────────────────
-- A página manda só QUAIS itens e QUANTOS. Preço, subtotal, taxa de entrega,
-- pedido mínimo e total são calculados aqui, a partir do cadastro. Um carrinho
-- adulterado no navegador ("pizza a R$ 0,01") não muda um centavo do que fica
-- gravado. Regra da casa: valor financeiro não depende do frontend.
--
-- ── E A MENSAGEM SAI PELA FILA, NO SERVIDOR ───────────────────────────────
-- Aceitar, sair para entrega, ficar pronto e cancelar põem UMA linha na fila
-- `notificacoes` (21), com o modelo aprovado e as variáveis — e quem manda é
-- o worker `enviar-notificacoes`, com a cota do plano conferida lá. Nada sai
-- do navegador, e sem a conta da Meta ligada a linha fica "pendente", que é
-- a verdade. Os textos dos modelos novos estão no MODELOS.md.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O TIPO NOVO
-- O `check` do 01_schema só vale para quem instala do zero (é de um `create
-- table if not exists`). Aqui ele é refeito com o restaurante incluído.
-- ---------------------------------------------------------------------------
alter table public.saloes drop constraint if exists saloes_tipo_check;
alter table public.saloes add constraint saloes_tipo_check
  check (tipo in ('salao','barbearia','estetica','manicure',
                  'clinica','tatuagem','pet','outro','restaurante'));

-- ---------------------------------------------------------------------------
-- 2) AS TABELAS
-- ---------------------------------------------------------------------------
create table if not exists public.pedidos (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  -- 1, 2, 3... por estabelecimento (contadores, como a comanda).
  numero        bigint not null,
  -- A ficha da cliente no estabelecimento, quando deu para achar ou criar.
  -- Nome e telefone ficam TAMBÉM aqui: o pedido diz quem pediu mesmo que a
  -- ficha seja apagada ou que o plano não comporte ficha nova.
  cliente_id    uuid references public.clientes(id) on delete set null,
  nome          text not null,
  telefone      text not null,
  tipo_entrega  text not null check (tipo_entrega in ('entrega','retirada')),
  -- { rua, numero, complemento, bairro, referencia } — só na entrega.
  endereco      jsonb,
  bairro        text,
  subtotal      numeric(10,2) not null check (subtotal >= 0),
  taxa_entrega  numeric(10,2) not null default 0 check (taxa_entrega >= 0),
  total         numeric(10,2) not null check (total >= 0),
  pagamento     text not null check (pagamento in ('pix','dinheiro','cartao')),
  troco_para    numeric(10,2) check (troco_para is null or troco_para >= 0),
  observacao    text,
  status        text not null default 'recebido'
                check (status in ('recebido','em_preparo','saiu','pronto',
                                  'entregue','cancelado')),
  motivo        text,
  cancelado_por text check (cancelado_por in ('cliente','casa')),
  -- O segredo da cliente para acompanhar e cancelar, como o do agendamento:
  -- quem tem o token é quem pediu. O id nunca vai para a página.
  token         uuid not null default gen_random_uuid(),
  criado_em     timestamptz not null default now(),
  aceito_em     timestamptz,
  saiu_em       timestamptz,
  pronto_em     timestamptz,
  entregue_em   timestamptz,
  cancelado_em  timestamptz,
  unique (salao_id, numero)
);
create unique index if not exists ux_pedido_token on public.pedidos(token);
create index if not exists ix_pedido_salao on public.pedidos(salao_id, criado_em desc);
create index if not exists ix_pedido_aberto on public.pedidos(salao_id, status)
  where status not in ('entregue','cancelado');
create index if not exists ix_pedido_telefone on public.pedidos(salao_id, telefone)
  where status = 'recebido';

create table if not exists public.pedido_itens (
  id          uuid primary key default gen_random_uuid(),
  pedido_id   uuid not null references public.pedidos(id) on delete cascade,
  -- `set null`: tirar um item do cardápio não apaga o histórico do pedido.
  produto_id  uuid references public.produtos(id) on delete set null,
  -- Nome e preço COPIADOS na hora do pedido: mudar o cardápio amanhã não
  -- reescreve o que a cliente pediu hoje.
  nome        text not null,
  preco       numeric(10,2) not null check (preco >= 0),
  quantidade  int not null check (quantidade between 1 and 99),
  observacao  text,
  ordem       smallint not null default 1
);
create index if not exists ix_pedido_item on public.pedido_itens(pedido_id);

alter table public.pedidos enable row level security;
alter table public.pedidos force row level security;
alter table public.pedido_itens enable row level security;
alter table public.pedido_itens force row level security;

/* Quem LÊ: a equipe do estabelecimento. Quem ESCREVE: ninguém por aqui — o
   pedido nasce no `fazer_pedido()` e muda de estado no
   `mudar_status_pedido()`, que conferem tudo. Uma tela que pudesse gravar o
   total direto seria uma tela que decide o preço. */
drop policy if exists pedidos_ler on public.pedidos;
create policy pedidos_ler on public.pedidos for select to authenticated
  using ( public.e_equipe(salao_id) );
drop policy if exists pedido_itens_ler on public.pedido_itens;
create policy pedido_itens_ler on public.pedido_itens for select to authenticated
  using ( exists (select 1 from public.pedidos p
                   where p.id = pedido_id and public.e_equipe(p.salao_id)) );
revoke all on public.pedidos, public.pedido_itens from anon, authenticated;
grant select on public.pedidos, public.pedido_itens to authenticated;

-- ---------------------------------------------------------------------------
-- 3) AS MENSAGENS DO PEDIDO NA FILA
-- ---------------------------------------------------------------------------
alter table public.notificacoes
  add column if not exists pedido_id uuid references public.pedidos(id) on delete cascade;
create index if not exists ix_notif_pedido on public.notificacoes(pedido_id)
  where pedido_id is not null;

/* ⚠ A MESMA LISTA ESTÁ NO 21_notificacoes. Lá ela é refeita a cada colagem do
   00_tudo — e, se lá faltassem os tipos do pedido, colar de novo num banco
   que já tem mensagem de pedido estouraria no `add constraint` (a trava
   confere as linhas que já existem). As duas listas andam juntas. */
alter table public.notificacoes drop constraint if exists notificacoes_tipo_check;
alter table public.notificacoes add constraint notificacoes_tipo_check
  check (tipo in ('confirmacao','lembrete','resumo','novo','lembrete_equipe',
                  'pedido_novo','pedido_confirmado','pedido_a_caminho',
                  'pedido_pronto','pedido_cancelado',
                  -- O pacote (45_pacote_mensagens.sql): o aviso de que está
                  -- acabando e o lembrete do pagamento a receber.
                  'pacote_renovar','pacote_pagamento','pacote_agenda'));

/* O modelo aprovado na Meta, por tipo — a lista inteira, porque esta função
   substitui a do 21 (a de número maior vale). Com o sufixo `_pagamento` dos
   quatro que falam de um agendamento, quando a plataforma ligou os modelos
   com a forma de pagamento (21, `mensagens_com_pagamento()`). */
create or replace function public.modelo_de(p_tipo text)
returns text language sql stable set search_path = public as $$
  select case p_tipo
    when 'confirmacao'       then 'pedihub_confirmacao'
    when 'lembrete'          then 'pedihub_lembrete'
    when 'novo'              then 'pedihub_aviso_profissional'
    when 'resumo'            then 'pedihub_agenda_hoje'
    when 'lembrete_equipe'   then 'pedihub_lembrete_equipe'
    -- Os do pedido (37). Texto e ordem das variáveis no MODELOS.md.
    when 'pedido_novo'       then 'pedihub_pedido_novo'
    when 'pedido_confirmado' then 'pedihub_pedido_confirmado'
    when 'pedido_a_caminho'  then 'pedihub_pedido_a_caminho'
    when 'pedido_pronto'     then 'pedihub_pedido_pronto'
    when 'pedido_cancelado'  then 'pedihub_pedido_cancelado'
    -- Os do pacote (45). Só saem com o interruptor da plataforma ligado.
    -- A última sessão (tipo `pacote_renovar`, o nome antigo do aviso): o
    -- `pedihub_pacote_renovacao` a Meta aprovou como Marketing, e categoria
    -- não se troca. O de pagamento não sai mais (45), mas o nome fica aqui.
    when 'pacote_renovar'    then 'pedihub_pacote_ultima_sessao'
    when 'pacote_pagamento'  then 'pedihub_pacote_pagamento'
    when 'pacote_agenda'     then 'pedihub_pacote_agenda'
  end
  || case when p_tipo in ('confirmacao', 'lembrete', 'novo', 'lembrete_equipe')
               and public.mensagens_com_pagamento()
          -- A confirmação se chama _valor1: o _pagamento dela a Meta passou
          -- para Marketing, e categoria não se troca depois (MODELOS.md). O
          -- "1" é o nome com que ela foi aprovada na Meta.
          then case when p_tipo = 'confirmacao' then '_valor1' else '_pagamento' end
          else '' end
$$;

/* A cota por tipo (22_cotas), com os do pedido no lugar certo: os que vão
   para a CLIENTE seguem até o teto do plano, como a confirmação e o lembrete;
   o aviso para o estabelecimento para antes, nos 90%, como os do restaurante. */
create or replace function public.pode_enviar_tipo(p_salao uuid, p_tipo text)
returns boolean language sql stable security definer set search_path = public as $$
  select case
    when public.teto_mensagens(p_salao) is null then true
    when p_tipo in ('confirmacao', 'lembrete', 'pedido_confirmado',
                    'pedido_a_caminho', 'pedido_pronto', 'pedido_cancelado',
                    'pacote_renovar', 'pacote_pagamento', 'pacote_agenda')
      then public.mensagens_no_mes(p_salao) < public.teto_mensagens(p_salao)
    else public.mensagens_no_mes(p_salao) < public.teto_mensagens_salao(p_salao)
  end
$$;
revoke all on function public.pode_enviar_tipo(uuid, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4) A CONFIGURAÇÃO DOS PEDIDOS
-- Mora em `saloes.cfg.pedidos`, como o resto das escolhas do estabelecimento:
--   { aceitando, entrega, retirada, taxaPadrao, taxas:[{bairro,taxa}],
--     minimo, tempo, pagamentos:[pix,dinheiro,cartao], avisarCliente,
--     avisarCasa }
-- Cada chave ausente tem o padrão de quem acabou de abrir: recebendo,
-- entrega e retirada, sem taxa, sem mínimo, as três formas de pagamento e os
-- dois avisos ligados.
-- ---------------------------------------------------------------------------
create or replace function public.cfg_pedidos(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'aceitando', coalesce((p->>'aceitando')::boolean, true),
    'entrega',   coalesce((p->>'entrega')::boolean, true),
    'retirada',  coalesce((p->>'retirada')::boolean, true),
    'taxaPadrao', greatest(coalesce(case when p->>'taxaPadrao' ~ '^[0-9]+([.][0-9]+)?$'
                                         then (p->>'taxaPadrao')::numeric end, 0), 0),
    'taxas', coalesce((select jsonb_agg(jsonb_build_object(
                         'bairro', btrim(t->>'bairro'),
                         'taxa', greatest(coalesce(case when t->>'taxa' ~ '^[0-9]+([.][0-9]+)?$'
                                                        then (t->>'taxa')::numeric end, 0), 0)))
                         from jsonb_array_elements(case when jsonb_typeof(p->'taxas') = 'array'
                                                        then p->'taxas' else '[]'::jsonb end) t
                        where coalesce(btrim(t->>'bairro'), '') <> ''), '[]'::jsonb),
    'minimo', greatest(coalesce(case when p->>'minimo' ~ '^[0-9]+([.][0-9]+)?$'
                                     then (p->>'minimo')::numeric end, 0), 0),
    'tempo', nullif(left(btrim(coalesce(p->>'tempo', '')), 40), ''),
    'pagamentos', coalesce((select jsonb_agg(x) from jsonb_array_elements_text(
                              case when jsonb_typeof(p->'pagamentos') = 'array'
                                   then p->'pagamentos' else '[]'::jsonb end) x
                             where x in ('pix','dinheiro','cartao')),
                           '["pix","dinheiro","cartao"]'::jsonb),
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true))
  from (select case when jsonb_typeof(s.cfg->'pedidos') = 'object'
                    then s.cfg->'pedidos' else '{}'::jsonb end as p
          from public.saloes s where s.id = p_salao) x
$$;
revoke all on function public.cfg_pedidos(uuid) from public, anon, authenticated;

/* "HH:MM" em minutos — a mesma conta do funcionamento.js, com o fechamento
   "00:00" querendo dizer meia-noite (1440). */
create or replace function public.minutos_do_dia(p_hora text, p_fim boolean)
returns int language sql immutable set search_path = public as $$
  select case when coalesce(p_hora, '') ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    then case when p_fim and p_hora = '00:00' then 1440
              else split_part(p_hora, ':', 1)::int * 60 + split_part(p_hora, ':', 2)::int end
  end
$$;

/* Aberto agora, pelo horário de funcionamento do estabelecimento, no fuso
   DELE. Sem horário cadastrado vale aberto: quem nunca preencheu não pode
   ficar sem pedido por isso — o interruptor "Recebendo pedidos" do painel é
   que fecha à mão. */
create or replace function public.aberto_agora(p_salao uuid)
returns boolean language plpgsql stable security definer set search_path = public as $$
declare
  v_func  jsonb;
  v_fuso  text;
  v_agora timestamp;
  v_min   int;
  v_per   jsonb;
begin
  select case when jsonb_typeof(s.cfg->'funcionamento') = 'object' then s.cfg->'funcionamento' end,
         coalesce(s.fuso, 'America/Sao_Paulo')
    into v_func, v_fuso
    from public.saloes s where s.id = p_salao;
  if v_func is null or not exists (
       select 1 from jsonb_each(v_func) d
        where jsonb_typeof(d.value) = 'array' and jsonb_array_length(d.value) > 0) then
    return true;
  end if;
  v_agora := now() at time zone v_fuso;
  v_min := extract(hour from v_agora)::int * 60 + extract(minute from v_agora)::int;
  for v_per in
    select value from jsonb_array_elements(case
      when jsonb_typeof(v_func->(extract(dow from v_agora)::int::text)) = 'array'
      then v_func->(extract(dow from v_agora)::int::text) else '[]'::jsonb end)
  loop
    if public.minutos_do_dia(v_per->>0, false) <= v_min
       and v_min < public.minutos_do_dia(v_per->>1, true) then
      return true;
    end if;
  end loop;
  return false;
end $$;
revoke all on function public.aberto_agora(uuid) from public, anon, authenticated;
revoke all on function public.minutos_do_dia(text, boolean) from public, anon, authenticated;

/* O que a página da cliente precisa saber antes de montar o pedido. Pública
   (a página não tem login), e por isso só o que a cliente já veria: nenhum
   dado de quem pediu, nenhum número interno. */
create or replace function public.pedidos_da_casa(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.saloes; c jsonb;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
  if s.id is null then return jsonb_build_object('ligado', false); end if;
  c := public.cfg_pedidos(s.id);
  return c || jsonb_build_object(
    'ligado', s.tipo = 'restaurante' and coalesce(public.recurso_bool(s.id, 'loja'), false),
    'aberto', (c->>'aceitando')::boolean and public.aberto_agora(s.id),
    -- No restaurante a agenda só aparece se o dono LIGOU os serviços à mão
    -- (uma reserva de mesa, um rodízio com hora marcada).
    'servicosTambem', coalesce(s.cfg->>'usaServicos', '') = 'true');
end $$;
revoke all on function public.pedidos_da_casa(text) from public;
grant execute on function public.pedidos_da_casa(text) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 5) OS TEXTOS DAS MENSAGENS
-- Uma fonte (`pecas_pedido`) e dois formatos — o texto que o histórico do
-- painel mostra e as variáveis do modelo — pelo mesmo motivo do
-- `pecas_agendamento()` do 21: duas cópias das mesmas regras divergem.
-- ---------------------------------------------------------------------------
create or replace function public.pecas_pedido(p_pedido uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'nome',    split_part(btrim(p.nome), ' ', 1),
    'empresa', s.nome,
    'numero',  p.numero::text,
    'total',   public.reais(p.total),
    'tempo',   coalesce(public.cfg_pedidos(p.salao_id)->>'tempo', 'em breve'),
    'modo',    case when p.tipo_entrega = 'entrega'
                    then 'entrega' || coalesce(' no bairro ' || nullif(btrim(p.bairro), ''), '')
                    else 'retirada no balcão' end,
    'motivo',  coalesce(nullif(btrim(p.motivo), ''), 'não informado'),
    'itens',   (select count(*) from public.pedido_itens i where i.pedido_id = p.id))
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.id = p_pedido
$$;
revoke all on function public.pecas_pedido(uuid) from public, anon, authenticated;

create or replace function public.texto_pedido(p_pedido uuid, p_tipo text)
returns text language sql stable security definer set search_path = public as $$
  select case p_tipo
    when 'pedido_novo' then
      'Novo pedido no ' || (x->>'empresa') || ': #' || (x->>'numero') || ', de ' || (x->>'nome')
      || '. Total ' || (x->>'total') || ', ' || (x->>'modo') || '.'
    when 'pedido_confirmado' then
      'Olá, ' || (x->>'nome') || '! O ' || (x->>'empresa') || ' confirmou o seu pedido #'
      || (x->>'numero') || ' (' || (x->>'total') || '). Previsão: ' || (x->>'tempo') || '.'
    when 'pedido_a_caminho' then
      'Olá, ' || (x->>'nome') || '! O seu pedido #' || (x->>'numero') || ' do '
      || (x->>'empresa') || ' saiu para entrega.'
    when 'pedido_pronto' then
      'Olá, ' || (x->>'nome') || '! O seu pedido #' || (x->>'numero') || ' do '
      || (x->>'empresa') || ' está pronto para retirar.'
    when 'pedido_cancelado' then
      'Olá, ' || (x->>'nome') || '. O pedido #' || (x->>'numero') || ' do '
      || (x->>'empresa') || ' foi cancelado. Motivo: ' || (x->>'motivo') || '.'
  end
  from (select public.pecas_pedido(p_pedido) as x) y
$$;
revoke all on function public.texto_pedido(uuid, text) from public, anon, authenticated;

/* As variáveis NA ORDEM do modelo cadastrado — contrato com o MODELOS.md. */
create or replace function public.variaveis_pedido(p_pedido uuid, p_tipo text)
returns jsonb language sql stable security definer set search_path = public as $$
  select case p_tipo
    when 'pedido_novo' then jsonb_build_array(
      public.variavel_limpa(x->>'empresa'), public.variavel_limpa(x->>'numero'),
      public.variavel_limpa(x->>'nome'), public.variavel_limpa(x->>'total'),
      public.variavel_limpa(x->>'modo'))
    when 'pedido_confirmado' then jsonb_build_array(
      public.variavel_limpa(x->>'nome'), public.variavel_limpa(x->>'empresa'),
      public.variavel_limpa(x->>'numero'), public.variavel_limpa(x->>'total'),
      public.variavel_limpa(x->>'tempo'))
    when 'pedido_cancelado' then jsonb_build_array(
      public.variavel_limpa(x->>'nome'), public.variavel_limpa(x->>'numero'),
      public.variavel_limpa(x->>'empresa'), public.variavel_limpa(x->>'motivo'))
    else jsonb_build_array(
      public.variavel_limpa(x->>'nome'), public.variavel_limpa(x->>'numero'),
      public.variavel_limpa(x->>'empresa'))
  end
  from (select public.pecas_pedido(p_pedido) as x) y
$$;
revoke all on function public.variaveis_pedido(uuid, text) from public, anon, authenticated;

/* Uma mensagem do pedido na fila. A chave natural ('pedido_confirmado:<id>')
   é a trava contra repetição: clicar duas vezes em "Aceitar" não manda duas.
   E antes de entrar a nova, sai o que ficou pendente e perdeu o sentido —
   "saiu para entrega" parado na fila depois de entregue não sai mais. */
create or replace function public.enfileirar_pedido(p_pedido uuid, p_tipo text, p_destino text)
returns void language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido;
  if v.id is null or coalesce(public.so_digitos(p_destino), '') = ''
     or length(public.so_digitos(p_destino)) < 10 then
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
revoke all on function public.enfileirar_pedido(uuid, text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 6) FAZER O PEDIDO — a porta da página da cliente
-- ---------------------------------------------------------------------------
create or replace function public.fazer_pedido(p_slug text, p_pedido jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s          public.saloes;
  c          jsonb;
  v_nome     text;
  v_tel      text;
  v_modo     text;
  v_end      jsonb;
  v_bairro   text;
  v_taxa     numeric(10,2) := 0;
  v_pag      text;
  v_troco    numeric(10,2);
  v_obs      text;
  v_subtotal numeric(10,2) := 0;
  v_total    numeric(10,2);
  v_cliente  uuid;
  v_pedido   uuid;
  v_numero   bigint;
  v_token    uuid;
  v_ordem    smallint := 0;
  v_qtd      int;
  v_item     jsonb;
  pr         record;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
  if s.id is null then
    raise exception 'Estabelecimento não encontrado.' using errcode = 'no_data_found';
  end if;
  if s.tipo <> 'restaurante' then
    raise exception 'Este estabelecimento não recebe pedidos pelo link.'
      using errcode = 'check_violation';
  end if;
  /* O plano manda (22_cotas): sem a loja no plano, não há cardápio no link —
     e portanto não há pedido. Conferido aqui, não na tela. */
  if not coalesce(public.recurso_bool(s.id, 'loja'), false) then
    raise exception 'Os pedidos pelo link não estão disponíveis para este estabelecimento agora.'
      using errcode = 'check_violation';
  end if;
  c := public.cfg_pedidos(s.id);
  if not (c->>'aceitando')::boolean then
    raise exception 'O % não está recebendo pedidos agora.', s.nome
      using errcode = 'check_violation';
  end if;
  if not public.aberto_agora(s.id) then
    raise exception 'O % está fechado agora. Os pedidos voltam quando abrir.', s.nome
      using errcode = 'check_violation';
  end if;

  v_nome := nullif(left(btrim(coalesce(p_pedido->>'nome', '')), 80), '');
  v_tel  := public.so_digitos(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  if v_tel is null or length(v_tel) < 10 or length(v_tel) > 13 then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;

  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
  if not (c->>v_modo)::boolean then
    raise exception '%', case v_modo when 'entrega' then 'Este estabelecimento não faz entrega — só retirada.'
                                     else 'Este estabelecimento não faz retirada — só entrega.' end
      using errcode = 'check_violation';
  end if;

  if v_modo = 'entrega' then
    v_end := case when jsonb_typeof(p_pedido->'endereco') = 'object' then p_pedido->'endereco' else '{}'::jsonb end;
    v_end := jsonb_build_object(
      'rua',         nullif(left(btrim(coalesce(v_end->>'rua', '')), 120), ''),
      'numero',      nullif(left(btrim(coalesce(v_end->>'numero', '')), 20), ''),
      'complemento', nullif(left(btrim(coalesce(v_end->>'complemento', '')), 80), ''),
      'bairro',      nullif(left(btrim(coalesce(v_end->>'bairro', '')), 80), ''),
      'referencia',  nullif(left(btrim(coalesce(v_end->>'referencia', '')), 120), ''));
    if v_end->>'rua' is null or v_end->>'numero' is null or v_end->>'bairro' is null then
      raise exception 'Para entregar, preencha a rua, o número e o bairro.'
        using errcode = 'check_violation';
    end if;
    v_bairro := v_end->>'bairro';
    /* A taxa por bairro: com lista, o bairro tem de estar nela (comparado sem
       acento e sem maiúscula) — bairro fora da lista é bairro onde não se
       entrega. Sem lista, a taxa padrão vale para qualquer um. */
    if jsonb_array_length(c->'taxas') > 0 then
      select (t->>'taxa')::numeric, t->>'bairro' into v_taxa, v_bairro
        from jsonb_array_elements(c->'taxas') t
       where public.virar_slug(t->>'bairro') = public.virar_slug(v_end->>'bairro')
       limit 1;
      if not found then
        raise exception 'O % não entrega no bairro %.', s.nome, v_end->>'bairro'
          using errcode = 'check_violation';
      end if;
      v_end := v_end || jsonb_build_object('bairro', v_bairro);
    else
      v_taxa := (c->>'taxaPadrao')::numeric;
    end if;
  end if;

  v_pag := p_pedido->>'pagamento';
  if v_pag is null or not (c->'pagamentos') ? v_pag then
    raise exception 'Escolha como vai pagar.' using errcode = 'check_violation';
  end if;
  v_obs := nullif(left(btrim(coalesce(p_pedido->>'observacao', '')), 300), '');

  if jsonb_typeof(p_pedido->'itens') <> 'array' or jsonb_array_length(p_pedido->'itens') = 0 then
    raise exception 'O pedido está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_pedido->'itens') > 50 then
    raise exception 'Itens demais num pedido só.' using errcode = 'check_violation';
  end if;

  /* ⚠ OS LIMITES CONTRA PEDIDO DE MENTIRA. A página é aberta a qualquer um,
     sem login — é o que faz um restaurante receber pedido. Então: o mesmo
     telefone não deixa mais de três pedidos esperando o aceite, e o
     estabelecimento não recebe mais de sessenta em dez minutos. Um pedido
     de verdade nunca chega perto disso. */
  if (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.telefone = v_tel and p.status = 'recebido') >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;

  -- O preço de cada item sai do cadastro. Da página vem só o que e quantos.
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    select pr2.id, pr2.nome, pr2.preco, pr2.preco_visivel into pr
      from public.produtos pr2
     where pr2.id::text = coalesce(v_item->>'produto', '') and pr2.salao_id = s.id
       and pr2.ativo and pr2.venda_online;
    if pr.id is null then
      raise exception 'Um dos itens saiu do cardápio. Confira o pedido.'
        using errcode = 'check_violation';
    end if;
    if not pr.preco_visivel then
      raise exception 'O item % está sem preço no cardápio e não pode ser pedido pelo link.', pr.nome
        using errcode = 'check_violation';
    end if;
    v_subtotal := v_subtotal + pr.preco * v_qtd;
  end loop;

  if v_subtotal < (c->>'minimo')::numeric then
    raise exception 'O pedido mínimo é de %.', public.reais((c->>'minimo')::numeric)
      using errcode = 'check_violation';
  end if;
  v_total := v_subtotal + v_taxa;

  if v_pag = 'dinheiro' and coalesce(p_pedido->>'troco', '') <> '' then
    if not (p_pedido->>'troco') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
      raise exception 'Confira o valor do troco.' using errcode = 'check_violation';
    end if;
    v_troco := replace(p_pedido->>'troco', ',', '.')::numeric;
    if v_troco < v_total then
      raise exception 'O troco precisa ser para um valor maior que o total (%).', public.reais(v_total)
        using errcode = 'check_violation';
    end if;
  end if;

  /* A ficha da cliente no estabelecimento, pela mesma porta do agendamento.
     Se não der (o plano não comporta ficha nova, por exemplo), o pedido entra
     assim mesmo: nome e telefone ficam no próprio pedido. Perder o pedido por
     causa da ficha seria perder a venda. */
  begin
    v_cliente := public.ficha_do_cliente(s.id, v_nome, v_tel);
  exception when others then
    v_cliente := null;
  end;

  v_numero := public.proximo_numero(s.id, 'pedido');
  insert into public.pedidos
    (salao_id, numero, cliente_id, nome, telefone, tipo_entrega, endereco, bairro,
     subtotal, taxa_entrega, total, pagamento, troco_para, observacao)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs)
  returning id, token into v_pedido, v_token;

  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_ordem := v_ordem + 1;
    insert into public.pedido_itens (pedido_id, produto_id, nome, preco, quantidade, observacao, ordem)
    select v_pedido, pr2.id, pr2.nome, pr2.preco, (v_item->>'quantidade')::int,
           nullif(left(btrim(coalesce(v_item->>'observacao', '')), 160), ''), v_ordem
      from public.produtos pr2
     where pr2.id::text = v_item->>'produto' and pr2.salao_id = s.id;
  end loop;

  -- O aviso para o estabelecimento, no WhatsApp dele (se ligado).
  if (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;

  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'taxa', v_taxa, 'total', v_total,
                            'status', 'recebido');
end $$;
revoke all on function public.fazer_pedido(text, jsonb) from public;
grant execute on function public.fazer_pedido(text, jsonb) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 7) A CLIENTE ACOMPANHA E, ANTES DO ACEITE, CANCELA
-- ---------------------------------------------------------------------------
create or replace function public.meu_pedido(p_token uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'numero', p.numero, 'status', p.status, 'criado_em', p.criado_em,
    'entrega', p.tipo_entrega, 'bairro', p.bairro,
    'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
    'pagamento', p.pagamento, 'troco', p.troco_para, 'motivo', p.motivo,
    'cancelado_por', p.cancelado_por,
    'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                from public.pedido_itens i where i.pedido_id = p.id),
    'casa', s.nome, 'slug', s.slug, 'whatsapp', coalesce(s.whatsapp, s.telefone),
    'tempo', public.cfg_pedidos(s.id)->>'tempo')
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.token = p_token
$$;
revoke all on function public.meu_pedido(uuid) from public;
grant execute on function public.meu_pedido(uuid) to anon, authenticated;

create or replace function public.cancelar_meu_pedido(p_token uuid)
returns boolean language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where token = p_token for update;
  -- Depois do aceite, a cozinha já começou: cancelar é com o estabelecimento.
  if v.id is null or v.status <> 'recebido' then return false; end if;
  update public.pedidos
     set status = 'cancelado', cancelado_por = 'cliente', cancelado_em = now(),
         motivo = 'cancelado por quem pediu'
   where id = v.id;
  update public.notificacoes set status = 'cancelado', motivo = 'o pedido foi cancelado'
   where pedido_id = v.id and status = 'pendente';
  return true;
end $$;
revoke all on function public.cancelar_meu_pedido(uuid) from public;
grant execute on function public.cancelar_meu_pedido(uuid) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 8) O ESTABELECIMENTO MUDA O ANDAMENTO
-- ---------------------------------------------------------------------------
/* O caminho de cada pedido. Na entrega: recebido → em preparo → saiu →
   entregue; na retirada: recebido → em preparo → pronto → entregue. Cancelar
   vale em qualquer ponto antes de entregue. Pular para "entregue" direto do
   preparo também vale (o balcão que entrega na hora). Andar para trás, não:
   um "saiu" que volta para "recebido" mandaria de novo a mensagem de aceite. */
create or replace function public.mudar_status_pedido(
  p_pedido uuid, p_status text, p_motivo text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v    public.pedidos;
  c    jsonb;
  pode text[];
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  pode := case v.status
    when 'recebido'   then array['em_preparo', 'cancelado']
    when 'em_preparo' then array[case v.tipo_entrega when 'entrega' then 'saiu' else 'pronto' end,
                                 'entregue', 'cancelado']
    when 'saiu'       then array['entregue', 'cancelado']
    when 'pronto'     then array['entregue', 'cancelado']
    else array[]::text[] end;
  if not (p_status = any(pode)) then
    raise exception 'Este pedido está "%" e não pode ir para "%".', v.status, p_status
      using errcode = 'check_violation';
  end if;

  update public.pedidos set
    status       = p_status,
    aceito_em    = case when p_status = 'em_preparo' then now() else aceito_em end,
    saiu_em      = case when p_status = 'saiu' then now() else saiu_em end,
    pronto_em    = case when p_status = 'pronto' then now() else pronto_em end,
    entregue_em  = case when p_status = 'entregue' then now() else entregue_em end,
    cancelado_em = case when p_status = 'cancelado' then now() else cancelado_em end,
    cancelado_por = case when p_status = 'cancelado' then 'casa' else cancelado_por end,
    motivo       = case when p_status = 'cancelado'
                        then nullif(left(btrim(coalesce(p_motivo, '')), 200), '') else motivo end
   where id = v.id;

  -- O que ficou pendente na fila e perdeu o sentido sai antes da nova.
  update public.notificacoes set status = 'cancelado', motivo = 'o pedido mudou de etapa'
   where pedido_id = v.id and status = 'pendente';

  c := public.cfg_pedidos(v.salao_id);
  if (c->>'avisarCliente')::boolean then
    perform public.enfileirar_pedido(v.id, case p_status
        when 'em_preparo' then 'pedido_confirmado'
        when 'saiu'       then 'pedido_a_caminho'
        when 'pronto'     then 'pedido_pronto'
        when 'cancelado'  then 'pedido_cancelado' end, v.telefone)
      where p_status <> 'entregue';
  end if;
  return jsonb_build_object('ok', true, 'status', p_status);
end $$;
revoke all on function public.mudar_status_pedido(uuid, text, text) from public, anon;
grant execute on function public.mudar_status_pedido(uuid, text, text) to authenticated;

/* A lista da tela de Pedidos: o que está em andamento, de qualquer dia, e o
   que terminou nas últimas `p_horas` horas — com os itens dentro. Uma
   chamada só, que a tela repete de tempos em tempos para ver o pedido novo
   chegar. */
create or replace function public.pedidos_da_loja(p_salao uuid, p_horas int default 24)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', p.id, 'numero', p.numero, 'status', p.status,
             'nome', p.nome, 'telefone', p.telefone, 'entrega', p.tipo_entrega,
             'endereco', p.endereco, 'bairro', p.bairro,
             'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;
revoke all on function public.pedidos_da_loja(uuid, int) from public, anon;
grant execute on function public.pedidos_da_loja(uuid, int) to authenticated;

-- ###########################################################################
-- ## 38_suporte.sql
-- ###########################################################################

-- ===========================================================================
-- 38_suporte.sql — o modo suporte: a plataforma abre o painel de um restaurante
--
-- O pedido: "se o dono do restaurante precisa de suporte, como faço?" — e, entre
-- abrir já editando ou abrir só olhando, "só leitura com liberar edição".
--
-- ── POR QUE ISTO MORA NO BANCO, E NÃO SÓ NA TELA ──────────────────────────
-- A conta da plataforma (`perfis.super_admin`) já podia ler e escrever em
-- qualquer restaurante: `e_gestor()`, `e_equipe()` e companhia respondem sim para
-- ela. O painel escondia os restaurantes dos outros (o `sohMeusSaloes()` do
-- app.html) justamente para ela não mexer na agenda de um cliente achando
-- que era a dela. Abrir o painel de um cliente sem trava nenhuma seria
-- devolver exatamente esse risco.
--
-- Então a trava é um gatilho nas tabelas do restaurante: quando quem grava é a
-- conta da plataforma, num restaurante em que ela NÃO trabalha, a gravação só
-- passa com uma sessão de suporte aberta e a edição liberada nas últimas
-- duas horas. Sem isso, o banco recusa com uma frase que a tela mostra.
-- E o que passa fica registrado (antes e depois), por sessão.
--
-- O que NÃO é tocado:
--   · o dono, a equipe e a cliente: o gatilho sai na primeira linha;
--   · o worker, o webhook e o SQL Editor: não têm `auth.uid()` de plataforma;
--   · as funções da plataforma (`definir_status_salao()`, mudar plano,
--     estender teste): marcam a transação como "da plataforma", e passam.
--     Assinatura e cobrança nem têm o gatilho — são da plataforma por
--     natureza.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O REGISTRO
-- ---------------------------------------------------------------------------
create table if not exists public.suporte_acessos (
  id             uuid primary key default gen_random_uuid(),
  salao_id       uuid not null references public.saloes(id) on delete cascade,
  perfil_id      uuid not null references public.perfis(id) on delete cascade,
  iniciado_em    timestamptz not null default now(),
  edicao_desde   timestamptz,          -- quando "Liberar edição" foi apertado
  encerrado_em   timestamptz
);
create index if not exists ix_suporte_acessos_salao on public.suporte_acessos(salao_id, iniciado_em desc);

create table if not exists public.suporte_alteracoes (
  id          bigint generated always as identity primary key,
  acesso_id   uuid not null references public.suporte_acessos(id) on delete cascade,
  salao_id    uuid not null references public.saloes(id) on delete cascade,
  tabela      text not null,
  operacao    text not null,
  registro    text,
  antes       jsonb,
  depois      jsonb,
  quando      timestamptz not null default now()
);
create index if not exists ix_suporte_alteracoes_acesso on public.suporte_alteracoes(acesso_id);

alter table public.suporte_acessos enable row level security;
alter table public.suporte_acessos force row level security;
alter table public.suporte_alteracoes enable row level security;
alter table public.suporte_alteracoes force row level security;

/* Quem LÊ: a plataforma, e a GESTÃO do próprio restaurante — o dono tem direito de
   saber quando o suporte entrou na casa dele e o que mudou. Quem ESCREVE:
   ninguém direto; só as funções abaixo e o gatilho. */
drop policy if exists suporte_acessos_ler on public.suporte_acessos;
create policy suporte_acessos_ler on public.suporte_acessos for select to authenticated
  using ( public.is_super() or public.e_gestor(salao_id) );
drop policy if exists suporte_alteracoes_ler on public.suporte_alteracoes;
create policy suporte_alteracoes_ler on public.suporte_alteracoes for select to authenticated
  using ( public.is_super() or public.e_gestor(salao_id) );
revoke all on public.suporte_acessos, public.suporte_alteracoes from anon, authenticated;
grant select on public.suporte_acessos, public.suporte_alteracoes to authenticated;

-- ---------------------------------------------------------------------------
-- 2) ENTRAR, LIBERAR, SAIR
-- ---------------------------------------------------------------------------
create or replace function public.iniciar_suporte(p_salao uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_nome text;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma abre o painel de outro restaurante.' using errcode = 'insufficient_privilege';
  end if;
  select nome into v_nome from public.saloes where id = p_salao;
  if v_nome is null then
    raise exception 'Restaurante não encontrado.' using errcode = 'check_violation';
  end if;
  -- Uma sessão por vez, por restaurante: a anterior que ficou aberta (aba fechada
  -- sem "Sair") é encerrada aqui, e a edição dela não vale mais.
  update public.suporte_acessos set encerrado_em = now()
   where perfil_id = auth.uid() and salao_id = p_salao and encerrado_em is null;
  insert into public.suporte_acessos (salao_id, perfil_id) values (p_salao, auth.uid())
  returning id into v_id;
  return jsonb_build_object('acesso', v_id, 'salao', p_salao, 'nome', v_nome);
end $$;

create or replace function public.liberar_edicao_suporte(p_acesso uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v public.suporte_acessos;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma libera edição.' using errcode = 'insufficient_privilege';
  end if;
  select * into v from public.suporte_acessos where id = p_acesso and perfil_id = auth.uid();
  if v.id is null or v.encerrado_em is not null then
    raise exception 'Esta sessão de suporte já foi encerrada. Abra o painel de novo pelo admin.'
      using errcode = 'check_violation';
  end if;
  update public.suporte_acessos set edicao_desde = now() where id = p_acesso;
  return jsonb_build_object('ok', true, 'ate', now() + interval '2 hours');
end $$;

create or replace function public.encerrar_suporte(p_acesso uuid)
returns void language sql security definer set search_path = public as $$
  update public.suporte_acessos set encerrado_em = now()
   where id = p_acesso and perfil_id = auth.uid() and encerrado_em is null
$$;

/* Os acessos recentes, para o admin.html: quem, quando, se liberou edição e
   quantas alterações saíram. */
create or replace function public.acessos_de_suporte(p_limite int default 30)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê os acessos.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(x order by x->>'iniciadoEm' desc) from (
      select jsonb_build_object(
        'id', a.id, 'salao', s.nome, 'slug', s.slug,
        'quem', coalesce(p.nome, '—'),
        'iniciadoEm', a.iniciado_em, 'edicaoDesde', a.edicao_desde, 'encerradoEm', a.encerrado_em,
        'alteracoes', (select count(*) from public.suporte_alteracoes x where x.acesso_id = a.id)) as x
        from public.suporte_acessos a
        join public.saloes s on s.id = a.salao_id
        left join public.perfis p on p.id = a.perfil_id
       order by a.iniciado_em desc
       limit greatest(1, least(coalesce(p_limite, 30), 200))) t), '[]'::jsonb);
end $$;

/* O contato de quem é DONO do restaurante — o WhatsApp do restaurante (que o admin já
   vê) muitas vezes é o da recepção. Para o "Falar com o dono" do admin. */
create or replace function public.contato_do_dono(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê o contato do dono.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('nome', p.nome, 'telefone', p.telefone,
                                        'email', coalesce(p.email, u.email)) order by p.nome)
      from public.vinculos v
      join public.perfis p on p.id = v.perfil_id
      left join auth.users u on u.id = p.id
     where v.salao_id = p_salao and v.papel = 'dono' and v.status = 'ativo'), '[]'::jsonb);
end $$;

/* Estender o teste de um restaurante até uma data. Volta a ser teste mesmo que já
   tenha vencido (a casa estava no Grátis e ganha mais dias). */
create or replace function public.estender_teste(p_salao uuid, p_ate date)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma estende teste.' using errcode = 'insufficient_privilege';
  end if;
  if p_ate is null or p_ate < current_date then
    raise exception 'Escolha uma data de hoje em diante.' using errcode = 'check_violation';
  end if;
  if p_ate > current_date + 90 then
    raise exception 'Teste de mais de 90 dias não é teste: mude o plano.' using errcode = 'check_violation';
  end if;
  perform set_config('pedihub.plataforma', 'sim', true);
  insert into public.assinaturas (salao_id, plano, status, trial_ate, atualizado_em)
       values (p_salao, 'trial', 'trial', p_ate, now())
  on conflict (salao_id) do update
     set plano = 'trial', status = 'trial', trial_ate = p_ate, vence_em = null, atualizado_em = now();
  return jsonb_build_object('ok', true, 'salao', p_salao, 'trialAte', p_ate,
                            'planoEfetivo', public.plano_efetivo(p_salao));
end $$;

-- ---------------------------------------------------------------------------
-- 3) A TRAVA, E O REGISTRO DO QUE MUDOU
-- ---------------------------------------------------------------------------
/* O restaurante de uma linha qualquer: pela coluna `salao_id`, ou pela mãe — a
   jornada é da profissional, o item é da comanda, a sessão é do pacote. */
create or replace function public.salao_da_linha(p_tabela text, p_linha jsonb)
returns uuid language plpgsql stable security definer set search_path = public as $$
declare v uuid;
begin
  if p_linha ? 'salao_id' then return (p_linha->>'salao_id')::uuid; end if;
  case p_tabela
    when 'saloes' then return (p_linha->>'id')::uuid;
    when 'jornadas' then select salao_id into v from public.profissionais where id = (p_linha->>'profissional_id')::uuid;
    when 'servicos_profissionais' then
      select salao_id into v from public.servicos where id = (p_linha->>'servico_id')::uuid;
    when 'produtos_profissionais', 'estoque_mov' then
      select salao_id into v from public.produtos where id = (p_linha->>'produto_id')::uuid;
    when 'pacote_servicos', 'pacote_clientes' then
      select salao_id into v from public.pacotes where id = (p_linha->>'pacote_id')::uuid;
    when 'agendamento_servicos' then select salao_id into v from public.agendamentos where id = (p_linha->>'agendamento_id')::uuid;
    when 'comanda_itens', 'pagamentos' then select salao_id into v from public.comandas where id = (p_linha->>'comanda_id')::uuid;
    when 'pedido_itens' then select salao_id into v from public.pedidos where id = (p_linha->>'pedido_id')::uuid;
    else v := null;
  end case;
  return v;
end $$;

create or replace function public.tg_suporte()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_linha jsonb; v_salao uuid; v_acesso uuid;
begin
  -- Quem não é a plataforma passa direto: é a imensa maioria das gravações.
  if auth.uid() is null or not public.is_super() then return null; end if;
  if coalesce(current_setting('pedihub.plataforma', true), '') = 'sim' then return null; end if;
  v_linha := to_jsonb(case when tg_op = 'DELETE' then old else new end);
  v_salao := public.salao_da_linha(tg_table_name, v_linha);
  if v_salao is null then return null; end if;
  -- A conta da plataforma que também trabalha num restaurante (o dela) mexe nele
  -- como qualquer dono. Vínculo de cliente não conta.
  if public.papel_no_salao(v_salao) in ('dono','admin','recepcao','profissional') then return null; end if;

  select id into v_acesso from public.suporte_acessos
   where perfil_id = auth.uid() and salao_id = v_salao and encerrado_em is null
     and edicao_desde is not null and edicao_desde > now() - interval '2 hours'
   order by edicao_desde desc limit 1;
  if v_acesso is null then
    raise exception 'Modo suporte: só leitura. Toque em "Liberar edição" para mexer neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;

  insert into public.suporte_alteracoes (acesso_id, salao_id, tabela, operacao, registro, antes, depois)
  values (v_acesso, v_salao, tg_table_name, tg_op, v_linha->>'id',
          case when tg_op <> 'INSERT' then to_jsonb(old) end,
          case when tg_op <> 'DELETE' then to_jsonb(new) end);
  return null;
end $$;

/* As tabelas do restaurante. De fora, de propósito: assinaturas, cobranças e o
   documento do dono (da plataforma e do faturamento), a fila de mensagens
   (é o sistema que escreve, e ela já vem atrás de um agendamento que passou
   pela trava) e os próprios registros. */
do $$
declare t text;
begin
  foreach t in array array[
    'saloes', 'profissionais', 'jornadas', 'servicos', 'servicos_profissionais', 'clientes',
    'agendamentos', 'agendamento_servicos', 'bloqueios', 'lista_espera', 'produtos',
    'produtos_profissionais', 'estoque_mov', 'pacotes', 'pacote_servicos', 'pacote_clientes',
    'cupons', 'cupom_usos', 'comandas', 'comanda_itens', 'pagamentos', 'caixas',
    'caixa_movimentos', 'estornos', 'precos_regras', 'campanhas', 'campanha_destinatarios',
    'vinculos', 'convites_equipe', 'pedidos', 'pedido_itens']
  loop
    if to_regclass('public.' || t) is not null then
      execute format('drop trigger if exists zz_suporte on public.%I', t);
      execute format('create trigger zz_suporte after insert or update or delete on public.%I'
                     || ' for each row execute function public.tg_suporte()', t);
    end if;
  end loop;
end $$;

-- As funções da plataforma que gravam em tabela do restaurante passam pela trava
-- marcadas como da plataforma. Suspender é a única hoje.
create or replace function public.definir_status_salao(p_salao uuid, p_status text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_antes text;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma suspende restaurante.'
      using errcode = 'insufficient_privilege';
  end if;

  if p_status not in ('ativo','suspenso','cancelado') then
    raise exception 'Status % não existe.', p_status using errcode = 'check_violation';
  end if;

  select status into v_antes from public.saloes where id = p_salao;
  if v_antes is null then
    raise exception 'Restaurante não encontrado.' using errcode = 'check_violation';
  end if;

  perform set_config('pedihub.plataforma', 'sim', true);
  update public.saloes set status = p_status where id = p_salao;

  return jsonb_build_object('salaoId', p_salao, 'de', v_antes, 'para', p_status);
end $$;

-- ---------------------------------------------------------------------------
-- 4) QUEM PODE CHAMAR
-- ---------------------------------------------------------------------------
revoke all on function public.iniciar_suporte(uuid) from public, anon;
revoke all on function public.liberar_edicao_suporte(uuid) from public, anon;
revoke all on function public.encerrar_suporte(uuid) from public, anon;
revoke all on function public.acessos_de_suporte(int) from public, anon;
revoke all on function public.estender_teste(uuid, date) from public, anon;
revoke all on function public.contato_do_dono(uuid) from public, anon;
revoke all on function public.salao_da_linha(text, jsonb) from public, anon, authenticated;
revoke all on function public.tg_suporte() from public, anon, authenticated;
revoke all on function public.definir_status_salao(uuid, text) from public;
grant execute on function public.iniciar_suporte(uuid) to authenticated;
grant execute on function public.liberar_edicao_suporte(uuid) to authenticated;
grant execute on function public.encerrar_suporte(uuid) to authenticated;
grant execute on function public.acessos_de_suporte(int) to authenticated;
grant execute on function public.estender_teste(uuid, date) to authenticated;
grant execute on function public.contato_do_dono(uuid) to authenticated;
grant execute on function public.definir_status_salao(uuid, text) to authenticated;

-- ###########################################################################
-- ## 39_teste_unico.sql
-- ###########################################################################

-- ===========================================================================
-- 39_teste_unico.sql — o teste grátis é UM por pessoa, não um por cadastro
--
-- A pergunta: "o dono do restaurante pode excluir a conta, cadastrar de novo e usar
-- 7 dias grátis, e fazer isso direto. O que fazer?"
--
-- ── AS DUAS PORTAS QUE ESTAVAM ABERTAS ────────────────────────────────────
--   1. Excluir e voltar. O "Excluir conta" (36) apaga o login, e com ele o
--      telefone e o e-mail ficam livres. O cadastro novo, com os MESMOS
--      dados, nascia com mais 7 dias.
--   2. Nem precisava excluir: cada restaurante criado pelo `criar_salao()` (03)
--      ganhava um teste — a mesma conta abria "Restaurante 2", "Restaurante 3"… e
--      trocava de casa toda semana.
--
-- ── O QUE MUDA ────────────────────────────────────────────────────────────
-- Quem ganha um teste deixa uma MARCA: o WhatsApp e o e-mail, normalizados e
-- passados por sha256. A marca não pendura em conta nenhuma, então o
-- "Excluir conta" não a leva. No cadastro seguinte com o mesmo WhatsApp ou o
-- mesmo e-mail (inclusive "ana.souza+2@gmail.com" no lugar de
-- "anasouza@gmail.com", e celular com ou sem o nono dígito), o restaurante nasce
-- no plano Grátis — que é onde o teste vencido cairia de qualquer jeito. A
-- conta é criada normalmente: barrar o cadastro seria perder quem talvez
-- assine; o que não se repete é o presente.
--
-- Exceção é com a plataforma: o "Estender teste" do admin (38) continua
-- dando dias a quem você quiser.
--
-- ── POR QUE HASH, E NÃO O TELEFONE ────────────────────────────────────────
-- Para saber "já usou?" basta comparar, não é preciso guardar o número. O
-- hash é o mínimo necessário (LGPD, art. 6º, III). Mas não é anonimato:
-- telefone tem poucas combinações e o hash pode ser recalculado — por isso
-- a tabela fica fechada a todo mundo, inclusive à própria plataforma pelo
-- navegador, e a Política de privacidade precisa dizer que guardamos esse
-- registro para evitar uso repetido do teste.
--
-- ── O QUE ISTO NÃO PEGA ───────────────────────────────────────────────────
-- Quem volta com OUTRO WhatsApp e OUTRO e-mail. O telefone do dono não é
-- confirmado por código no cadastro; confirmá-lo (ou pedir cartão para
-- começar o teste) é o próximo degrau, se o abuso continuar.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O REGISTRO
-- ---------------------------------------------------------------------------
create table if not exists public.testes_usados (
  marca       text primary key,              -- sha256 de 'tel:…' ou 'email:…'
  tipo        text not null check (tipo in ('telefone', 'email')),
  primeiro_em timestamptz not null default now(),
  ultimo_em   timestamptz not null default now()
);
alter table public.testes_usados enable row level security;
alter table public.testes_usados force row level security;
-- Nenhuma policy, nenhum grant: só as funções abaixo (security definer) leem
-- e escrevem.
revoke all on public.testes_usados from anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2) A MESMA PESSOA ESCRITA DE OUTRO JEITO
-- ---------------------------------------------------------------------------
/* Só os dígitos, com o 55 quando veio sem país (como o `para_e164()` do 08).
   Celular do Brasil escrito sem o nono dígito (55 + DDD + 8 dígitos
   começando por 6 a 9) ganha o 9: é o mesmo chip. */
create or replace function public.tel_para_teste(p text)
returns text language plpgsql immutable set search_path = public as $$
declare d text := regexp_replace(coalesce(p, ''), '\D', '', 'g');
begin
  if length(d) in (10, 11) then d := '55' || d; end if;
  if length(d) < 8 then return null; end if;
  if length(d) = 12 and left(d, 2) = '55' and substr(d, 5, 1) ~ '[6-9]' then
    d := left(d, 4) || '9' || substr(d, 5);
  end if;
  return d;
end $$;

/* Minúsculas, sem o "+qualquercoisa" antes do @ (vale no Gmail, no Outlook e
   em quase todos), e sem os pontos no Gmail, que os ignora. */
create or replace function public.email_para_teste(p text)
returns text language plpgsql immutable set search_path = public as $$
declare e text := lower(btrim(coalesce(p, ''))); u text; dom text;
begin
  if position('@' in e) = 0 then return null; end if;
  u := split_part(e, '@', 1);
  dom := split_part(e, '@', 2);
  u := split_part(u, '+', 1);
  if dom in ('gmail.com', 'googlemail.com') then
    u := replace(u, '.', '');
    dom := 'gmail.com';
  end if;
  if u = '' or dom = '' then return null; end if;
  return u || '@' || dom;
end $$;

/* As marcas de uma pessoa: o WhatsApp e o e-mail.

   ⚠ O WHATSAPP SAI TAMBÉM DO QUE FOI DIGITADO NO CADASTRO, não só do perfil.
   Telefone que já é de outra conta entra no perfil como NULO (08_conta: o
   cadastro não pode morrer por isso). Olhando só o perfil, bastava manter a
   conta antiga, abrir outra com e-mail novo e o mesmo WhatsApp — o perfil
   novo nascia sem telefone, sem marca, e com mais 7 dias. O número digitado
   fica nos dados da conta (`raw_user_meta_data`) e é dali que ele vem. */
create or replace function public.marcas_de_teste(p_perfil uuid)
returns table (marca text, tipo text)
language sql stable security definer set search_path = public as $$
  select distinct encode(sha256(convert_to(x.chave, 'UTF8')), 'hex'), x.tipo
    from (
      select 'tel:' || public.tel_para_teste(p.telefone) as chave, 'telefone' as tipo
        from public.perfis p where p.id = p_perfil
      union all
      select 'tel:' || public.tel_para_teste(coalesce(u.raw_user_meta_data->>'telefone',
                                                     u.raw_user_meta_data->>'phone')), 'telefone'
        from auth.users u where u.id = p_perfil
      union all
      select 'email:' || public.email_para_teste(p.email), 'email'
        from public.perfis p where p.id = p_perfil
      union all
      select 'email:' || public.email_para_teste(u.email), 'email'
        from auth.users u where u.id = p_perfil
    ) x
   where x.chave is not null
$$;

create or replace function public.ja_usou_teste(p_perfil uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.marcas_de_teste(p_perfil) m
                   join public.testes_usados t on t.marca = m.marca)
$$;

create or replace function public.registrar_teste(p_perfil uuid)
returns void language sql security definer set search_path = public as $$
  insert into public.testes_usados (marca, tipo)
  select m.marca, m.tipo from public.marcas_de_teste(p_perfil) m
  on conflict (marca) do update set ultimo_em = now()
$$;

-- ---------------------------------------------------------------------------
-- 3) ONDE O TESTE NASCE
-- ---------------------------------------------------------------------------
/* Na assinatura, e não dentro do `criar_salao()`: assim qualquer caminho que
   crie um restaurante em teste passa por aqui, e o 03 continua sendo a única
   versão da função de cadastro.

   O "Grátis" é escrito do jeito que o admin escreve (plano 'gratuito',
   status 'cancelada'): gratuito é a ausência de assinatura, e 'ativa' com
   preço zero leria como "pagando R$ 0". */
create or replace function public.tg_teste_uma_vez()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status is distinct from 'trial' then return new; end if;
  -- O "Estender teste" e as outras ações da plataforma passam.
  if coalesce(current_setting('pedihub.plataforma', true), '') = 'sim' then return new; end if;
  -- Sem login (SQL Editor, worker) ou a própria plataforma criando restaurante de
  -- teste: não é cadastro de dono.
  if auth.uid() is null or public.is_super() then return new; end if;

  if public.ja_usou_teste(auth.uid()) then
    new.plano := 'gratuito';
    new.status := 'cancelada';
    new.trial_ate := null;
    new.vence_em := null;
  else
    perform public.registrar_teste(auth.uid());
  end if;
  return new;
end $$;

drop trigger if exists tg_teste_uma_vez on public.assinaturas;
create trigger tg_teste_uma_vez before insert on public.assinaturas
  for each row execute function public.tg_teste_uma_vez();

/* Ao deixar de ser dono (excluir a conta, sair do restaurante), as marcas de AGORA
   ficam: quem trocou de WhatsApp depois do cadastro deixa os dois. O perfil
   ainda existe neste instante — o `excluir_minha_conta()` tira os vínculos
   antes do login. */
create or replace function public.tg_dono_sai_marca()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.papel = 'dono' then
    perform public.registrar_teste(old.perfil_id);
  end if;
  return null;
end $$;

drop trigger if exists tg_dono_sai_marca on public.vinculos;
create trigger tg_dono_sai_marca after delete on public.vinculos
  for each row execute function public.tg_dono_sai_marca();

-- ---------------------------------------------------------------------------
-- 4) QUEM JÁ É DONO HOJE
-- ---------------------------------------------------------------------------
-- Sem isto, quem já está cadastrado poderia excluir e voltar uma última vez.
-- Rodar de novo não duplica nada.
insert into public.testes_usados (marca, tipo)
select m.marca, m.tipo
  from (select distinct perfil_id from public.vinculos where papel = 'dono') v
  cross join lateral public.marcas_de_teste(v.perfil_id) m
on conflict (marca) do nothing;

-- ---------------------------------------------------------------------------
-- 5) QUEM PODE CHAMAR
-- ---------------------------------------------------------------------------
revoke all on function public.marcas_de_teste(uuid) from public, anon, authenticated;
revoke all on function public.ja_usou_teste(uuid) from public, anon, authenticated;
revoke all on function public.registrar_teste(uuid) from public, anon, authenticated;
revoke all on function public.tg_teste_uma_vez() from public, anon, authenticated;
revoke all on function public.tg_dono_sai_marca() from public, anon, authenticated;

-- ###########################################################################
-- ## 40_saude.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 40: o check-up do sistema (monitoramento)
--
-- "Preciso criar algo que fique monitorando o PediHub." O site no ar não
-- quer dizer que o sistema está funcionando: o defeito mais provável aqui é a
-- fila do WhatsApp parar calada — o despertador desligado, o token da Meta
-- vencido, a função de envio recusando — e ninguém notar até a cliente dizer
-- que não recebeu nada.
--
-- Este arquivo confere, a cada chamada:
--
--   · o banco responde (se esta função roda, responde);
--   · o despertador da fila (pg_cron) existe, está ligado e rodou agora há
--     pouco, sem falhar;
--   · a função de envio responde bem ao despertador (pg_net guarda a
--     resposta de cada chamada: 401 é o segredo trocado, 404 é a função não
--     publicada, 503 é o WhatsApp sem token);
--   · nenhuma mensagem está atrasada na fila;
--   · as mensagens não estão falhando — e, falhando, por quê, com o erro da
--     Meta traduzido e o que fazer.
--
-- E, só para o admin, o que é do NEGÓCIO e não do sistema: restaurante com a
-- franquia acabando e assinatura vencendo.
--
-- ── TRÊS PORTAS ────────────────────────────────────────────────────────────
--   saude_verificar()   faz a conta. Não é de ninguém de fora.
--   saude_plataforma()  o admin.html: tudo, com o nome dos restaurantes. Só is_super().
--   saude_publica()     a função de borda `saude`, que o UptimeRobot visita:
--                       só "ok" ou "problema" e as chaves do que está errado.
--                       Nenhum nome de restaurante, telefone ou texto de mensagem.
--
-- O alerta sai pelo UptimeRobot, e não pelo WhatsApp do próprio sistema, de
-- propósito: se o que quebrou foi o WhatsApp, o aviso também não chegaria.
-- ===========================================================================

-- Uma linha do check-up. Função à parte só para o corpo de baixo não repetir
-- jsonb_build_object com cinco pares em cada um dos vinte lugares.
create or replace function public.saude_item(
  p_chave text, p_nivel text, p_titulo text, p_detalhe text, p_acao text default null)
returns jsonb language sql immutable set search_path = public as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'chave', p_chave, 'nivel', p_nivel, 'titulo', p_titulo,
    'detalhe', p_detalhe, 'acao', p_acao))
$$;

/* O erro da Meta, em português, e o que fazer. Os códigos são os da Cloud API
   (o worker grava `erro.code`). Os de cima param TUDO — token, conta, número,
   modelo — e por isso viram "problema"; os de baixo são de UMA cliente. */
create or replace function public.saude_erro_meta(p_codigo text)
returns text language sql immutable set search_path = public as $$
  select case p_codigo
    when '190'    then 'o token do WhatsApp venceu ou foi trocado. Gere um token permanente na Meta e atualize o segredo WHATSAPP_TOKEN no Supabase (Edge Functions, Secrets).'
    when '10'     then 'o token não tem permissão para enviar. Gere o token com a permissão whatsapp_business_messaging.'
    when '200'    then 'o token não tem permissão para enviar. Gere o token com a permissão whatsapp_business_messaging.'
    when '131005' then 'acesso negado pela Meta. Confira a permissão do token e o WHATSAPP_PHONE_ID.'
    when '131031' then 'a conta do WhatsApp Business foi bloqueada pela Meta. Veja o aviso no WhatsApp Manager.'
    when '368'    then 'a Meta bloqueou o número por um tempo, por política. Veja o WhatsApp Manager.'
    when '131042' then 'falta forma de pagamento na conta da Meta. Cadastre um cartão no WhatsApp Manager, em Pagamentos.'
    when '133010' then 'o número do WhatsApp não está registrado na API. Refaça o registro do número na Meta.'
    when '132001' then 'o modelo de mensagem não existe na Meta com esse nome e idioma. Confira os nomes no MODELOS.md.'
    when '132000' then 'o número de variáveis não bate com o modelo aprovado na Meta.'
    when '132015' then 'a Meta pausou o modelo de mensagem (qualidade baixa). Veja o WhatsApp Manager.'
    when '132016' then 'a Meta desativou o modelo de mensagem. Veja o WhatsApp Manager.'
    when '131026' then 'o número da cliente não tem WhatsApp ou não pôde receber.'
    when '131047' then 'passou da janela de 24 horas, e só modelo aprovado pode sair.'
    when '131049' then 'a Meta escolheu não entregar (limite de mensagens de marketing para a pessoa).'
    when '131056' then 'muitas mensagens seguidas para o mesmo número.'
    when '130429' then 'o limite de envio por segundo da Meta foi atingido.'
    when 'rede'   then 'erro de rede entre a função de envio e a Meta.'
    when 'sem_resposta' then 'o envio começou e a Meta não respondeu.'
    else 'erro ' || coalesce(p_codigo, 'sem código') || ' da Meta.'
  end
$$;

create or replace function public.saude_erro_grave(p_codigo text)
returns boolean language sql immutable set search_path = public as $$
  select coalesce(p_codigo in ('190','10','200','131005','131031','368','131042',
                               '133010','132001','132000','132015','132016'), false)
$$;

create or replace function public.saude_verificar()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_itens     jsonb := '[]'::jsonb;
  v_negocio   jsonb := '[]'::jsonb;
  v_jobid     bigint;
  v_schedule  text;
  v_cada      text;
  v_ativo     boolean;
  v_ultima    timestamptz;
  v_falhas_c  int;
  v_msg_c     text;
  v_status    int;
  v_tempo     boolean;
  v_erro_net  text;
  v_conteudo  text;
  v_erros_r   int;
  v_total_r   int;
  v_atrasadas int;
  v_antiga    timestamptz;
  v_presas    int;
  v_bloqueadas int;
  v_pendentes int;
  v_falhando  int;
  v_cod_agora text;
  v_falhou24  int;
  v_cod_24    text;
  v_enviadas  int;
  v_ultimo    timestamptz;
  v_grave     text;
  v_lista     text;
  v_nivel     text := 'ok';
  hm constant text := 'DD/MM HH24:MI';
begin
  -- 1. O banco. Se chegou aqui, responde.
  v_itens := v_itens || public.saude_item('banco', 'ok', 'Banco de dados', 'respondendo');

  -- 2. O despertador da fila.
  if to_regclass('cron.job') is null then
    v_itens := v_itens || public.saude_item('despertador', 'problema', 'Despertador da fila',
      'o pg_cron não está ligado neste banco: nada dispara o envio das mensagens.',
      'Rode o LIGAR-WHATSAPP.sql no SQL Editor do Supabase.');
  else
    select j.jobid, j.schedule, j.active into v_jobid, v_schedule, v_ativo
      from cron.job j where j.jobname = 'pedihub-notificacoes';
    -- O pg_cron escreve em inglês ("15 seconds"); a tela é em português.
    v_cada := case when v_schedule ~ '^[0-9]+ seconds?$'
                     then 'a cada ' || split_part(v_schedule, ' ', 1) || ' segundos'
                   when v_schedule = '* * * * *' then 'a cada minuto'
                   else 'no horário ' || v_schedule end;
    if v_jobid is null then
      v_itens := v_itens || public.saude_item('despertador', 'problema', 'Despertador da fila',
        'o despertador pedihub-notificacoes não existe: as mensagens não saem.',
        'Rode o LIGAR-WHATSAPP.sql no SQL Editor do Supabase.');
    elsif not v_ativo then
      v_itens := v_itens || public.saude_item('despertador', 'problema', 'Despertador da fila',
        'o despertador está pausado: as mensagens não saem.',
        'Rode o LIGAR-WHATSAPP.sql de novo, ou religue o pedihub-notificacoes no Supabase (Integrations, Cron).');
    elsif to_regclass('cron.job_run_details') is null then
      v_itens := v_itens || public.saude_item('despertador', 'ok', 'Despertador da fila',
        'ligado, ' || v_cada || '.');
    else
      /* As últimas voltas pela chave primária, e não `max(start_time)`: o
         pg_cron não apaga o histórico sozinho, e a cada 15 segundos ele passa
         de 5 mil linhas por dia. Pela chave, são 40 linhas lidas, sempre. */
      select max(d.start_time),
             count(*) filter (where d.status = 'failed'
                                and d.start_time > now() - interval '10 minutes'),
             (array_agg(d.return_message order by d.runid desc)
                filter (where d.status = 'failed'))[1]
        into v_ultima, v_falhas_c, v_msg_c
        from (select r.runid, r.start_time, r.status, r.return_message
                from cron.job_run_details r
               where r.jobid = v_jobid
               order by r.runid desc limit 40) d;
      if v_ultima is null or v_ultima < now() - interval '3 minutes' then
        v_itens := v_itens || public.saude_item('despertador', 'problema', 'Despertador da fila',
          case when v_ultima is null then 'o despertador nunca rodou.'
               else 'o despertador não roda desde '
                    || to_char(v_ultima at time zone 'America/Sao_Paulo', hm) || '.' end,
          'Confira em Integrations, Cron, no Supabase. Se não resolver, rode o LIGAR-WHATSAPP.sql de novo.');
      elsif v_falhas_c > 0 then
        v_itens := v_itens || public.saude_item('despertador', 'problema', 'Despertador da fila',
          'o despertador falhou ' || v_falhas_c || ' vez(es) nos últimos 10 minutos: '
          || coalesce(left(v_msg_c, 160), 'sem mensagem') || '.',
          'Rode o LIGAR-WHATSAPP.sql de novo (ele também liga o pg_net).');
      else
        v_itens := v_itens || public.saude_item('despertador', 'ok', 'Despertador da fila',
          'rodando ' || v_cada || ' (última volta às '
          || to_char(v_ultima at time zone 'America/Sao_Paulo', 'HH24:MI:SS') || ').');
      end if;
    end if;
  end if;

  -- 3. A função de envio, pelo que ela respondeu ao despertador.
  if to_regclass('net._http_response') is not null then
    select count(*) filter (where r.status_code >= 400 or r.timed_out or r.error_msg is not null),
           count(*)
      into v_erros_r, v_total_r
      from (select * from net._http_response order by id desc limit 20) r;
    select r.status_code, coalesce(r.timed_out, false), r.error_msg, left(r.content, 200)
      into v_status, v_tempo, v_erro_net, v_conteudo
      from net._http_response r order by r.id desc limit 1;

    if v_total_r = 0 then
      v_itens := v_itens || public.saude_item('funcao_envio', 'atencao', 'Função de envio',
        'ainda não há resposta registrada da função enviar-notificacoes.',
        'Se o despertador acabou de ser ligado, espere um minuto e verifique de novo.');
    elsif v_tempo then
      v_itens := v_itens || public.saude_item('funcao_envio', 'problema', 'Função de envio',
        'a função enviar-notificacoes não respondeu a tempo.',
        'Abra os logs da função enviar-notificacoes no Supabase (Edge Functions).');
    elsif v_erro_net is not null then
      v_itens := v_itens || public.saude_item('funcao_envio', 'problema', 'Função de envio',
        'o despertador não conseguiu chamar a função: ' || left(v_erro_net, 160) || '.',
        'Confira o endereço da função no LIGAR-WHATSAPP.sql.');
    elsif v_status = 401 then
      v_itens := v_itens || public.saude_item('funcao_envio', 'problema', 'Função de envio',
        'a função recusou o despertador (401): a frase do CRON_SEGREDO não é a mesma dos dois lados.',
        'Confira o segredo CRON_SEGREDO no Supabase (Edge Functions, Secrets) e o x-cron-segredo no LIGAR-WHATSAPP.sql.');
    elsif v_status = 404 then
      v_itens := v_itens || public.saude_item('funcao_envio', 'problema', 'Função de envio',
        'a função enviar-notificacoes não está publicada (404).',
        'No GitHub: Actions, "Publicar as funções", Run workflow.');
    elsif v_status = 503 then
      v_itens := v_itens || public.saude_item('funcao_envio', 'problema', 'Função de envio',
        'faltam WHATSAPP_TOKEN e/ou WHATSAPP_PHONE_ID nos segredos da função (503).',
        'Cadastre os dois no Supabase (Edge Functions, Secrets).');
    elsif v_status >= 400 then
      v_itens := v_itens || public.saude_item('funcao_envio', 'problema', 'Função de envio',
        'a função de envio respondeu com erro ' || v_status || ': '
        || coalesce(nullif(btrim(v_conteudo), ''), 'sem detalhe') || '.',
        'Abra os logs da função enviar-notificacoes no Supabase (Edge Functions).');
    elsif v_erros_r > 5 then
      v_itens := v_itens || public.saude_item('funcao_envio', 'atencao', 'Função de envio',
        v_erros_r || ' das últimas ' || v_total_r || ' chamadas deram erro; a última foi bem.');
    else
      v_itens := v_itens || public.saude_item('funcao_envio', 'ok', 'Função de envio',
        'respondendo (última resposta: ' || v_status || ').');
    end if;
  end if;

  -- 4. A fila. Atrasada é a que já devia ter saído há 5 minutos, não está
  -- esperando nova tentativa e não está parada pela franquia do restaurante (essa
  -- espera de propósito, e entra no negócio, mais abaixo).
  select count(*), min(n.quando) into v_atrasadas, v_antiga
    from public.notificacoes n
   where n.status = 'pendente' and n.erro_codigo is null
     and n.quando < now() - interval '5 minutes'
     and (n.proxima_em is null or n.proxima_em < now())
     and public.pode_enviar_tipo(n.salao_id, n.tipo);
  select count(*) into v_presas
    from public.notificacoes n
   where n.status = 'enviando'
     and coalesce(n.proxima_em, n.quando + interval '1 hour') < now();
  select count(*) filter (where n.quando <= now() and not public.pode_enviar_tipo(n.salao_id, n.tipo)),
         count(*)
    into v_bloqueadas, v_pendentes
    from public.notificacoes n where n.status = 'pendente';

  if v_atrasadas > 0 or v_presas > 0 then
    v_itens := v_itens || public.saude_item('fila', 'problema', 'Fila de mensagens',
      concat_ws(' ',
        case when v_atrasadas > 0 then v_atrasadas || ' mensagem(ns) atrasada(s): a mais antiga devia ter saído em '
             || to_char(v_antiga at time zone 'America/Sao_Paulo', hm) || '.' end,
        case when v_presas > 0 then v_presas || ' presa(s) no meio do envio.' end),
      'Veja o despertador e a função de envio acima. Se os dois estiverem certos, abra os logs da função enviar-notificacoes.');
  else
    v_itens := v_itens || public.saude_item('fila', 'ok', 'Fila de mensagens',
      'nenhuma mensagem atrasada (' || v_pendentes || ' na fila para mais tarde).');
  end if;

  -- 5. As falhas: as que estão tentando de novo agora, e as das últimas 24h.
  select count(*), mode() within group (order by n.erro_codigo)
    into v_falhando, v_cod_agora
    from public.notificacoes n where n.status = 'pendente' and n.erro_codigo is not null;
  select count(*), mode() within group (order by n.erro_codigo)
    into v_falhou24, v_cod_24
    from public.notificacoes n
   where n.status = 'falhou' and n.quando > now() - interval '24 hours';
  select count(*), max(n.enviado_em) into v_enviadas, v_ultimo
    from public.notificacoes n
   where n.status in ('enviado', 'entregue', 'lido')
     and n.enviado_em > now() - interval '24 hours';
  select n.erro_codigo into v_grave
    from public.notificacoes n
   where public.saude_erro_grave(n.erro_codigo)
     and ((n.status = 'pendente') or (n.status = 'falhou' and n.quando > now() - interval '24 hours'))
   order by n.quando desc limit 1;

  if v_grave is not null then
    v_itens := v_itens || public.saude_item('falhas', 'problema', 'Envio pelo WhatsApp',
      'as mensagens estão falhando: ' || public.saude_erro_meta(v_grave),
      'Resolva na Meta ou no Supabase como dito ao lado. As que ainda estão tentando saem sozinhas depois.');
  elsif v_falhou24 >= 5 and v_falhou24 > v_enviadas then
    v_itens := v_itens || public.saude_item('falhas', 'problema', 'Envio pelo WhatsApp',
      'mais falhas que envios nas últimas 24h (' || v_falhou24 || ' falharam, '
      || v_enviadas || ' saíram). Motivo mais comum: ' || public.saude_erro_meta(v_cod_24),
      'Veja o histórico em Notificações, num restaurante, para o motivo de cada uma.');
  elsif v_falhando > 0 or v_falhou24 > 0 then
    v_itens := v_itens || public.saude_item('falhas', 'atencao', 'Envio pelo WhatsApp',
      concat_ws(' ',
        case when v_falhou24 > 0 then v_falhou24 || ' falharam nas últimas 24h (' || v_enviadas
             || ' saíram). Motivo mais comum: ' || public.saude_erro_meta(v_cod_24) end,
        case when v_falhando > 0 then v_falhando || ' tentando de novo agora: '
             || public.saude_erro_meta(v_cod_agora) end));
  else
    v_itens := v_itens || public.saude_item('falhas', 'ok', 'Envio pelo WhatsApp',
      v_enviadas || ' enviada(s) nas últimas 24h, nenhuma falha.');
  end if;

  -- 6. O negócio (só o admin vê): franquia acabando, assinatura vencendo.
  select string_agg(x.nome || ': ' || x.usado || ' de ' || x.teto, '; ' order by x.pct desc)
    into v_lista
    from (select s.nome, public.mensagens_no_mes(s.id) as usado,
                 public.teto_mensagens(s.id) as teto,
                 public.mensagens_no_mes(s.id)::numeric
                   / nullif(public.teto_mensagens(s.id), 0) as pct
            from public.saloes s
           where s.id in (select distinct n.salao_id from public.notificacoes n
                           where n.enviado_em > now() - interval '35 days')) x
   where x.teto > 0 and x.pct >= 0.9;
  if v_lista is not null then
    v_negocio := v_negocio || public.saude_item('franquia', 'atencao',
      'Restaurantes com as mensagens acabando', v_lista || '.',
      'Ofereça um plano maior ou mensagens extras.');
  end if;
  if v_bloqueadas > 0 then
    v_negocio := v_negocio || public.saude_item('franquia_parada', 'atencao',
      'Mensagens paradas pela franquia', v_bloqueadas
      || ' mensagem(ns) esperando porque a franquia do restaurante acabou.');
  end if;

  select string_agg(s.nome || case when a.vence_em >= current_date
                                   then ' vence em ' else ' venceu em ' end
                    || to_char(a.vence_em, 'DD/MM'), '; ' order by a.vence_em)
    into v_lista
    from public.assinaturas a join public.saloes s on s.id = a.salao_id
   where a.status = 'ativa'
     and a.vence_em between current_date - 7 and current_date + 3;
  if v_lista is not null then
    v_negocio := v_negocio || public.saude_item('vencimentos', 'atencao',
      'Assinaturas vencendo', v_lista || '.',
      'Quem passa do vencimento cai para o Grátis e para de receber mensagens.');
  end if;

  -- O pior de todos, só entre os do sistema: negócio não derruba o check-up.
  select case when bool_or(i->>'nivel' = 'problema') then 'problema'
              when bool_or(i->>'nivel' = 'atencao')  then 'atencao'
              else 'ok' end
    into v_nivel
    from jsonb_array_elements(v_itens) i;

  return jsonb_build_object(
    'nivel', v_nivel,
    'verificadoEm', now(),
    'itens', v_itens,
    'negocio', v_negocio,
    'numeros', jsonb_build_object(
      'enviadas24h', v_enviadas, 'falhas24h', v_falhou24,
      'pendentes', v_pendentes, 'ultimoEnvio', v_ultimo));
end $$;

/* O admin.html. Tudo, com nome de restaurante: é a plataforma olhando para si. */
create or replace function public.saude_plataforma()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma abre o check-up.'
      using errcode = 'insufficient_privilege';
  end if;
  return public.saude_verificar();
end $$;

/* A função de borda `saude`, que o UptimeRobot visita. Só o nível e as CHAVES
   do que está errado ("despertador", "falhas"…): nenhum nome de restaurante, número
   ou texto de mensagem sai daqui, porque o endereço é público. */
create or replace function public.saude_publica()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'nivel', s->>'nivel',
    'verificadoEm', s->'verificadoEm',
    'problemas', coalesce((select jsonb_agg(i->>'chave')
                             from jsonb_array_elements(s->'itens') i
                            where i->>'nivel' = 'problema'), '[]'::jsonb),
    'atencao', coalesce((select jsonb_agg(i->>'chave')
                           from jsonb_array_elements(s->'itens') i
                          where i->>'nivel' = 'atencao'), '[]'::jsonb))
    from (select public.saude_verificar() as s) x
$$;

revoke all on function public.saude_item(text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.saude_erro_meta(text)  from public, anon, authenticated;
revoke all on function public.saude_erro_grave(text) from public, anon, authenticated;
revoke all on function public.saude_verificar()      from public, anon, authenticated;
revoke all on function public.saude_publica()        from public, anon, authenticated;
revoke all on function public.saude_plataforma()     from public, anon;
grant execute on function public.saude_plataforma() to authenticated;
/* ⚠ E O CARTEIRO PRECISA DA CHAVE (a mesma lição do 13_cobranca): o
   `revoke ... from public` tira também o `service_role`, que é com quem a
   função de borda fala com o banco. */
grant execute on function public.saude_publica() to service_role;

-- ###########################################################################
-- ## 41_ficha_equipe.sql
-- ###########################################################################

-- ===========================================================================
-- 41_ficha_equipe.sql — o que só a equipe sabe: o "como fazer" de cada
-- serviço, os procedimentos (o passo a passo) e os lembretes sobre a cliente
--
-- Os pedidos: "criar um lugar que o profissional consiga fazer o
-- procedimento, exemplo: coloração loiro perolado, quais as tintas e como
-- lavar o cabelo" e "no cadastro da cliente Maria, marcar algo que lembre
-- dela: essa não gosta de conversar, ou dá problema na hora do pagamento".
--
-- ── 1) O COMO FAZER MORA NO SERVIÇO ─────────────────────────────────────────
-- `servicos.procedimento`: as tintas, os tempos, a lavagem. A tabela de
-- serviços já é só da equipe (35_acesso.sql), e o link da cliente lê o
-- cardápio pela `vitrine()`, que escolhe as colunas uma a uma — esta não vai.
--
-- ── 2) OS LEMBRETES SÃO OUTRA TABELA, E NÃO UM CAMPO NA FICHA ───────────────
-- A cliente com conta LÊ a própria ficha (`cli_eu`, 02_rls.sql): é dado dela,
-- a LGPD manda deixar ver. "Dá problema na hora do pagamento" escrito no
-- `obs` ela leria pela API. O 02 já tinha deixado escrito: anotação interna
-- que a cliente não lê vira outra tabela, e não um campo escondido nesta.
--
-- Uma linha por cliente: as marcas tocadas na tela ("Prefere não conversar",
-- "Atenção no pagamento"...) e um texto livre. Quem lê e escreve é a equipe
-- do restaurante — a profissional que vai atender é quem mais precisa saber.
--
-- ── 3) OS PROCEDIMENTOS: UM TÓPICO PRÓPRIO ──────────────────────────────────
-- "Tem coloração que uma é diferente da outra": o mesmo serviço Coloração é
-- Morena iluminada para uma cliente e Loiro perolado para outra. Por isso, além
-- do como fazer do serviço, a tabela `procedimentos`: o dono cria quantos
-- quiser, cada um com os produtos e o passo a passo, e pode ligar ao serviço.
-- No horário daquele serviço, a profissional vê os procedimentos dele.
-- A equipe lê; quem escreve é a gestão (como em Serviços). A cliente não lê.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O COMO FAZER DO SERVIÇO
-- ---------------------------------------------------------------------------
alter table public.servicos add column if not exists procedimento text;
do $$ begin
  alter table public.servicos add constraint servicos_procedimento_tamanho
    check (procedimento is null or length(procedimento) <= 4000);
exception when duplicate_object then null; end $$;

-- ---------------------------------------------------------------------------
-- 2) OS LEMBRETES DA EQUIPE SOBRE A CLIENTE
-- ---------------------------------------------------------------------------
create table if not exists public.clientes_lembretes (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  cliente_id    uuid not null references public.clientes(id) on delete cascade,
  marcas        text[] not null default '{}',
  texto         text,
  atualizado_em timestamptz not null default now(),
  check (cardinality(marcas) <= 12),
  check (texto is null or length(texto) <= 1000)
);
create unique index if not exists ux_lembrete_cliente on public.clientes_lembretes(cliente_id);
create index if not exists ix_lembrete_salao on public.clientes_lembretes(salao_id);

/* A cliente tem de ser do restaurante da linha: sem isto, quem é equipe de um
   restaurante gravaria lembrete apontando para a ficha de outro. A policy abaixo
   já garante que quem grava é da equipe de `salao_id`; aqui se garante que a
   ficha é desse mesmo restaurante. (Como todo gatilho do projeto, roda como dono —
   o tests/portas.test.sql cobra.) E as marcas chegam limpas: sem repetida,
   sem vazia, cada uma com até 40 letras, na ordem tocada. */
create or replace function public.tg_lembrete_cliente()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.clientes c
                  where c.id = new.cliente_id and c.salao_id = new.salao_id) then
    raise exception 'Esta cliente não é deste restaurante.' using errcode = 'check_violation';
  end if;
  new.marcas := coalesce(array(
    select m from (select left(btrim(x), 40) as m, min(o) as o
                     from unnest(new.marcas) with ordinality as t(x, o)
                    where btrim(coalesce(x, '')) <> ''
                    group by left(btrim(x), 40)) s
     order by o), '{}');
  new.texto := nullif(btrim(coalesce(new.texto, '')), '');
  if tg_op = 'UPDATE' then new.atualizado_em := now(); end if;
  return new;
end $$;

drop trigger if exists tg_lembrete_cliente on public.clientes_lembretes;
create trigger tg_lembrete_cliente
  before insert or update on public.clientes_lembretes
  for each row execute function public.tg_lembrete_cliente();

-- ---------------------------------------------------------------------------
-- 3) QUEM LÊ, QUEM ESCREVE
--
-- A equipe do restaurante, inteira: dono, recepção e profissional. A cliente não
-- tem policy aqui — nem logada, nem pelo link. O anônimo não tem nem grant.
-- ---------------------------------------------------------------------------
alter table public.clientes_lembretes enable row level security;

drop policy if exists lembretes_equipe on public.clientes_lembretes;
create policy lembretes_equipe on public.clientes_lembretes
  for all to authenticated
  using (public.e_equipe(salao_id)) with check (public.e_equipe(salao_id));

grant select, insert, update, delete on public.clientes_lembretes to authenticated;
revoke all on public.clientes_lembretes from anon;
revoke all on function public.tg_lembrete_cliente() from public, anon, authenticated;

-- A trava do modo suporte (38_suporte.sql) vale aqui como nas outras tabelas
-- do restaurante: a plataforma olhando o painel não escreve sem "Liberar edição".
do $$ begin
  if to_regprocedure('public.tg_suporte()') is not null then
    drop trigger if exists zz_suporte on public.clientes_lembretes;
    create trigger zz_suporte after insert or update or delete on public.clientes_lembretes
      for each row execute function public.tg_suporte();
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 4) OS PROCEDIMENTOS
-- ---------------------------------------------------------------------------
create table if not exists public.procedimentos (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  nome          text not null,
  servico_id    uuid references public.servicos(id) on delete set null,
  produtos      text,
  passos        text,
  criado_em     timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  check (length(btrim(nome)) between 1 and 80),
  check (produtos is null or length(produtos) <= 2000),
  check (passos is null or length(passos) <= 8000)
);
create index if not exists ix_procedimentos_salao on public.procedimentos(salao_id);

/* O serviço ligado tem de ser do mesmo restaurante: sem isto, a gestão de um restaurante
   penduraria o procedimento num serviço de outro. Roda como dono, como todo
   gatilho do projeto; a policy abaixo já garante que quem grava é gestão de
   `salao_id`. */
create or replace function public.tg_procedimento()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.servico_id is not null and not exists (
       select 1 from public.servicos s where s.id = new.servico_id and s.salao_id = new.salao_id) then
    raise exception 'Este serviço não é deste restaurante.' using errcode = 'check_violation';
  end if;
  new.nome := btrim(new.nome);
  new.produtos := nullif(btrim(coalesce(new.produtos, '')), '');
  new.passos := nullif(btrim(coalesce(new.passos, '')), '');
  if tg_op = 'UPDATE' then new.atualizado_em := now(); end if;
  return new;
end $$;

drop trigger if exists tg_procedimento on public.procedimentos;
create trigger tg_procedimento
  before insert or update on public.procedimentos
  for each row execute function public.tg_procedimento();

alter table public.procedimentos enable row level security;

drop policy if exists procedimentos_ler on public.procedimentos;
create policy procedimentos_ler on public.procedimentos
  for select to authenticated using (public.e_equipe(salao_id));
drop policy if exists procedimentos_escrever on public.procedimentos;
create policy procedimentos_escrever on public.procedimentos
  for all to authenticated
  using (public.e_gestor(salao_id)) with check (public.e_gestor(salao_id));

grant select, insert, update, delete on public.procedimentos to authenticated;
revoke all on public.procedimentos from anon;
revoke all on function public.tg_procedimento() from public, anon, authenticated;

do $$ begin
  if to_regprocedure('public.tg_suporte()') is not null then
    drop trigger if exists zz_suporte on public.procedimentos;
    create trigger zz_suporte after insert or update or delete on public.procedimentos
      for each row execute function public.tg_suporte();
  end if;
end $$;

-- ###########################################################################
-- ## 42_travas.sql
-- ###########################################################################

-- ===========================================================================
-- 42_travas.sql — o que a auditoria de segurança achou, fechado no banco
--
-- O pedido: "conferir a segurança do meu app". A auditoria passou por todas
-- as tabelas, todas as funções que se chamam de fora, as funções do servidor
-- e as fotos. Quase tudo já estava trancado. Três portas não:
--
--   1. a dona de um restaurante SUSPENSO pela plataforma se reativava sozinha:
--      `salao_gerir` deixa a gestão editar a linha do restaurante, e a coluna
--      `status` ia junto — pela API, sem passar pela tela;
--   2. qualquer conta lia a linha INTEIRA de qualquer restaurante (o `cfg` todo):
--      virar "cliente" de um restaurante é um insert livre (`vinc_virar_cliente`,
--      é o que o link faz), e `tem_acesso()` conta a cliente;
--   3. `porque_nao_cabe()` dizia nome de cliente e motivo de bloqueio a
--      qualquer conta logada — essa é fechada no próprio 14_motor.sql.
--
-- Os outros achados (o painel dentro de um quadro de outro site, o e-mail na
-- tela de entrar) são das páginas, e não daqui.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O STATUS DO RESTAURANTE É DA PLATAFORMA
--
-- Ativo, suspenso, cancelado: quem decide é a `definir_status_salao()`, que
-- só a plataforma chama. A data de criação vai junto: é histórico, e o painel
-- da plataforma lê. Pela internet (anon/authenticated), sem ser a plataforma,
-- as duas não mudam. O SQL Editor, o worker e o service_role passam (o `role`
-- deles não é anon nem authenticated), como passam no modo suporte (38).
-- ---------------------------------------------------------------------------
create or replace function public.tg_salao_campos_da_plataforma()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('role', true), 'none') not in ('anon', 'authenticated')
     or public.is_super()
     or coalesce(current_setting('pedihub.plataforma', true), '') = 'sim' then
    return new;
  end if;
  if new.status is distinct from old.status then
    raise exception 'Só a plataforma muda a situação do restaurante (ativo, suspenso ou cancelado).'
      using errcode = 'insufficient_privilege';
  end if;
  if new.criado_em is distinct from old.criado_em then
    raise exception 'A data de criação do restaurante não muda.'
      using errcode = 'insufficient_privilege';
  end if;
  return new;
end $$;

drop trigger if exists tg_salao_campos_da_plataforma on public.saloes;
create trigger tg_salao_campos_da_plataforma
  before update on public.saloes
  for each row execute function public.tg_salao_campos_da_plataforma();

revoke all on function public.tg_salao_campos_da_plataforma() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2) A LINHA DO RESTAURANTE É DA EQUIPE
--
-- A cliente lê o restaurante pela `vitrine()`, que escolhe campo por campo o que a
-- página mostra — e diz por quê: o `cfg` é jsonb, cresce, e devolvê-lo por
-- atacado é um vazamento esperando a próxima chave. A tabela, então, fica
-- com quem trabalha no restaurante (e a plataforma, que o `e_equipe()` já inclui).
-- Nenhuma página da cliente lê a tabela: o `salaoPorSlug()` do dados.js
-- também passa pela vitrine.
-- ---------------------------------------------------------------------------
drop policy if exists salao_ler on public.saloes;
create policy salao_ler on public.saloes for select to authenticated
  using ( public.e_equipe(id) );

-- ###########################################################################
-- ## 43_pacote_agenda.sql
-- ###########################################################################

-- ===========================================================================
-- 43_pacote_agenda.sql — o pacote com agenda fixa, e o pagamento do pacote
--
-- O pedido: "incluir uma cliente no pacote e já agendar 4 semanas para ela —
-- ela paga mensal e vai toda terça às 14h. Na primeira terça faz mão, na
-- segunda mão e pé, na terceira só mão, na quarta mão e pé." E, logo depois:
-- "como faço a parte de pagamento para a cliente?"
--
-- ── 1) MONTAR O PACOTE: O VÍNCULO E AS SEMANAS, TUDO OU NADA ───────────────
-- `montar_pacote()` vincula a cliente e já marca cada semana, com os serviços
-- daquela semana. Antes de marcar, confere TODAS: data que passou, dia em que
-- o pacote não vale, serviço de fora do pacote, horário ocupado, bloqueio,
-- fora da jornada. Se uma semana não cabe, nada é gravado e a resposta diz
-- qual semana e por quê — a tela deixa trocar só aquela e tentar de novo.
-- Pacote pela metade (duas terças marcadas, duas não) é pior que nenhum.
--
-- ── 2) UMA MENSAGEM SÓ, COM TODAS AS DATAS ─────────────────────────────────
-- Cada horário marcado gera a sua confirmação — quatro mensagens da franquia
-- para dizer uma coisa. Aqui a primeira leva as quatro datas ("04/11, 11/11,
-- 18/11 e 25/11 às 14:00") e as outras saem da fila. É o MESMO modelo de
-- confirmação já aprovado na Meta: a lista vai no lugar da data, e nenhum
-- modelo novo precisa de aprovação. O lembrete da véspera continua saindo
-- para cada uma.
--
-- ── 3) O PAGAMENTO VIRA COMANDA, COMO TODO DINHEIRO DO SISTEMA ─────────────
-- Até aqui o preço do pacote era só referência: cada sessão sai a R$ 0,00, e
-- o dinheiro do pacote não aparecia em faturamento nenhum. O 28 já tinha
-- decidido que dinheiro tem UM caminho — comanda fechada — e o relatório, o
-- painel do dia e o dashboard leem só esse. Então `receber_pacote()` monta
-- uma comanda automática com o item "Pacote …" e o pagamento, e fecha. Sem
-- profissional no item: a venda do pacote não gera comissão, como a sessão
-- de pacote já não gerava (28).
--
-- O pacote "a receber" é o vínculo com valor combinado e sem `pago_em`. A
-- mensagem para a cliente deixa de dizer "já pago" enquanto ele estiver
-- assim (21_notificacoes.sql).
--
-- ── QUEM ──────────────────────────────────────────────────────────────────
-- O balcão e a gestão (`ve_agenda_toda`): quem marca horário e recebe
-- dinheiro no restaurante. Criar e editar o pacote (preço, sessões) continua sendo
-- da gestão; tirar a cliente do pacote também (27).
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O PAGAMENTO NO VÍNCULO
-- ---------------------------------------------------------------------------
alter table public.pacote_clientes add column if not exists valor numeric(10,2);
alter table public.pacote_clientes add column if not exists pago_em timestamptz;
alter table public.pacote_clientes add column if not exists forma_pagamento text;
alter table public.pacote_clientes add column if not exists comanda_id uuid
  references public.comandas(id) on delete set null;
do $$ begin
  alter table public.pacote_clientes add constraint pacote_clientes_valor_check
    check (valor is null or valor >= 0);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.pacote_clientes add constraint pacote_clientes_forma_check
    check (forma_pagamento is null
           or forma_pagamento in ('pix', 'dinheiro', 'debito', 'credito', 'transferencia'));
exception when duplicate_object then null; end $$;

-- ---------------------------------------------------------------------------
-- 2) RECEBER O PAGAMENTO DO PACOTE
-- ---------------------------------------------------------------------------
/* Os lembretes que ainda vão sair (da cliente e da equipe) são reescritos
   quando o pacote é pago, ou o pagamento é desfeito: a mensagem leva o valor
   e o pagamento do pacote (21, `pecas_agendamento`), e o lembrete da véspera
   não pode dizer "a pagar no restaurante" de um pacote que já foi pago. O que já
   saiu não se mexe. */
create or replace function public.refazer_textos_do_pacote(p_pacote_cliente uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.notificacoes n
     set corpo = coalesce(public.texto_agendamento(n.agendamento_id, 'lembrete'), n.corpo),
         variaveis = coalesce(public.variaveis_agendamento(n.agendamento_id, 'lembrete'), n.variaveis),
         modelo = public.modelo_de('lembrete')
   where n.tipo = 'lembrete' and n.status = 'pendente'
     and n.agendamento_id in (select a.id from public.agendamentos a
                               where a.pacote_cliente_id = p_pacote_cliente);
  update public.notificacoes n
     set corpo = coalesce(public.texto_lembrete_equipe(n.agendamento_id, n.profissional_id), n.corpo),
         variaveis = coalesce(public.variaveis_lembrete_equipe(n.agendamento_id, n.profissional_id), n.variaveis),
         modelo = public.modelo_de('lembrete_equipe')
   where n.tipo = 'lembrete_equipe' and n.status = 'pendente'
     and n.agendamento_id in (select a.id from public.agendamentos a
                               where a.pacote_cliente_id = p_pacote_cliente);
end $$;

create or replace function public.receber_pacote(
  p_pacote_cliente uuid, p_forma text, p_valor numeric default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r record; v_valor numeric(10,2); v_comanda uuid; v_ids uuid[]; v_id uuid;
begin
  select pc.*, p.salao_id, p.nome as pacote_nome into r
    from public.pacote_clientes pc
    join public.pacotes p on p.id = pc.pacote_id
   where pc.id = p_pacote_cliente;
  if r.id is null then
    raise exception 'Não achei este pacote da cliente.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(r.salao_id) then
    raise exception 'Só o balcão e a gestão registram pagamento.'
      using errcode = 'insufficient_privilege';
  end if;
  if r.cancelado_em is not null then
    raise exception 'Este pacote foi cancelado.' using errcode = 'check_violation';
  end if;
  if r.pago_em is not null then
    raise exception 'Este pacote já está pago.' using errcode = 'check_violation';
  end if;
  if coalesce(p_forma, '') not in ('pix', 'dinheiro', 'debito', 'credito', 'transferencia') then
    raise exception 'Escolha como ela pagou: Pix, dinheiro, cartão ou transferência.'
      using errcode = 'check_violation';
  end if;
  v_valor := round(coalesce(p_valor, r.valor, 0), 2);
  if v_valor <= 0 then
    raise exception 'Diga quanto ela pagou.' using errcode = 'check_violation';
  end if;

  insert into public.comandas (salao_id, cliente_id, automatica)
       values (r.salao_id, r.cliente_id, true)
    returning id into v_comanda;
  insert into public.comanda_itens (comanda_id, tipo, descricao, qtd, preco_unit)
       values (v_comanda, 'servico', 'Pacote ' || r.pacote_nome, 1, v_valor);
  insert into public.pagamentos (comanda_id, forma, valor)
       values (v_comanda, p_forma, v_valor);
  update public.comandas set status = 'fechada', fechada_em = now() where id = v_comanda;

  update public.pacote_clientes
     set valor = v_valor, pago_em = now(), forma_pagamento = p_forma, comanda_id = v_comanda
   where id = p_pacote_cliente;

  /* ⚠ AS SESSÕES RESERVADAS VIRAM CONFIRMADAS. "O pacote precisa estar pago
     para marcar": vendido a receber, com agenda fixa, as semanas nascem
     pendentes (reservadas, esperando o pagamento) e a cliente ainda não
     recebe nada. Pago, as que ainda vêm são confirmadas — o gatilho do 29
     põe a confirmação e o lembrete de cada uma na fila — e as confirmações
     viram uma mensagem só, com todas as datas (ou a lista do pacote, 45). O
     lembrete que tinha sido cancelado (pagamento desfeito e refeito) volta. */
  select coalesce(array_agg(a.id order by a.inicio), '{}') into v_ids
    from public.agendamentos a
   where a.pacote_cliente_id = p_pacote_cliente and a.status = 'pendente'
     and a.arquivado_em is null and a.inicio > now();
  if cardinality(v_ids) > 0 then
    update public.agendamentos set status = 'confirmado' where id = any(v_ids);
    foreach v_id in array v_ids loop
      perform public.refazer_lembrete_cliente(v_id);
      perform public.refazer_lembrete_equipe(v_id);
    end loop;
    perform public.juntar_mensagens_do_pacote(v_ids, r.pacote_nome);
  end if;
  perform public.refazer_textos_do_pacote(p_pacote_cliente);
  return jsonb_build_object('ok', true, 'comanda', v_comanda, 'valor', v_valor,
                            'confirmadas', cardinality(v_ids));
end $$;

/* Lançou como pago por engano: a comanda automática sai (o faturamento volta
   ao que era) e o pacote volta a "a receber". Só a gestão desfaz dinheiro. */
create or replace function public.desfazer_recebimento_pacote(p_pacote_cliente uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r record;
begin
  select pc.*, p.salao_id into r
    from public.pacote_clientes pc join public.pacotes p on p.id = pc.pacote_id
   where pc.id = p_pacote_cliente;
  if r.id is null then
    raise exception 'Não achei este pacote da cliente.' using errcode = 'check_violation';
  end if;
  if not public.e_gestor(r.salao_id) then
    raise exception 'Só o proprietário ou um administrador desfaz um recebimento.'
      using errcode = 'insufficient_privilege';
  end if;
  if r.pago_em is null then
    raise exception 'Este pacote ainda não foi pago.' using errcode = 'check_violation';
  end if;
  update public.pacote_clientes
     set pago_em = null, forma_pagamento = null, comanda_id = null
   where id = p_pacote_cliente;
  delete from public.comandas where id = r.comanda_id and automatica;
  /* A mesma regra ao contrário: sem pagamento, as sessões que ainda vêm
     voltam a ser só reserva, e os lembretes delas saem da fila. Pago de
     novo, voltam (`receber_pacote`). O que já aconteceu fica como está. */
  update public.agendamentos set status = 'pendente'
   where pacote_cliente_id = p_pacote_cliente and status = 'confirmado'
     and arquivado_em is null and inicio > now();
  update public.notificacoes n
     set status = 'cancelado', motivo = 'o pagamento do pacote foi desfeito'
   where n.status = 'pendente'
     and (n.chave = 'pacote_agenda:' || p_pacote_cliente
          or (n.tipo in ('lembrete', 'lembrete_equipe', 'confirmacao')
              and n.agendamento_id in (select a.id from public.agendamentos a
                                        where a.pacote_cliente_id = p_pacote_cliente
                                          and a.status = 'pendente')));
  perform public.refazer_textos_do_pacote(p_pacote_cliente);
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- 3) AS DATAS ESCRITAS COMO GENTE ESCREVE, E A MENSAGEM ÚNICA
-- ---------------------------------------------------------------------------
/* "04/11, 11/11, 18/11 e 25/11", com a hora mais comum à parte. A semana em
   outro horário leva o dela entre parênteses: "18/11 (15:00)". */
create or replace function public.datas_do_pacote(p_ids uuid[])
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_fuso text; v_hora text; v_lista text[];
begin
  select coalesce(sa.fuso, 'America/Sao_Paulo') into v_fuso
    from public.agendamentos a join public.saloes sa on sa.id = a.salao_id
   where a.id = p_ids[1];
  select mode() within group (order by to_char(a.inicio at time zone v_fuso, 'HH24:MI'))
    into v_hora
    from public.agendamentos a where a.id = any(p_ids);
  select array_agg(to_char(a.inicio at time zone v_fuso, 'DD/MM')
                   || case when to_char(a.inicio at time zone v_fuso, 'HH24:MI') <> v_hora
                           then ' (' || to_char(a.inicio at time zone v_fuso, 'HH24:MI') || ')'
                           else '' end
                   order by a.inicio)
    into v_lista
    from public.agendamentos a where a.id = any(p_ids);
  return jsonb_build_object('hora', v_hora, 'datas',
    case when cardinality(v_lista) <= 1 then coalesce(v_lista[1], '')
         else array_to_string(v_lista[1:cardinality(v_lista) - 1], ', ')
              || ' e ' || v_lista[cardinality(v_lista)] end);
end $$;

create or replace function public.juntar_mensagens_do_pacote(p_ids uuid[], p_pacote text)
returns void language plpgsql security definer set search_path = public as $$
declare d jsonb; v_datas text; v_hora text; v_serv text; v_data1 text; v_serv1 text; v_fuso text;
begin
  if cardinality(p_ids) < 2 then return; end if;
  d := public.datas_do_pacote(p_ids);
  v_datas := public.variavel_limpa(d->>'datas');
  v_hora  := public.variavel_limpa(d->>'hora');
  v_serv  := public.variavel_limpa('pacote ' || p_pacote);
  select to_char(a.inicio at time zone coalesce(sa.fuso, 'America/Sao_Paulo'), 'DD/MM/YYYY'),
         coalesce((select string_agg(sv.nome, ' + ' order by asv.ordem)
                     from public.agendamento_servicos asv
                     join public.servicos sv on sv.id = asv.servico_id
                    where asv.agendamento_id = a.id), 'atendimento')
    into v_data1, v_serv1
    from public.agendamentos a join public.saloes sa on sa.id = a.salao_id
   where a.id = p_ids[1];

  -- As outras semanas: a confirmação e o aviso de "novo" saem da fila. O
  -- lembrete da véspera fica. Cancelado, e não apagado: a chave continua
  -- ocupada, e um gatilho que rode de novo não recria a mensagem.
  update public.notificacoes
     set status = 'cancelado', motivo = 'pacote: uma mensagem só, com todas as datas'
   where agendamento_id = any(p_ids[2:])
     and tipo in ('confirmacao', 'novo') and status = 'pendente';

  /* Com o modelo do pacote ligado (45, `agenda_do_pacote`), a cliente recebe
     a LISTA: cada data, a hora e o que ela faz naquele dia ("ter 04/11 às
     14:00 (Mão)"). Aí a confirmação da primeira também sai — é a lista que
     confirma. Desligado, segue o jeito de antes: a confirmação de sempre,
     com as datas juntas. */
  /* Reservadas esperando o pagamento (pendentes): a cliente ainda não
     recebe nada — nem a lista. Quem atende recebe o aviso de sempre (abaixo).
     Pago, o `receber_pacote` chama esta função de novo, já confirmadas. */
  if exists (select 1 from public.agendamentos a where a.id = p_ids[1] and a.status = 'pendente') then
    null;
  elsif public.agenda_do_pacote(p_ids, p_pacote) then
    update public.notificacoes
       set status = 'cancelado', motivo = 'pacote: a lista de horários vai numa mensagem só'
     where agendamento_id = p_ids[1] and tipo = 'confirmacao' and status = 'pendente';
  else
    -- A primeira leva todas. Confirmação: {{2}} data, {{3}} hora, {{4}} serviço.
    update public.notificacoes
       set variaveis = jsonb_set(jsonb_set(jsonb_set(variaveis,
                         '{1}', to_jsonb(v_datas)), '{2}', to_jsonb(v_hora)), '{3}', to_jsonb(v_serv)),
           corpo = replace(replace(corpo, v_data1, d->>'datas'), v_serv1, 'pacote ' || p_pacote)
     where agendamento_id = p_ids[1] and tipo = 'confirmacao' and status = 'pendente'
       and jsonb_typeof(variaveis) = 'array' and jsonb_array_length(variaveis) >= 4;
  end if;
  -- Aviso de "novo" para quem atende: {{3}} serviço, {{4}} data, {{5}} hora.
  update public.notificacoes
     set variaveis = jsonb_set(jsonb_set(jsonb_set(variaveis,
                       '{2}', to_jsonb(v_serv)), '{3}', to_jsonb(v_datas)), '{4}', to_jsonb(v_hora)),
         corpo = replace(replace(corpo, v_data1, d->>'datas'), v_serv1, 'pacote ' || p_pacote)
   where agendamento_id = p_ids[1] and tipo = 'novo' and status = 'pendente'
     and jsonb_typeof(variaveis) = 'array' and jsonb_array_length(variaveis) >= 5;
end $$;

-- ---------------------------------------------------------------------------
-- 4) MONTAR O PACOTE
--
-- p_semanas: [{ "inicio": "2026-11-04T14:00:00-03:00", "servicos": [uuid…] }, …]
-- Vazio: só vincula (o jeito de antes), com o pagamento.
-- p_forma nula: o pacote fica "a receber" pelo p_valor. Com forma: já pago.
-- ---------------------------------------------------------------------------
create or replace function public.montar_pacote(
  p_pacote uuid, p_cliente uuid, p_valor numeric default null, p_forma text default null,
  p_profissional uuid default null, p_semanas jsonb default '[]'::jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_pac public.pacotes%rowtype;
  v_fuso text; v_n int; i int; w jsonb;
  v_ini timestamptz; v_fim timestamptz; v_servs uuid[]; v_motivo text;
  v_inis timestamptz[] := '{}'; v_fins timestamptz[] := '{}';
  v_semanas jsonb := '[]'::jsonb; v_problema boolean := false;
  v_primeiro date; v_vence date; v_dia date;
  v_pc uuid; v_ag uuid; v_ids uuid[] := '{}'; v_ordem int; s record;
  v_reserva boolean;
begin
  select * into v_pac from public.pacotes p where p.id = p_pacote and p.ativo;
  if v_pac.id is null then
    raise exception 'Pacote não encontrado ou desativado.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(v_pac.salao_id) then
    raise exception 'Só o balcão e a gestão vinculam cliente ao pacote.'
      using errcode = 'insufficient_privilege';
  end if;
  perform public.exigir_recurso(v_pac.salao_id, 'pacotes', 'Vender pacote');
  if not exists (select 1 from public.clientes c
                  where c.id = p_cliente and c.salao_id = v_pac.salao_id) then
    raise exception 'Esta cliente não é deste restaurante.' using errcode = 'check_violation';
  end if;
  if p_valor is not null and p_valor < 0 then
    raise exception 'O valor do pacote não pode ser negativo.' using errcode = 'check_violation';
  end if;
  if p_forma is not null and coalesce(p_valor, 0) <= 0 then
    raise exception 'Diga quanto ela pagou.' using errcode = 'check_violation';
  end if;

  p_semanas := coalesce(p_semanas, '[]'::jsonb);
  -- A lista vazia às vezes chega como `{}` (array vazio convertido no
  -- caminho): é "nenhuma semana", e não formato errado.
  if p_semanas = '{}'::jsonb then p_semanas := '[]'::jsonb; end if;
  if jsonb_typeof(p_semanas) <> 'array' then
    raise exception 'As semanas vieram num formato que não entendo.' using errcode = 'check_violation';
  end if;
  v_n := jsonb_array_length(p_semanas);
  if v_n > v_pac.sessoes then
    raise exception 'O pacote tem % sessões, e você marcou % semanas.', v_pac.sessoes, v_n
      using errcode = 'check_violation';
  end if;
  select coalesce(sa.fuso, 'America/Sao_Paulo') into v_fuso
    from public.saloes sa where sa.id = v_pac.salao_id;

  if v_n > 0 then
    if not exists (select 1 from public.profissionais pr
                    where pr.id = p_profissional and pr.salao_id = v_pac.salao_id and pr.ativo) then
      raise exception 'Escolha quem vai atender.' using errcode = 'check_violation';
    end if;
    -- A validade conta da PRIMEIRA sessão: o pacote que começa daqui a dez
    -- dias não pode perder a última terça por ter sido montado hoje.
    begin
      select min(((x->>'inicio')::timestamptz at time zone v_fuso)::date) into v_primeiro
        from jsonb_array_elements(p_semanas) x;
    exception when others then
      raise exception 'Uma das datas veio num formato que não entendo.' using errcode = 'check_violation';
    end;
    v_vence := v_primeiro + v_pac.validade_dias;

    for i in 0 .. v_n - 1 loop
      w := p_semanas->i;
      v_ini := (w->>'inicio')::timestamptz;
      v_servs := coalesce(array(select x::uuid from jsonb_array_elements_text(
                   case when jsonb_typeof(w->'servicos') = 'array' then w->'servicos' else '[]'::jsonb end) x),
                 '{}');
      v_dia := (v_ini at time zone v_fuso)::date;
      v_fim := null;
      v_motivo := case
        when cardinality(v_servs) = 0 then 'Escolha o que ela faz nesta semana.'
        when exists (select 1 from unnest(v_servs) sv(id)
                      where not exists (select 1 from public.pacote_servicos ps
                                         where ps.pacote_id = p_pacote and ps.servico_id = sv.id))
          then 'Um dos serviços desta semana não está no pacote.'
        when v_ini <= now() then 'Esta data já passou.'
        when not (extract(dow from v_dia)::smallint = any(v_pac.dias))
          then 'O pacote vale só ' || public.dias_por_extenso(v_pac.dias) || '.'
        when v_dia > v_vence
          then 'Passa da validade do pacote (vence em ' || to_char(v_vence, 'DD/MM') || ').'
      end;
      if v_motivo is null then
        v_fim := v_ini + make_interval(mins => public.duracao_dos_servicos(p_profissional, v_servs));
        v_motivo := public.porque_nao_cabe(p_profissional, v_ini, v_fim, null);
      end if;
      if v_motivo is null and exists (
           select 1 from unnest(v_inis, v_fins) as o(ini, fim)
            where o.ini < v_fim and v_ini < o.fim) then
        v_motivo := 'Bate com outra semana deste mesmo pacote.';
      end if;
      v_inis := v_inis || v_ini;
      v_fins := v_fins || coalesce(v_fim, v_ini);
      v_problema := v_problema or v_motivo is not null;
      v_semanas := v_semanas || jsonb_build_object('semana', i + 1, 'ok', v_motivo is null,
                                                   'motivo', v_motivo);
    end loop;

    if v_problema then
      return jsonb_build_object('ok', false, 'semanas', v_semanas);
    end if;
  else
    v_vence := public.hoje_no_salao(v_pac.salao_id) + v_pac.validade_dias;
  end if;

  /* A receber (valor combinado, sem forma): as semanas nascem RESERVADAS —
     pendentes, guardando o horário, sem confirmação para a cliente. Viram
     confirmadas quando o restaurante registra o pagamento (`receber_pacote`). */
  v_reserva := p_forma is null and coalesce(p_valor, 0) > 0;

  insert into public.pacote_clientes (pacote_id, cliente_id, sessoes, vence_em, valor)
       values (p_pacote, p_cliente, v_pac.sessoes, v_vence, nullif(round(coalesce(p_valor, 0), 2), 0))
    returning id into v_pc;

  -- Pago na hora: recebe ANTES de marcar as sessões. A mensagem de cada
  -- sessão nasce no insert dela e já sai sabendo que está pago (e não "a
  -- combinar"), e o lembrete de pagamento (45) nem chega a nascer.
  if p_forma is not null then
    perform public.receber_pacote(v_pc, p_forma, p_valor);
  end if;

  for i in 0 .. v_n - 1 loop
    w := p_semanas->i;
    v_servs := array(select x::uuid from jsonb_array_elements_text(w->'servicos') x);
    begin
      insert into public.agendamentos
        (salao_id, cliente_id, profissional_id, inicio, fim, status, origem,
         valor_previsto, criado_por, pacote_cliente_id)
      values (v_pac.salao_id, p_cliente, p_profissional, v_inis[i + 1], v_fins[i + 1],
              case when v_reserva then 'pendente' else 'confirmado' end, 'recepcao', 0, auth.uid(), v_pc)
      returning id into v_ag;
    exception when exclusion_violation then
      raise exception 'Alguém acabou de marcar no horário da semana %. Confira e tente de novo.', i + 1
        using errcode = 'check_violation';
    end;
    v_ordem := 1;
    -- Como o `agendar()` (09): a duração com o intervalo, o preço pela
    -- escada (o gatilho preenche) e a comissão do cadastro.
    for s in
      select sv.id, coalesce(sp.duracao_min, sv.duracao_min) + sv.intervalo_min as dur,
             coalesce(sv.comissao_pct, pr.comissao_pct, 0) as com
        from unnest(v_servs) with ordinality as pedido(id, pos)
        join public.servicos sv on sv.id = pedido.id
        join public.profissionais pr on pr.id = p_profissional
        left join public.servicos_profissionais sp
               on sp.servico_id = sv.id and sp.profissional_id = p_profissional
       order by pedido.pos
    loop
      insert into public.agendamento_servicos
        (agendamento_id, servico_id, ordem, duracao_min, preco, comissao_pct)
      values (v_ag, s.id, v_ordem, s.dur, null, s.com);
      v_ordem := v_ordem + 1;
    end loop;
    v_ids := v_ids || v_ag;
  end loop;

  perform public.juntar_mensagens_do_pacote(v_ids, v_pac.nome);

  return jsonb_build_object('ok', true, 'pacoteCliente', v_pc, 'agendamentos', to_jsonb(v_ids),
                            'venceEm', v_vence, 'reservadas', v_reserva and v_n > 0,
                            'datas', case when v_n > 0 then public.datas_do_pacote(v_ids) end);
end $$;

-- ---------------------------------------------------------------------------
-- 5) QUEM CHAMA
-- ---------------------------------------------------------------------------
revoke all on function public.receber_pacote(uuid, text, numeric) from public, anon;
revoke all on function public.desfazer_recebimento_pacote(uuid) from public, anon;
revoke all on function public.montar_pacote(uuid, uuid, numeric, text, uuid, jsonb) from public, anon;
grant execute on function public.receber_pacote(uuid, text, numeric) to authenticated;
grant execute on function public.desfazer_recebimento_pacote(uuid) to authenticated;
grant execute on function public.montar_pacote(uuid, uuid, numeric, text, uuid, jsonb) to authenticated;
-- As peças de dentro não são de ninguém.
revoke all on function public.datas_do_pacote(uuid[]) from public, anon, authenticated;
revoke all on function public.refazer_textos_do_pacote(uuid) from public, anon, authenticated;
revoke all on function public.juntar_mensagens_do_pacote(uuid[], text) from public, anon, authenticated;

-- ###########################################################################
-- ## 44_pacote_comissao.sql
-- ###########################################################################

-- ===========================================================================
-- 44_pacote_comissao.sql — a comissão da sessão de pacote
--
-- O pedido: "o pacote, e aí quem é o profissional, e aí a definição da
-- comissão?" Até aqui a sessão de pacote não gerava comissão nenhuma: ela
-- sai a R$ 0,00 (a cliente pagou adiantado) e não vira comanda (28), e a
-- venda do pacote vira comanda SEM profissional (43). Quem atendia a Maria
-- toda terça trabalhava o mês inteiro sem comissão.
--
-- ── AS DUAS DECISÕES DO DONO ──────────────────────────────────────────────
-- 1. PROPORCIONAL. O valor do pacote é repartido pelo preço cheio de cada
--    sessão: pacote de R$ 220 com mão (R$ 40), mão e pé (R$ 90), mão, mão e
--    pé — o cheio somaria R$ 260, então cada real cheio vale R$ 220/260. A
--    semana de mão vale R$ 33,85, a de mão e pé R$ 76,15. Quem faz mais,
--    ganha mais; e a soma nunca passa do que a cliente pagou.
-- 2. AO ATENDER. A comissão conta no dia em que a sessão é concluída, mesmo
--    com o pacote ainda a receber: a profissional trabalhou, e cobrar a
--    cliente é com o restaurante.
--
-- ── QUEM GANHA ────────────────────────────────────────────────────────────
-- Quem ATENDEU aquela sessão (`profissional_id` do horário), e não quem foi
-- escolhida ao montar o pacote: a terça em que a Ju faltou e a Bia atendeu é
-- da Bia. A taxa é a mesma escada de sempre (`comissao_de`, 16): o par
-- serviço+profissional, o serviço, a profissional — porcentagem sobre a
-- parte da sessão, mais o valor fixo por serviço.
--
-- ── O VALOR DA SESSÃO, QUANDO NEM TODAS ESTÃO MARCADAS ────────────────────
-- Na agenda fixa, as quatro terças existem desde o primeiro dia e a conta é
-- exata. No pacote que a cliente vai marcando pelo link, as sessões que
-- ainda não existem entram pela média do preço cheio das que já existem. A
-- comissão de cada sessão é CONGELADA no dia em que ela é atendida (como a
-- taxa do item da comanda, no 16): o mês fechado não muda depois.
--
-- ── ONDE APARECE ──────────────────────────────────────────────────────────
-- No relatório do período (`relatorio`, 12), junto da comissão das comandas,
-- por profissional; e no total de comissões do painel do dia (18). Não é
-- faturamento: o dinheiro do pacote já entrou uma vez, na venda (43).
-- ===========================================================================

create table if not exists public.pacote_comissoes (
  id                uuid primary key default gen_random_uuid(),
  salao_id          uuid not null references public.saloes(id) on delete cascade,
  agendamento_id    uuid not null references public.agendamentos(id) on delete cascade,
  pacote_cliente_id uuid references public.pacote_clientes(id) on delete set null,
  profissional_id   uuid references public.profissionais(id) on delete set null,
  base              numeric(10,2) not null check (base >= 0),
  comissao          numeric(10,2) not null check (comissao >= 0),
  atendida_em       timestamptz not null default now()
);
create unique index if not exists ux_pacote_comissao_agend on public.pacote_comissoes(agendamento_id);
create index if not exists ix_pacote_comissao_salao on public.pacote_comissoes(salao_id, atendida_em);

-- ---------------------------------------------------------------------------
-- 1) A PARTE DA SESSÃO NO VALOR DO PACOTE
--
-- O fator é "quanto vale cada real de preço cheio": o valor do pacote sobre
-- o preço cheio de todas as sessões dele (as que gastam sessão, como no 27).
-- Nunca passa de 1 — a sessão não vale mais que o preço cheio.
-- ---------------------------------------------------------------------------
create or replace function public.fator_do_pacote(p_pacote_cliente uuid)
returns numeric language plpgsql stable security definer set search_path = public as $$
declare v_valor numeric; v_sessoes int; v_soma numeric; v_n int; v_den numeric;
begin
  select coalesce(nullif(pc.valor, 0), p.preco, 0), pc.sessoes
    into v_valor, v_sessoes
    from public.pacote_clientes pc join public.pacotes p on p.id = pc.pacote_id
   where pc.id = p_pacote_cliente;
  if coalesce(v_valor, 0) <= 0 then return 0; end if;

  select coalesce(sum(x.cheio), 0), count(*) into v_soma, v_n
    from (select a.id, coalesce(sum(s.preco), 0) as cheio
            from public.agendamentos a
            join public.agendamento_servicos s on s.agendamento_id = a.id
           where a.pacote_cliente_id = p_pacote_cliente
             and a.status in ('pendente', 'confirmado', 'em_atendimento', 'concluido')
           group by a.id) x;
  if v_n = 0 or v_soma <= 0 then return 0; end if;

  -- As sessões que ainda não existem entram pela média das que existem.
  v_den := v_soma + greatest(coalesce(v_sessoes, 0) - v_n, 0) * (v_soma / v_n);
  return least(1, v_valor / v_den);
end $$;

-- ---------------------------------------------------------------------------
-- 2) O GATILHO: CONCLUIU, CONGELA; DESFEZ, SAI
-- ---------------------------------------------------------------------------
create or replace function public.tg_pacote_comissao()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_fator numeric; v_base numeric := 0; v_com numeric := 0; s record; t record;
begin
  -- Desfazer: a recepção concluiu por engano e voltou atrás.
  if tg_op = 'UPDATE' and old.status = 'concluido' and new.status <> 'concluido' then
    delete from public.pacote_comissoes where agendamento_id = new.id;
    return new;
  end if;
  if new.status <> 'concluido' or new.pacote_cliente_id is null then return new; end if;
  if tg_op = 'UPDATE' and old.status = 'concluido' then return new; end if;
  -- Quem abriu comanda para a sessão já tem a comissão no item dela.
  if exists (select 1 from public.comandas c where c.agendamento_id = new.id) then
    return new;
  end if;

  v_fator := public.fator_do_pacote(new.pacote_cliente_id);
  for s in select asv.servico_id, coalesce(asv.preco, 0) as preco
             from public.agendamento_servicos asv where asv.agendamento_id = new.id loop
    t := public.comissao_de('servico', s.servico_id, null, new.profissional_id);
    v_base := v_base + s.preco * v_fator;
    v_com := v_com + s.preco * v_fator * coalesce(t.pct, 0) / 100 + coalesce(t.fixa, 0);
  end loop;
  -- Arredonda UMA vez, na sessão: por serviço, as quatro terças de R$ 220
  -- somariam R$ 220,02.
  v_base := round(v_base, 2);
  v_com := round(v_com, 2);

  insert into public.pacote_comissoes
    (salao_id, agendamento_id, pacote_cliente_id, profissional_id, base, comissao)
  values (new.salao_id, new.id, new.pacote_cliente_id, new.profissional_id, v_base, v_com)
  on conflict (agendamento_id) do update
    set profissional_id = excluded.profissional_id, base = excluded.base,
        comissao = excluded.comissao, atendida_em = now();
  return new;
end $$;

drop trigger if exists tg_pacote_comissao on public.agendamentos;
create trigger tg_pacote_comissao
  after insert or update of status on public.agendamentos
  for each row execute function public.tg_pacote_comissao();

-- ---------------------------------------------------------------------------
-- 3) QUEM LÊ
--
-- Comissão é dinheiro da casa: a gestão lê, como o relatório (12). Ninguém
-- escreve pela API — só o gatilho.
-- ---------------------------------------------------------------------------
alter table public.pacote_comissoes enable row level security;
drop policy if exists pacote_comissoes_ler on public.pacote_comissoes;
create policy pacote_comissoes_ler on public.pacote_comissoes
  for select to authenticated using (public.e_gestor(salao_id));
grant select on public.pacote_comissoes to authenticated;
revoke insert, update, delete on public.pacote_comissoes from authenticated;
revoke all on public.pacote_comissoes from anon;
revoke all on function public.fator_do_pacote(uuid) from public, anon, authenticated;
revoke all on function public.tg_pacote_comissao() from public, anon, authenticated;

-- ###########################################################################
-- ## 45_pacote_mensagens.sql
-- ###########################################################################

-- ===========================================================================
-- 45_pacote_mensagens.sql — as duas mensagens do pacote
--
-- O pedido: depois do pacote com agenda fixa (43), "sim" para as duas
-- mensagens automáticas que faltavam:
--
--   · ÚLTIMA SESSÃO (era "renovação"): seis dias antes da última sessão, às
--     10h do restaurante, a cliente recebe "Informação sobre o seu pacote: última
--     sessão incluída terça, 01/12 às 14:00". Só quando todas as sessões
--     estão na agenda (antes disso, "a última" não é a última). Renovou
--     antes? O aviso do pacote anterior sai da fila. Sem convite para
--     renovar: com ele, a Meta aprovou o modelo como Marketing.
--   · PAGAMENTO: existiu (véspera da primeira sessão, para quem estava "a
--     receber") e saiu: o pacote a receber fica reservado até o "Recebi", e
--     aí a cliente recebe a lista de horários. Não há o que lembrar antes.
--
-- ── ⚠ SÓ SAEM COM OS MODELOS APROVADOS NA META ────────────────────────────
-- O número que manda é o do PediHub, e ele só manda modelo aprovado. Os
-- dois são novos (MODELOS.md): até a plataforma cadastrar, ver aprovados e
-- ligar no admin, NADA é posto na fila — e não um monte de mensagens para um
-- modelo que não existe (132001), que contariam como falha e sujariam o
-- histórico. O mesmo cuidado da forma de pagamento nas mensagens (21).
--
-- ── E O RESTAURANTE ESCOLHE ─────────────────────────────────────────────────────
-- Em Notificações, uma chave para cada (`notifPacoteRenova`,
-- `notifPacotePaga`), ligadas por padrão: é aviso sobre o que a cliente já
-- comprou. Contam na franquia de mensagens como a confirmação.
--
-- ── A FILA ACOMPANHA O PACOTE ─────────────────────────────────────────────
-- A mensagem nasce semanas antes de sair, e muita coisa muda no caminho: a
-- terça vira quarta, a última sessão é cancelada, o pacote é pago, renovado,
-- cancelado. Em vez de cada lugar lembrar de mexer na fila, UMA função diz o
-- que deve estar lá (`avisos_do_pacote`) e os gatilhos a chamam sempre que
-- uma dessas coisas muda. A mensagem que já saiu nunca é tocada.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O INTERRUPTOR DA PLATAFORMA
-- ---------------------------------------------------------------------------
create or replace function public.mensagens_do_pacote()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select a.valor = 'true'::jsonb from public.plataforma_ajustes a
                    where a.chave = 'mensagensPacote'), false)
$$;

-- ---------------------------------------------------------------------------
-- 2) GRAVAR UMA NA FILA (OU TIRAR)
--
-- p_motivo preenchido: ela não deve sair, e o que estava pendente é
-- cancelado com esse motivo. Vazio: ela deve sair em p_quando.
--
-- ⚠ EM CIMA DA HORA. Nova mensagem só nasce com folga (p_folga). A que já
-- estava na fila e ficou sem folga — o worker atrasou, a sessão mudou —
-- continua, com o texto refeito, se ainda chega antes da sessão (p_alvo);
-- se a sessão passou para antes dela, sai da fila.
--
-- ⚠ CANCELADA VOLTA. A chave é única: cancelada pela sessão que caiu, a
-- mensagem volta à fila apontando para a sessão nova, em vez de uma segunda
-- linha. Só volta o que nunca saiu (pendente ou cancelado).
-- ---------------------------------------------------------------------------
create or replace function public.gravar_aviso_do_pacote(
  p_salao uuid, p_tipo text, p_chave text, p_motivo text,
  p_quando timestamptz, p_folga interval, p_alvo timestamptz,
  p_destino text, p_cliente uuid, p_agendamento uuid, p_corpo text, p_variaveis jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v public.notificacoes%rowtype;
begin
  select * into v from public.notificacoes n where n.salao_id = p_salao and n.chave = p_chave;
  if p_motivo is not null then
    update public.notificacoes set status = 'cancelado', motivo = p_motivo
     where id = v.id and status = 'pendente';
    return;
  end if;
  if v.id is not null and v.status not in ('pendente', 'cancelado') then return; end if;

  if p_quando > now() + p_folga then
    if v.id is null then
      insert into public.notificacoes
        (salao_id, tipo, destino, cliente_id, agendamento_id, quando, corpo, chave, modelo, variaveis)
      values (p_salao, p_tipo, p_destino, p_cliente, p_agendamento, p_quando, p_corpo, p_chave,
              public.modelo_de(p_tipo), p_variaveis)
      on conflict (salao_id, chave) do nothing;
    else
      update public.notificacoes
         set status = 'pendente', motivo = null, quando = p_quando, destino = p_destino,
             agendamento_id = p_agendamento, corpo = p_corpo, variaveis = p_variaveis,
             modelo = public.modelo_de(p_tipo), tentativas = 0, proxima_em = null,
             erro_codigo = null, erro_msg = null
       where id = v.id;
    end if;
  elsif v.status = 'pendente' then
    if v.quando < p_alvo then
      update public.notificacoes
         set destino = p_destino, agendamento_id = p_agendamento, corpo = p_corpo,
             variaveis = p_variaveis
       where id = v.id;
    else
      update public.notificacoes
         set status = 'cancelado', motivo = 'a sessão passou para antes do aviso'
       where id = v.id;
    end if;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 3) O QUE DEVE ESTAR NA FILA, PARA UM PACOTE DA CLIENTE
-- ---------------------------------------------------------------------------
create or replace function public.avisos_do_pacote(p_pacote_cliente uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  r record; v_tel text; v_fuso text; v_prim record; v_ult record; v_quando timestamptz;
  v_nome text; v_quando_txt text; v_motivo text; v_comum text;
  v_dias text[] := array['domingo','segunda','terça','quarta','quinta','sexta','sábado'];
begin
  select pc.id, pc.cliente_id, pc.pacote_id, pc.valor, pc.pago_em, pc.cancelado_em, pc.criado_em,
         p.nome as pacote, p.salao_id, sa.nome as casa, coalesce(sa.fuso, 'America/Sao_Paulo') as fuso,
         sa.cfg, c.nome as cliente, c.telefone
    into r
    from public.pacote_clientes pc
    join public.pacotes p on p.id = pc.pacote_id
    join public.saloes sa on sa.id = p.salao_id
    join public.clientes c on c.id = pc.cliente_id
   where pc.id = p_pacote_cliente;
  if r.id is null then return; end if;
  v_fuso := r.fuso;
  v_tel := public.so_digitos(r.telefone);

  -- Renovou: o aviso de renovação do pacote anterior (o mesmo pacote, desta
  -- cliente) não sai mais.
  if r.cancelado_em is null then
    update public.notificacoes n
       set status = 'cancelado', motivo = 'pacote renovado'
     where n.salao_id = r.salao_id and n.tipo = 'pacote_renovar' and n.status = 'pendente'
       and n.chave in (select 'pacote_renovar:' || x.id from public.pacote_clientes x
                        where x.cliente_id = r.cliente_id and x.pacote_id = r.pacote_id
                          and x.id <> r.id and x.criado_em < r.criado_em);
  end if;

  -- A primeira e a última sessão vivas (as mesmas que gastam sessão, no 27).
  select a.id, a.inicio, a.status into v_prim from public.agendamentos a
   where a.pacote_cliente_id = r.id and a.arquivado_em is null
     and a.status in ('pendente', 'confirmado', 'em_atendimento', 'concluido')
   order by a.inicio limit 1;
  select a.id, a.inicio, a.status into v_ult from public.agendamentos a
   where a.pacote_cliente_id = r.id and a.arquivado_em is null
     and a.status in ('pendente', 'confirmado', 'em_atendimento', 'concluido')
   order by a.inicio desc limit 1;

  -- O que vale para as duas.
  v_comum := case
    when r.cancelado_em is not null then 'pacote cancelado'
    when not public.mensagens_do_pacote() then 'mensagens do pacote desligadas'
    when coalesce(v_tel, '') = '' then 'cliente sem telefone'
    when v_prim.id is null then 'pacote sem sessão marcada'
  end;
  v_nome := public.variavel_limpa(split_part(btrim(coalesce(r.cliente, 'cliente')), ' ', 1));

  -- RENOVAÇÃO: seis dias antes da última, às 10h do restaurante.
  if v_comum is null then
    v_quando := ((((v_ult.inicio at time zone v_fuso)::date - 6) + time '10:00') at time zone v_fuso);
    v_quando_txt := v_dias[extract(dow from (v_ult.inicio at time zone v_fuso))::int + 1]
                    || ', ' || to_char(v_ult.inicio at time zone v_fuso, 'DD/MM "às" HH24:MI');
  end if;
  v_motivo := coalesce(v_comum, case
    when not public.notif_liga(r.salao_id, 'notifPacoteRenova', true) then 'desligado pelo restaurante'
    when exists (select 1 from public.pacote_clientes y
                  where y.cliente_id = r.cliente_id and y.pacote_id = r.pacote_id
                    and y.id <> r.id and y.cancelado_em is null and y.criado_em > r.criado_em)
      then 'pacote renovado'
    when public.pacote_sessoes_restantes(r.id) > 0 then 'ainda há sessão para marcar'
    when v_ult.status not in ('pendente', 'confirmado') then 'a última sessão já foi'
    -- Pacote curto (tudo numa semana): o aviso cairia antes de ele começar.
    when v_quando <= v_prim.inicio then 'pacote curto demais para o aviso'
  end);
  /* "Combine a renovação com o restaurante" fez a Meta aprovar o modelo como
     MARKETING (custa umas 8 vezes mais e é segurado para quem nunca falou com
     o número). Agora é só a informação — a última sessão e onde — com outro
     nome de modelo (`pedihub_pacote_ultima_sessao`, no modelo_de do 37). */
  perform public.gravar_aviso_do_pacote(r.salao_id, 'pacote_renovar', 'pacote_renovar:' || r.id,
    v_motivo, v_quando, interval '0', v_ult.inicio, v_tel, r.cliente_id, v_ult.id,
    'Olá, ' || v_nome || '. Informação sobre o seu pacote ' || r.pacote || '.'
      || E'\n\n📅 Última sessão incluída: ' || v_quando_txt
      || E'\n🏪 Local: ' || r.casa
      || E'\n\nDepois dessa sessão, o pacote se encerra. Aviso automático do sistema de agendamento.',
    jsonb_build_array(v_nome, public.variavel_limpa(r.pacote),
                      public.variavel_limpa(v_quando_txt), public.variavel_limpa(r.casa)));

  /* PAGAMENTO: não sai mais. "O pacote só é confirmado com o pagamento" —
     as sessões ficam reservadas até o restaurante tocar em "Recebi" (43), e aí a
     cliente recebe a lista de horários. Um lembrete de pagar antes disso
     sobrava. A chamada fica só para tirar da fila o que estivesse pendente;
     o painel continua mostrando "a receber" para o restaurante. */
  perform public.gravar_aviso_do_pacote(r.salao_id, 'pacote_pagamento', 'pacote_pagamento:' || r.id,
    'sem lembrete de pagamento: o pacote confirma quando o restaurante registra o pagamento',
    null, interval '1 hour', v_prim.inicio, v_tel, r.cliente_id, v_prim.id, null, null);
end $$;

/* Os pacotes de um restaurante (ou de todos) que ainda têm sessão pela frente:
   ligou ou desligou a chave, a fila de todos eles é refeita. */
create or replace function public.refazer_avisos_de_pacote(p_salao uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare x record; v_n int := 0;
begin
  for x in
    select pc.id from public.pacote_clientes pc join public.pacotes p on p.id = pc.pacote_id
     where (p_salao is null or p.salao_id = p_salao) and pc.cancelado_em is null
       and exists (select 1 from public.agendamentos a
                    where a.pacote_cliente_id = pc.id and a.inicio > now()
                      and a.status in ('pendente', 'confirmado'))
  loop
    perform public.avisos_do_pacote(x.id);
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;

/* ── A LISTA DE HORÁRIOS, NUMA MENSAGEM SÓ ─────────────────────────────
   "E a lista de todos os horários e procedimentos do pacote?" Ao montar o
   pacote com agenda fixa (43), a cliente recebe cada data, a hora e o que
   faz naquele dia: "ter 04/11 às 14:00 (Mão); ter 11/11 às 14:00 (Mão +
   Pé)". Numa linha só, porque variável de modelo não aceita quebra de
   linha. É a confirmação do pacote: sai com a chave da confirmação ligada,
   e no lugar dela. Devolve se pôs na fila. */
create or replace function public.agenda_do_pacote(p_ids uuid[], p_pacote text)
returns boolean language plpgsql security definer set search_path = public as $$
declare r record; v_tel text; v_lista text; v_nome text;
  v_dias text[] := array['dom','seg','ter','qua','qui','sex','sáb'];
begin
  if cardinality(p_ids) < 2 or not public.mensagens_do_pacote() then return false; end if;
  select a.salao_id, a.cliente_id, a.pacote_cliente_id, c.nome as cliente, c.telefone,
         sa.nome as casa, coalesce(sa.fuso, 'America/Sao_Paulo') as fuso,
         coalesce(pr.apelido, pr.nome, '—') as prof
    into r
    from public.agendamentos a
    join public.clientes c on c.id = a.cliente_id
    join public.saloes sa on sa.id = a.salao_id
    left join public.profissionais pr on pr.id = a.profissional_id
   where a.id = p_ids[1];
  if r.salao_id is null or r.pacote_cliente_id is null
     or not public.notif_liga(r.salao_id, 'notifConfirma', true) then
    return false;
  end if;
  v_tel := public.so_digitos(r.telefone);
  if coalesce(v_tel, '') = '' then return false; end if;
  v_nome := public.variavel_limpa(split_part(btrim(coalesce(r.cliente, 'cliente')), ' ', 1));
  select string_agg(v_dias[extract(dow from (a.inicio at time zone r.fuso))::int + 1] || ' '
           || to_char(a.inicio at time zone r.fuso, 'DD/MM "às" HH24:MI')
           || ' (' || coalesce((select string_agg(sv.nome, ' + ' order by asv.ordem)
                                  from public.agendamento_servicos asv
                                  join public.servicos sv on sv.id = asv.servico_id
                                 where asv.agendamento_id = a.id), 'atendimento') || ')',
           '; ' order by a.inicio)
    into v_lista
    from public.agendamentos a where a.id = any(p_ids);

  insert into public.notificacoes
    (salao_id, tipo, destino, cliente_id, agendamento_id, quando, corpo, chave, modelo, variaveis)
  values (r.salao_id, 'pacote_agenda', v_tel, r.cliente_id, p_ids[1], now(),
          /* Sem o nome da profissional: "vai que no pacote muda o
             profissional". No lugar, o restaurante (Local) — e ele sai da
             primeira linha para não aparecer duas vezes. */
          'Olá, ' || v_nome || '. Seu pacote ' || p_pacote
            || ' está com os horários marcados.'
            || E'\n\n📅 Horários: ' || v_lista
            || E'\n🏪 Local: ' || r.casa
            || E'\n\nVocê recebe um lembrete antes de cada sessão. Aviso automático do sistema de agendamento.',
          'pacote_agenda:' || r.pacote_cliente_id, public.modelo_de('pacote_agenda'),
          jsonb_build_array(v_nome, public.variavel_limpa(p_pacote),
                            public.variavel_limpa(v_lista), public.variavel_limpa(r.casa)))
  on conflict (salao_id, chave) do nothing;
  return true;
end $$;

-- ---------------------------------------------------------------------------
-- 4) QUEM CHAMA: OS GATILHOS
-- ---------------------------------------------------------------------------
/* A sessão nasceu, mudou de hora, foi cancelada, atendida, arquivada ou
   trocou de pacote. ⚠ O nome vem depois de `tg_notif_agenda_mudou` na ordem
   alfabética, e é de propósito: o Postgres roda os gatilhos do mesmo evento
   nessa ordem, e aquele cancela o que aponta para a sessão cancelada — este,
   depois, devolve a mensagem à fila apontando para a sessão que sobrou. */
create or replace function public.tg_pacote_avisos()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.pacote_cliente_id is not null then
    perform public.avisos_do_pacote(new.pacote_cliente_id);
  end if;
  if tg_op = 'UPDATE' and old.pacote_cliente_id is not null
     and old.pacote_cliente_id is distinct from new.pacote_cliente_id then
    perform public.avisos_do_pacote(old.pacote_cliente_id);
  end if;
  return new;
end $$;

drop trigger if exists tg_pacote_avisos on public.agendamentos;
create trigger tg_pacote_avisos
  after insert or update of inicio, status, arquivado_em, pacote_cliente_id on public.agendamentos
  for each row execute function public.tg_pacote_avisos();

-- Pagou, desfez o pagamento, mudou o valor, cancelou o pacote.
create or replace function public.tg_pacote_cliente_avisos()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.avisos_do_pacote(new.id);
  return new;
end $$;

drop trigger if exists tg_pacote_cliente_avisos on public.pacote_clientes;
create trigger tg_pacote_cliente_avisos
  after update of pago_em, valor, cancelado_em on public.pacote_clientes
  for each row execute function public.tg_pacote_cliente_avisos();

-- O restaurante ligou ou desligou uma das duas chaves em Notificações.
create or replace function public.tg_salao_avisos_de_pacote()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (old.cfg->'notifPacoteRenova') is distinct from (new.cfg->'notifPacoteRenova')
     or (old.cfg->'notifPacotePaga') is distinct from (new.cfg->'notifPacotePaga') then
    perform public.refazer_avisos_de_pacote(new.id);
  end if;
  return new;
end $$;

drop trigger if exists tg_salao_avisos_de_pacote on public.saloes;
create trigger tg_salao_avisos_de_pacote
  after update of cfg on public.saloes
  for each row execute function public.tg_salao_avisos_de_pacote();

-- ---------------------------------------------------------------------------
-- 5) A PLATAFORMA LIGA (DEPOIS DE VER OS MODELOS APROVADOS)
-- ---------------------------------------------------------------------------
create or replace function public.definir_mensagens_do_pacote(p_ligar boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma liga os modelos de mensagem.'
      using errcode = 'insufficient_privilege';
  end if;
  insert into public.plataforma_ajustes (chave, valor, atualizado_em)
       values ('mensagensPacote', to_jsonb(coalesce(p_ligar, false)), now())
  on conflict (chave) do update set valor = excluded.valor, atualizado_em = now();
  -- Desligou: o que estava na fila sai, de todos os restaurantes.
  if not coalesce(p_ligar, false) then
    update public.notificacoes
       set status = 'cancelado', motivo = 'mensagens do pacote desligadas'
     where tipo in ('pacote_renovar', 'pacote_pagamento', 'pacote_agenda') and status = 'pendente';
  end if;
  -- Ligou: os pacotes que já estão na agenda ganham as mensagens deles.
  v_n := public.refazer_avisos_de_pacote(null);
  return jsonb_build_object('ligado', public.mensagens_do_pacote(), 'pacotes', v_n);
end $$;

-- Um sim ou não da plataforma, como o `mensagens_com_pagamento` (21): o
-- painel lê para dizer ao dono que as duas ainda não estão saindo.
revoke all on function public.mensagens_do_pacote() from public, anon;
grant execute on function public.mensagens_do_pacote() to authenticated;
revoke all on function public.gravar_aviso_do_pacote(uuid, text, text, text, timestamptz, interval,
  timestamptz, text, uuid, uuid, text, jsonb) from public, anon, authenticated;
revoke all on function public.avisos_do_pacote(uuid) from public, anon, authenticated;
revoke all on function public.agenda_do_pacote(uuid[], text) from public, anon, authenticated;
revoke all on function public.refazer_avisos_de_pacote(uuid) from public, anon, authenticated;
revoke all on function public.tg_pacote_avisos() from public, anon, authenticated;
revoke all on function public.tg_pacote_cliente_avisos() from public, anon, authenticated;
revoke all on function public.tg_salao_avisos_de_pacote() from public, anon, authenticated;
revoke all on function public.definir_mensagens_do_pacote(boolean) from public, anon;
grant execute on function public.definir_mensagens_do_pacote(boolean) to authenticated;

-- ###########################################################################
-- ## 46_adicionais.sql
-- ###########################################################################

-- ===========================================================================
-- 46_adicionais.sql — os módulos adicionais, que se pagam à parte
--
-- O pedido: o Crediário (venda parcelada, o "fiado") é um módulo a mais —
-- "preciso amarrar para cobrar do dono do restaurante". R$ 49,90 por mês, do
-- Essencial para cima (no Básico não), liberado no teste grátis.
--
-- Até aqui cada plano liberava os seus módulos e a mensalidade era o preço do
-- plano. Agora a mensalidade é PLANO + ADICIONAIS, e a trava de módulo
-- (`recurso_bool`, `exigir_recurso`) aceita "o plano inclui" OU "contratou o
-- adicional". O mesmo desenho serve para os próximos (cartão fidelidade,
-- ficha com fotos…): é uma linha no catálogo.
--
-- ── AS REGRAS DO DONO ─────────────────────────────────────────────────────
--   · contratou com a assinatura em dia, num plano que aceita: LIBERA NA
--     HORA e entra na próxima mensalidade;
--   · inadimplente: "regularize a mensalidade primeiro";
--   · no Básico ou no teste: fica AGUARDANDO e entra junto com a mensalidade
--     de um plano que aceita ("Mudar para o Essencial + Crediário");
--   · cancelou: vale até o próximo vencimento (o mês já pago é dele); depois
--     as parcelas abertas continuam, só não se vende fiado novo — a regra de
--     quem desce de plano;
--   · recontratar depois de vencido: só libera quando a mensalidade com ele
--     for paga (sem "usa um mês de graça, cancela e repete");
--   · a plataforma dá cortesia e preço especial.
--
-- ── ⚠ O VALOR NUNCA VEM DA TELA, E O CARTÃO TEM QUE SABER ─────────────────
-- Como o plano (13): o preço é lido daqui no servidor. E quem paga no cartão
-- tem o valor guardado no Mercado Pago — mudar o adicional muda o valor LÁ,
-- pela função de borda `adicional`, ANTES de gravar aqui (efeito externo
-- primeiro, como o `cancelar-cartao`). Por isso a mudança tem duas metades:
-- `preparar_adicional` (só conta, não grava) e `aplicar_adicional` (grava, e
-- confere que a conta não mudou no meio). As duas são só da borda.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O CATÁLOGO
-- ---------------------------------------------------------------------------
create table if not exists public.adicionais (
  codigo     text primary key,
  nome       text not null,
  descricao  text not null default '',
  preco_mes  numeric(10,2) not null check (preco_mes > 0),
  -- A chave de `recursos` que ele libera (a mesma que o `exigir_recurso` pede).
  recurso    text not null,
  -- Em quais planos ele pode ser contratado.
  planos     text[] not null default '{}',
  -- O que vem junto (as 200 mensagens próprias do Crediário, por exemplo).
  recursos   jsonb not null default '{}'::jsonb,
  ativo      boolean not null default true,
  ordem      smallint not null default 0
);

-- Preço e planos são decisão comercial: colar de novo não reseta. O nome e a
-- chave voltam sempre (como os planos, no 22).
--
-- ⚠ NASCE FORA DA VENDA (`ativo = false`). A cobrança vem antes das telas do
-- Crediário: com ele à venda agora, o dono contrataria — e pagaria — um
-- módulo que ainda não tem tela. Quem põe à venda é o módulo do Crediário em
-- si, quando as telas existirem; colar este de novo não tira da venda.
insert into public.adicionais (codigo, nome, descricao, preco_mes, recurso, planos, recursos, ativo, ordem)
values ('crediario', 'Crediário',
        'Venda parcelada no fiado, com as parcelas, o "a receber" e a cobrança no WhatsApp.',
        49.90, 'crediario', array['individual', 'duo', 'time', 'equipe', 'salao'],
        '{"mensagens_crediario": 200}'::jsonb, false, 1)
on conflict (codigo) do update
  set nome = excluded.nome, descricao = excluded.descricao, recurso = excluded.recurso;

/* OS PLANOS DO CREDIÁRIO. "200 mensagens é para uma loja menor — e a loja
   maior? Precisamos de diversos planos." O mesmo módulo (a mesma chave
   `crediario`), com mais mensagens por mês: 200 por R$ 49,90, 500 por
   R$ 79,90 e 1.000 por R$ 119,90. Trocar de um para o outro é TROCA — o
   novo assume e o de antes sai da mensalidade (`conta_do_adicional`), nunca
   os dois cobrados juntos. Nascem fora da venda, como o primeiro. */
insert into public.adicionais (codigo, nome, descricao, preco_mes, recurso, planos, recursos, ativo, ordem)
values ('crediario_500', 'Crediário 500',
        'O Crediário para a loja maior: as mesmas telas, com mais mensagens para as clientes.',
        79.90, 'crediario', array['individual', 'duo', 'time', 'equipe', 'salao'],
        '{"mensagens_crediario": 500}'::jsonb, false, 2),
       ('crediario_1000', 'Crediário 1.000',
        'O Crediário para quem vende muito no fiado: as mesmas telas, com mais mensagens para as clientes.',
        119.90, 'crediario', array['individual', 'duo', 'time', 'equipe', 'salao'],
        '{"mensagens_crediario": 1000}'::jsonb, false, 3)
on conflict (codigo) do update
  set nome = excluded.nome, descricao = excluded.descricao, recurso = excluded.recurso;

-- No teste grátis, o Crediário vem liberado: é para experimentar e querer.
update public.planos set recursos = recursos || '{"crediario": true}'::jsonb
 where codigo = 'trial';

-- O catálogo: quem está logado lê (o preço aparece no painel). Quem não
-- entrou não alcança tabela nenhuma (02_rls.test) — só `planos`, por decisão.
alter table public.adicionais enable row level security;
drop policy if exists adicionais_ler on public.adicionais;
create policy adicionais_ler on public.adicionais for select to authenticated using (true);
revoke all on public.adicionais from anon, authenticated;
grant select on public.adicionais to authenticated;

-- ---------------------------------------------------------------------------
-- 2) O QUE CADA RESTAURANTE CONTRATOU
--
--   ativo       valendo (e entra na mensalidade, se não for cortesia)
--   aguardando  pedido, mas só vale quando a mensalidade com ele for paga
--   cancelado   saiu; vale até `vale_ate` (o mês que já estava pago)
-- ---------------------------------------------------------------------------
create table if not exists public.salao_adicionais (
  salao_id       uuid not null references public.saloes(id) on delete cascade,
  adicional      text not null references public.adicionais(codigo),
  status         text not null check (status in ('ativo', 'aguardando', 'cancelado')),
  desde          timestamptz not null default now(),
  ativo_desde    timestamptz,
  cancelado_em   timestamptz,
  vale_ate       date,
  -- A plataforma deu: vale sem entrar na mensalidade.
  cortesia       boolean not null default false,
  -- O preço deste restaurante (a plataforma decide). Nulo: o do catálogo.
  preco_especial numeric(10,2) check (preco_especial is null or preco_especial >= 0),
  -- Já teve e cancelou: recontratar só libera depois de pagar.
  ja_teve        boolean not null default false,
  atualizado_em  timestamptz not null default now(),
  primary key (salao_id, adicional)
);

-- Preço e estado são conta do dono: a gestão lê. Ninguém escreve pela API.
alter table public.salao_adicionais enable row level security;
drop policy if exists salao_adicionais_ler on public.salao_adicionais;
create policy salao_adicionais_ler on public.salao_adicionais
  for select to authenticated using (public.e_gestor(salao_id) or public.is_super());
revoke all on public.salao_adicionais from anon, authenticated;
grant select on public.salao_adicionais to authenticated;

-- ---------------------------------------------------------------------------
-- 3) ESTÁ VALENDO?
--
-- A assinatura precisa estar em vigor num plano que aceita o adicional
-- (`plano_efetivo`: vencida vira Grátis, e o adicional para junto). A
-- cortesia vale em qualquer plano — é decisão da plataforma.
-- ---------------------------------------------------------------------------
create or replace function public.adicional_ativo(p_salao uuid, p_adicional text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.salao_adicionais sa
      join public.adicionais ad on ad.codigo = sa.adicional
     where sa.salao_id = p_salao and sa.adicional = p_adicional
       and ((sa.cortesia and sa.status = 'ativo')
            or (public.plano_efetivo(p_salao) = any(ad.planos)
                and (sa.status = 'ativo'
                     or (sa.status = 'cancelado' and sa.vale_ate >= current_date)))))
$$;

-- A trava de módulo: o plano inclui, OU um adicional ativo libera a chave.
-- ⚠ A chave de um adicional que o plano dá (o Crediário no teste grátis) só
-- vale com o adicional À VENDA: experimentar o que ainda não se pode comprar
-- não é teste, é brinde. Com vários planos do mesmo módulo (o Crediário 200,
-- 500 e 1.000), basta um deles à venda.
create or replace function public.recurso_bool(p_salao uuid, p_chave text)
returns boolean language sql stable security definer set search_path = public as $$
  select (coalesce((select (pl.recursos ->> p_chave)::boolean
                      from public.planos pl where pl.codigo = public.plano_efetivo(p_salao)), false)
          and (not exists (select 1 from public.adicionais ad where ad.recurso = p_chave)
               or exists (select 1 from public.adicionais ad where ad.recurso = p_chave and ad.ativo)))
      or exists (select 1 from public.adicionais ad
                  where ad.recurso = p_chave and public.adicional_ativo(p_salao, ad.codigo))
$$;

/* A recusa diz onde está: módulo de plano é "a partir do Básico" (como
   antes); módulo adicional é "contrate em Meu plano", com o plano mínimo. */
create or replace function public.exigir_recurso(p_salao uuid, p_chave text, p_nome text)
returns void language plpgsql stable set search_path = public as $$
declare v_nome text; v_minimo text;
begin
  if coalesce(public.recurso_bool(p_salao, p_chave), false) then return; end if;
  -- O catálogo é de quem está logado: chamada sem login (dentro de um
  -- caminho que não é `security definer`) só perde a frase do adicional.
  begin
    select ad.nome,
           (select pl.nome from public.planos pl where pl.codigo = any(ad.planos)
             order by pl.preco_mes, pl.ordem limit 1)
      into v_nome, v_minimo
      from public.adicionais ad where ad.recurso = p_chave order by ad.ordem limit 1;
  exception when insufficient_privilege then v_nome := null;
  end;
  if v_nome is not null then
    raise exception '% faz parte do módulo adicional %, a partir do plano %. Contrate em Meu plano.',
      p_nome, v_nome, coalesce(v_minimo, 'Essencial')
      using errcode = 'check_violation';
  end if;
  raise exception '% está disponível a partir do plano Básico.', p_nome
    using errcode = 'check_violation';
end $$;

-- ---------------------------------------------------------------------------
-- 4) A MENSALIDADE: O PLANO E OS ADICIONAIS
--
-- Os itens que uma mensalidade daquele plano cobra: o plano (com o preço
-- especial do restaurante, 13) e cada adicional ativo ou aguardando que o plano
-- aceita, sem cortesia. É daqui que o Pix, o cartão e o lembrete de
-- renovação tiram o valor — e a cobrança guarda os itens, para o histórico
-- dizer o que foi pago.
-- ---------------------------------------------------------------------------
create or replace function public.itens_da_mensalidade(p_salao uuid, p_plano text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_array(jsonb_build_object('tipo', 'plano', 'codigo', p_plano,
           'nome', (select pl.nome from public.planos pl where pl.codigo = p_plano),
           'valor', public.preco_do_plano(p_salao, p_plano)))
      || coalesce((select jsonb_agg(jsonb_build_object('tipo', 'adicional', 'codigo', ad.codigo,
                     'nome', ad.nome, 'valor', coalesce(sa.preco_especial, ad.preco_mes))
                     order by ad.ordem)
                     from public.salao_adicionais sa join public.adicionais ad on ad.codigo = sa.adicional
                    where sa.salao_id = p_salao and sa.status in ('ativo', 'aguardando')
                      and not sa.cortesia and p_plano = any(ad.planos)
                      and coalesce(sa.preco_especial, ad.preco_mes) > 0), '[]'::jsonb)
$$;

create or replace function public.soma_dos_itens(p_itens jsonb)
returns numeric language sql immutable set search_path = public as $$
  select case when exists (select 1 from jsonb_array_elements(p_itens) x
                            where x->>'tipo' = 'plano' and x->'valor' = 'null'::jsonb)
              then null
              else (select coalesce(sum((x->>'valor')::numeric), 0)::numeric(10,2)
                      from jsonb_array_elements(p_itens) x) end
$$;

create or replace function public.valor_da_mensalidade(p_salao uuid, p_plano text)
returns numeric language sql stable security definer set search_path = public as $$
  select public.soma_dos_itens(public.itens_da_mensalidade(p_salao, p_plano))
$$;

/* ⚠ A COBRANÇA DO CARTÃO É LIDA COMO O MERCADO PAGO COBROU.

   O valor do cartão mora lá, e muda pela borda `adicional` no mesmo momento
   em que muda aqui — mas "no mesmo momento" são duas chamadas. Se uma falhar
   no meio (a borda tenta desfazer, e desfazer também pode falhar), o débito
   do mês chega com um valor que não é o de agora. Recusar seria o plano do
   dono vencer em silêncio, com o cartão debitado.

   Então o mês do cartão aceita três composições, nesta ordem: a mensalidade
   de agora; só o plano; o plano com todos os adicionais que o restaurante tem. A
   que bater é a que vale — e o que foi PAGO passa a valer (`adicionais_pagos`):
   pagou o Crediário, tem o Crediário. Valor que não bate com nenhuma continua
   recusado, como sempre (é a trava contra pagar R$ 57 e levar R$ 497). */
create or replace function public.itens_que_batem(p_salao uuid, p_plano text, p_valor numeric)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_agora jsonb; v_so jsonb; v_todos jsonb;
begin
  v_agora := public.itens_da_mensalidade(p_salao, p_plano);
  if public.soma_dos_itens(v_agora) = p_valor then return v_agora; end if;
  v_so := jsonb_build_array(v_agora->0);
  if public.soma_dos_itens(v_so) = p_valor then return v_so; end if;
  v_todos := v_so || coalesce((select jsonb_agg(jsonb_build_object('tipo', 'adicional',
                 'codigo', ad.codigo, 'nome', ad.nome, 'valor', coalesce(sa.preco_especial, ad.preco_mes))
                 order by ad.ordem)
                 from public.salao_adicionais sa join public.adicionais ad on ad.codigo = sa.adicional
                where sa.salao_id = p_salao and not sa.cortesia and p_plano = any(ad.planos)
                  and coalesce(sa.preco_especial, ad.preco_mes) > 0), '[]'::jsonb);
  if public.soma_dos_itens(v_todos) = p_valor then return v_todos; end if;
  return v_agora;
end $$;

/* O que um pagamento confirmado faz com os adicionais. Chamada pelo
   `registrar_pagamento` (13), depois de estender a assinatura.

     · os que vieram na mensalidade paga passam a valer (ou continuam);
     · os que o plano pago não aceita (desceu para o Básico) param — sem
       cortesia, que é da plataforma;
     · os que ficaram de fora mas o plano aceita (a cobrança era de antes de
       contratar) continuam: entram na próxima. */
create or replace function public.adicionais_pagos(p_salao uuid, p_plano text, p_itens jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.salao_adicionais sa
     set status = 'ativo', vale_ate = null, cancelado_em = null,
         ativo_desde = case when sa.status = 'ativo' then sa.ativo_desde else now() end,
         atualizado_em = now()
   where sa.salao_id = p_salao
     and sa.adicional in (select x->>'codigo' from jsonb_array_elements(coalesce(p_itens, '[]'::jsonb)) x
                           where x->>'tipo' = 'adicional');
  update public.salao_adicionais sa
     set status = 'cancelado', vale_ate = current_date, cancelado_em = now(),
         ja_teve = true, atualizado_em = now()
    from public.adicionais ad
   where ad.codigo = sa.adicional and sa.salao_id = p_salao
     and sa.status = 'ativo' and not sa.cortesia and not (p_plano = any(ad.planos));
end $$;

-- O lembrete de renovação por Pix diz o valor de verdade (plano + adicionais).
-- Refeita aqui porque é `language sql` e depende das funções acima.
create or replace function public.assinaturas_a_vencer(p_dias int default 5)
returns table (salao_id uuid, salao text, whatsapp text, plano text,
               valor numeric, vence_em date)
language sql security definer set search_path = public as $$
  select a.salao_id, s.nome, s.whatsapp, a.plano,
         public.valor_da_mensalidade(a.salao_id, a.plano), a.vence_em
    from public.assinaturas a
    join public.saloes s  on s.id = a.salao_id
    join public.planos pl on pl.codigo = a.plano
   where a.status = 'ativa'
     and a.vence_em is not null
     and a.vence_em <= current_date + p_dias
     and pl.preco_mes > 0
     and a.mp_preapproval is null
     and not exists (
       select 1 from public.cobrancas c
        where c.salao_id = a.salao_id and c.status = 'pendente'
          and c.metodo <> 'cartao'
          and c.vence_em > now())
   order by a.vence_em;
$$;

-- ---------------------------------------------------------------------------
-- 5) CONTRATAR, CANCELAR, CORTESIA, PREÇO
--
-- `conta_do_adicional` decide o que acontece e quanto a mensalidade passa a
-- ser, sem gravar nada. As ações:
--   contratar | cancelar           o dono ou o administrador do restaurante
--   cortesia | sem_cortesia | preco   a plataforma
-- `p_quem` é quem pediu, conferido aqui (a borda roda sem sessão: o mesmo
-- motivo do `abrir_cobranca`, 13).
-- ---------------------------------------------------------------------------
create or replace function public.conta_do_adicional(
  p_salao uuid, p_adicional text, p_acao text, p_quem uuid, p_preco numeric default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  ad public.adicionais%rowtype; r public.salao_adicionais%rowtype; a public.assinaturas%rowtype;
  v_super boolean; v_em_dia boolean; v_trial boolean; v_aceita boolean;
  n jsonb; v_efeito text; v_antes numeric; v_depois numeric; v_contrib_r numeric; v_contrib_n numeric;
  v_irmao record; v_contrib_i numeric := 0; v_troca text; v_troca_nome text;
begin
  if p_quem is null then
    raise exception 'Pedido sem responsável.' using errcode = 'check_violation';
  end if;
  v_super := coalesce((select pf.super_admin from public.perfis pf where pf.id = p_quem), false);
  if p_acao in ('contratar', 'cancelar') then
    if not v_super and not exists (
         select 1 from public.vinculos v
          where v.perfil_id = p_quem and v.salao_id = p_salao
            and v.status = 'ativo' and v.papel in ('dono', 'admin')) then
      raise exception 'Só o proprietário ou um administrador contrata módulos.'
        using errcode = 'insufficient_privilege';
    end if;
  elsif p_acao in ('cortesia', 'sem_cortesia', 'preco') then
    if not v_super then
      raise exception 'Só a plataforma dá cortesia ou preço especial.'
        using errcode = 'insufficient_privilege';
    end if;
  else
    raise exception 'Ação desconhecida.' using errcode = 'check_violation';
  end if;

  select * into ad from public.adicionais where codigo = p_adicional;
  if ad.codigo is null then
    raise exception 'Módulo não encontrado.' using errcode = 'check_violation';
  end if;
  select * into a from public.assinaturas where salao_id = p_salao;
  if a.salao_id is null then
    raise exception 'Este restaurante não tem assinatura.' using errcode = 'check_violation';
  end if;
  select * into r from public.salao_adicionais where salao_id = p_salao and adicional = p_adicional;

  v_em_dia := a.status = 'ativa' and (a.vence_em is null or a.vence_em >= current_date);
  v_trial  := public.plano_efetivo(p_salao) = 'trial';
  v_aceita := a.plano = any(ad.planos);

  -- O estado de agora, de onde o novo parte.
  n := jsonb_build_object('status', r.status, 'cortesia', coalesce(r.cortesia, false),
         'preco_especial', r.preco_especial, 'vale_ate', r.vale_ate, 'ja_teve', coalesce(r.ja_teve, false));

  -- O IRMÃO: outro plano do mesmo módulo (o Crediário 200 de quem pede o
  -- 500), valendo ou pedido. Contratar este é TROCAR: o novo assume no
  -- mesmo estado do de antes, e o de antes sai da mensalidade.
  if p_acao = 'contratar' then
    select sa.adicional, sa.status, sa.cortesia, sa.preco_especial, ad2.nome,
           ad2.preco_mes as preco_cat, a.plano = any(ad2.planos) as aceita
      into v_irmao
      from public.salao_adicionais sa join public.adicionais ad2 on ad2.codigo = sa.adicional
     where sa.salao_id = p_salao and ad2.recurso = ad.recurso and sa.adicional <> ad.codigo
       and sa.status in ('ativo', 'aguardando')
     order by ad2.ordem limit 1;
  end if;

  if p_acao = 'contratar' then
    if not ad.ativo then
      raise exception 'Este módulo não está à venda.' using errcode = 'check_violation';
    end if;
    if r.status in ('ativo', 'aguardando') then
      v_efeito := 'ja_contratado';
    elsif v_irmao.adicional is not null then
      if not v_em_dia and not v_trial then
        raise exception 'Regularize a mensalidade primeiro: com ela em dia, a troca é feita na hora.'
          using errcode = 'check_violation';
      end if;
      n := n || jsonb_build_object('status', v_irmao.status, 'vale_ate', null, 'cortesia', false);
      v_efeito := 'trocou';
      v_troca := v_irmao.adicional; v_troca_nome := v_irmao.nome;
      v_contrib_i := case when not coalesce(v_irmao.cortesia, false) and v_irmao.aceita
                          then greatest(coalesce(v_irmao.preco_especial, v_irmao.preco_cat), 0) else 0 end;
    elsif r.status = 'cancelado' and r.vale_ate >= current_date and v_em_dia and v_aceita then
      -- Cancelou e voltou atrás dentro do mês que já estava pago.
      n := n || jsonb_build_object('status', 'ativo', 'vale_ate', null);
      v_efeito := 'voltou';
    elsif not v_em_dia and not v_trial then
      raise exception 'Regularize a mensalidade primeiro: com ela em dia, o módulo é liberado na hora.'
        using errcode = 'check_violation';
    elsif v_em_dia and v_aceita and not coalesce(r.ja_teve, false) then
      n := n || jsonb_build_object('status', 'ativo', 'vale_ate', null);
      v_efeito := 'liberado';
    elsif v_em_dia and v_aceita then
      n := n || jsonb_build_object('status', 'aguardando', 'vale_ate', null);
      v_efeito := 'aguarda_pagamento';
    else
      -- No Básico ou no teste: entra com a mensalidade de um plano que aceita.
      n := n || jsonb_build_object('status', 'aguardando', 'vale_ate', null);
      v_efeito := 'aguarda_plano';
    end if;

  elsif p_acao = 'cancelar' then
    if r.status is null or r.status = 'cancelado' then
      v_efeito := 'ja_cancelado';
    elsif r.status = 'aguardando' then
      n := n || jsonb_build_object('status', 'cancelado', 'vale_ate', null);
      v_efeito := 'desistiu';
    else
      n := n || jsonb_build_object('status', 'cancelado', 'ja_teve', true,
             'vale_ate', greatest(coalesce(a.vence_em, current_date), current_date));
      v_efeito := 'cancelado';
    end if;

  elsif p_acao = 'cortesia' then
    n := n || jsonb_build_object('status', 'ativo', 'cortesia', true, 'vale_ate', null);
    v_efeito := 'cortesia';

  elsif p_acao = 'sem_cortesia' then
    if not coalesce(r.cortesia, false) then
      v_efeito := 'sem_mudanca';
    elsif v_em_dia and v_aceita then
      n := n || jsonb_build_object('cortesia', false);           -- passa a ser cobrado
      v_efeito := 'cobrado';
    else
      n := n || jsonb_build_object('cortesia', false, 'status', 'cancelado', 'vale_ate', current_date);
      v_efeito := 'encerrado';
    end if;

  else  -- preco
    if p_preco is not null and p_preco < 0 then
      raise exception 'Preço não pode ser negativo.' using errcode = 'check_violation';
    end if;
    n := n || jsonb_build_object('preco_especial', round(p_preco, 2),
                                 'status', coalesce(r.status, 'cancelado'));
    v_efeito := 'preco';
  end if;

  -- Quanto este adicional pesa na mensalidade, antes e depois.
  v_contrib_r := case when r.status in ('ativo', 'aguardando') and not coalesce(r.cortesia, false) and v_aceita
                      then greatest(coalesce(r.preco_especial, ad.preco_mes), 0) else 0 end;
  v_contrib_n := case when n->>'status' in ('ativo', 'aguardando') and not (n->>'cortesia')::boolean and v_aceita
                      then greatest(coalesce((n->>'preco_especial')::numeric, ad.preco_mes), 0) else 0 end;
  v_antes := coalesce(public.valor_da_mensalidade(p_salao, a.plano), 0);
  v_depois := v_antes - v_contrib_r - v_contrib_i + v_contrib_n;

  return jsonb_build_object(
    'efeito', v_efeito,
    'mudou', v_efeito not in ('ja_contratado', 'ja_cancelado', 'sem_mudanca'),
    'novo', n,
    'antes', v_antes, 'depois', v_depois,
    'proxima', a.vence_em, 'plano', a.plano,
    'preapproval', a.mp_preapproval,
    'nome', ad.nome, 'preco', coalesce(r.preco_especial, ad.preco_mes),
    'troca', v_troca, 'trocaNome', v_troca_nome);
end $$;

-- Para a borda: a conta, com o id do cartão (que nunca vai para a tela).
create or replace function public.preparar_adicional(
  p_salao uuid, p_adicional text, p_acao text, p_quem uuid, p_preco numeric default null)
returns jsonb language sql stable security definer set search_path = public as $$
  select public.conta_do_adicional(p_salao, p_adicional, p_acao, p_quem, p_preco) - 'novo'
$$;

-- Para a tela: a mesma conta, para o "sua mensalidade passa de… para…",
-- sem o id do cartão. Quem pergunta é a sessão.
create or replace function public.simular_adicional(p_salao uuid, p_adicional text, p_acao text)
returns jsonb language sql stable security definer set search_path = public as $$
  select (public.conta_do_adicional(p_salao, p_adicional, p_acao, auth.uid()) - 'novo' - 'preapproval')
         || jsonb_build_object('cartao', exists (select 1 from public.assinaturas a
                                                  where a.salao_id = p_salao and a.mp_preapproval is not null))
$$;

/* Gravar. A borda já mudou o valor no cartão para `p_esperado`; se a conta
   de agora não der o mesmo número (alguém mexeu no meio), recusa — e a
   borda desfaz lá. */
create or replace function public.aplicar_adicional(
  p_salao uuid, p_adicional text, p_acao text, p_quem uuid,
  p_preco numeric default null, p_esperado numeric default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c jsonb; n jsonb;
begin
  -- Um restaurante por vez: duas abas contratando ao mesmo tempo esperam a fila.
  perform 1 from public.assinaturas where salao_id = p_salao for update;
  c := public.conta_do_adicional(p_salao, p_adicional, p_acao, p_quem, p_preco);
  if p_esperado is not null and (c->>'depois')::numeric is distinct from p_esperado then
    raise exception 'A mensalidade mudou enquanto você confirmava. Abra Meu plano de novo.'
      using errcode = 'check_violation';
  end if;
  if not (c->>'mudou')::boolean then
    return jsonb_build_object('ok', true, 'efeito', c->>'efeito', 'mensalidade', (c->>'antes')::numeric);
  end if;
  n := c->'novo';

  insert into public.salao_adicionais as sa
    (salao_id, adicional, status, cortesia, preco_especial, vale_ate, ja_teve,
     desde, ativo_desde, cancelado_em, atualizado_em)
  values (p_salao, p_adicional, n->>'status', (n->>'cortesia')::boolean,
          (n->>'preco_especial')::numeric, (n->>'vale_ate')::date, (n->>'ja_teve')::boolean,
          now(), case when n->>'status' = 'ativo' then now() end,
          case when n->>'status' = 'cancelado' then now() end, now())
  on conflict (salao_id, adicional) do update
    set status         = excluded.status,
        cortesia       = excluded.cortesia,
        preco_especial = excluded.preco_especial,
        vale_ate       = excluded.vale_ate,
        ja_teve        = excluded.ja_teve,
        desde          = case when p_acao = 'contratar' then now() else sa.desde end,
        ativo_desde    = case when excluded.status = 'ativo' and sa.status <> 'ativo' then now()
                              when excluded.status = 'ativo' then sa.ativo_desde end,
        cancelado_em   = case when excluded.status = 'cancelado' and sa.status <> 'cancelado' then now()
                              when excluded.status = 'cancelado' then sa.cancelado_em end,
        atualizado_em  = now();

  -- Trocou de plano no mesmo módulo: o de antes sai agora (não "vale até":
  -- o novo já está valendo no lugar dele).
  if c->>'efeito' = 'trocou' and c->>'troca' is not null then
    update public.salao_adicionais
       set status = 'cancelado', vale_ate = null, cancelado_em = now(),
           ja_teve = true, atualizado_em = now()
     where salao_id = p_salao and adicional = c->>'troca';
  end if;

  /* A mensalidade mudou: o Pix que estava aberto é do valor velho. Sai do
     caminho, e o próximo nasce certo. (Pago assim mesmo, vale: o
     `registrar_pagamento` credita o plano, e o adicional entra no outro.) */
  if (c->>'antes')::numeric is distinct from (c->>'depois')::numeric then
    update public.cobrancas set status = 'cancelada'
     where salao_id = p_salao and status = 'pendente' and metodo <> 'cartao';
  end if;

  return jsonb_build_object('ok', true, 'efeito', c->>'efeito',
    'status', n->>'status', 'valeAte', n->>'vale_ate',
    'mensalidade', (c->>'depois')::numeric, 'proxima', c->>'proxima');
end $$;

-- ---------------------------------------------------------------------------
-- 6) O QUE A TELA PRECISA SABER
--
-- A equipe recebe só quais módulos estão valendo (para a tela não oferecer o
-- que o banco recusa). A gestão recebe o catálogo, os preços e a mensalidade.
-- ---------------------------------------------------------------------------
create or replace function public.meus_adicionais(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a public.assinaturas%rowtype; v_ativos jsonb; v_recursos jsonb;
begin
  if not public.e_equipe(p_salao) and not public.is_super() then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  select coalesce(jsonb_agg(ad.codigo order by ad.ordem), '[]'::jsonb)
    into v_ativos
    from public.adicionais ad where public.adicional_ativo(p_salao, ad.codigo);
  -- As chaves liberadas — pelo adicional ou pelo plano (o teste grátis).
  select coalesce(jsonb_agg(distinct ad.recurso), '[]'::jsonb)
    into v_recursos
    from public.adicionais ad where public.recurso_bool(p_salao, ad.recurso);
  if not public.e_gestor(p_salao) and not public.is_super() then
    return jsonb_build_object('ativos', v_ativos, 'recursos', v_recursos);
  end if;

  select * into a from public.assinaturas where salao_id = p_salao;
  return jsonb_build_object(
    'ativos', v_ativos, 'recursos', v_recursos,
    'plano', a.plano,
    'emDia', a.status = 'ativa' and (a.vence_em is null or a.vence_em >= current_date),
    'teste', public.plano_efetivo(p_salao) = 'trial',
    'proxima', a.vence_em,
    'cartao', a.mp_preapproval is not null,
    'mensalidade', public.valor_da_mensalidade(p_salao, a.plano),
    'itens', public.itens_da_mensalidade(p_salao, a.plano),
    'catalogo', coalesce((
      select jsonb_agg(jsonb_build_object(
               'codigo', ad.codigo, 'nome', ad.nome, 'descricao', ad.descricao,
               'recurso', ad.recurso,
               'mensagens', nullif(ad.recursos->>'mensagens_crediario', '')::int,
               'preco', coalesce(sa.preco_especial, ad.preco_mes), 'precoNormal', ad.preco_mes,
               'planos', to_jsonb(ad.planos),
               'planoMinimo', (select pl.nome from public.planos pl where pl.codigo = any(ad.planos)
                                order by pl.preco_mes, pl.ordem limit 1),
               'aceitaMeuPlano', a.plano = any(ad.planos),
               'status', sa.status, 'ativo', public.adicional_ativo(p_salao, ad.codigo),
               'valeAte', sa.vale_ate, 'cortesia', coalesce(sa.cortesia, false),
               'jaTeve', coalesce(sa.ja_teve, false))
             order by ad.ordem)
        from public.adicionais ad
        left join public.salao_adicionais sa on sa.salao_id = p_salao and sa.adicional = ad.codigo
       where ad.ativo or sa.status is not null), '[]'::jsonb));
end $$;

-- A plataforma: quem tem o quê, e quanto os adicionais rendem por mês.
create or replace function public.adicionais_da_plataforma()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê os adicionais de todos.' using errcode = 'insufficient_privilege';
  end if;
  return jsonb_build_object(
    'catalogo', coalesce((select jsonb_agg(jsonb_build_object('codigo', codigo, 'nome', nome,
                  'preco', preco_mes, 'ativo', ativo) order by ordem) from public.adicionais), '[]'::jsonb),
    'saloes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'salaoId', sa.salao_id, 'salao', s.nome, 'adicional', sa.adicional, 'nome', ad.nome,
               'status', sa.status, 'ativo', public.adicional_ativo(sa.salao_id, sa.adicional),
               'cortesia', sa.cortesia, 'preco', coalesce(sa.preco_especial, ad.preco_mes),
               'precoEspecial', sa.preco_especial, 'valeAte', sa.vale_ate, 'desde', sa.desde)
             order by s.nome)
        from public.salao_adicionais sa
        join public.saloes s on s.id = sa.salao_id
        join public.adicionais ad on ad.codigo = sa.adicional), '[]'::jsonb),
    'receitaMes', coalesce((
      select sum(coalesce(sa.preco_especial, ad.preco_mes))
        from public.salao_adicionais sa join public.adicionais ad on ad.codigo = sa.adicional
       where sa.status = 'ativo' and not sa.cortesia
         and public.adicional_ativo(sa.salao_id, sa.adicional)), 0));
end $$;

-- ---------------------------------------------------------------------------
-- 7) QUEM CHAMA
-- ---------------------------------------------------------------------------
revoke all on function public.adicional_ativo(uuid, text) from public, anon, authenticated;
revoke all on function public.itens_da_mensalidade(uuid, text) from public, anon, authenticated;
revoke all on function public.valor_da_mensalidade(uuid, text) from public, anon, authenticated;
revoke all on function public.itens_que_batem(uuid, text, numeric) from public, anon, authenticated;
revoke all on function public.adicionais_pagos(uuid, text, jsonb) from public, anon, authenticated;
revoke all on function public.conta_do_adicional(uuid, text, text, uuid, numeric) from public, anon, authenticated;
revoke all on function public.assinaturas_a_vencer(int) from public, anon, authenticated;
-- As duas metades da mudança: só a borda `adicional` (bordas.test.sql cobra).
revoke all on function public.preparar_adicional(uuid, text, text, uuid, numeric) from public, anon, authenticated;
revoke all on function public.aplicar_adicional(uuid, text, text, uuid, numeric, numeric) from public, anon, authenticated;
grant execute on function public.preparar_adicional(uuid, text, text, uuid, numeric) to service_role;
grant execute on function public.aplicar_adicional(uuid, text, text, uuid, numeric, numeric) to service_role;
-- A tela: a própria conta e a própria situação (as funções conferem a sessão).
revoke all on function public.simular_adicional(uuid, text, text) from public, anon;
revoke all on function public.meus_adicionais(uuid) from public, anon;
revoke all on function public.adicionais_da_plataforma() from public, anon;
grant execute on function public.simular_adicional(uuid, text, text) to authenticated;
grant execute on function public.meus_adicionais(uuid) to authenticated;
grant execute on function public.adicionais_da_plataforma() to authenticated;

-- ###########################################################################
-- ## 47_crediario.sql
-- ###########################################################################

-- ===========================================================================
-- 47_crediario.sql — o Crediário: vender parcelado no fiado
--
-- O pedido: "tem gente que trabalha com fiado — lingerie, e pagam parcelado
-- em 3x". A cliente leva hoje e paga todo dia 5, por três meses. É o módulo
-- adicional da 46 (R$ 49,90, do Essencial para cima).
--
-- ── COMO O DINHEIRO ANDA ──────────────────────────────────────────────────
-- A venda é uma comanda como qualquer outra: os itens, a entrada (se houver)
-- num pagamento normal, e o resto num pagamento da forma `crediario`, que
-- fecha a comanda. Então:
--
--   · VENDIDO entra no faturamento no dia da venda (a mesma regra de sempre,
--     pela comanda fechada), e o estoque sai na hora;
--   · RECEBIDO é cada parcela paga (`crediario_recebimentos`): entra no caixa
--     do dia em que entrou — o dinheiro na gaveta, o Pix com os Pix;
--   · A RECEBER e ATRASADO são as parcelas em aberto.
-- Nada é contado duas vezes: a parcela recebida não é faturamento de novo.
--
-- ── AS DECISÕES DO DONO ───────────────────────────────────────────────────
--   · nome completo, WhatsApp e CPF obrigatórios para vender no crediário
--     (e o CPF é conferido pelo dígito, aqui no banco);
--   · comissão CONFORME A CLIENTE PAGA: na venda conta só a parte paga na
--     hora; cada parcela recebida conta a parte dela, no dia em que entrou;
--   · sem juros por enquanto;
--   · pagamento parcial: o resto fica em aberto na mesma parcela;
--   · desfazer um recebimento é da gestão;
--   · módulo cancelado: as parcelas abertas continuam e o recebimento
--     continua — só não se vende fiado novo (a trava é na VENDA).
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) AS TABELAS
-- ---------------------------------------------------------------------------
create table if not exists public.crediarios (
  id             uuid primary key default gen_random_uuid(),
  salao_id       uuid not null references public.saloes(id) on delete cascade,
  cliente_id     uuid not null references public.clientes(id),
  comanda_id     uuid not null references public.comandas(id),
  pagamento_id   uuid references public.pagamentos(id) on delete set null,
  valor          numeric(10,2) not null check (valor > 0),       -- o que foi financiado
  parcelas       smallint not null check (parcelas between 1 and 12),
  criado_em      timestamptz not null default now(),
  criado_por     uuid references public.perfis(id) on delete set null,
  -- Desfeito (vendido errado, refeito na hora): sai de tudo, fica o rastro.
  desfeito_em    timestamptz,
  desfeito_por   uuid references public.perfis(id) on delete set null
);
create unique index if not exists ux_crediario_comanda
  on public.crediarios(comanda_id) where desfeito_em is null;
create index if not exists ix_crediario_cliente on public.crediarios(cliente_id);

create table if not exists public.crediario_parcelas (
  id            uuid primary key default gen_random_uuid(),
  crediario_id  uuid not null references public.crediarios(id) on delete cascade,
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  numero        smallint not null check (numero >= 1),
  valor         numeric(10,2) not null check (valor > 0),
  vence_em      date not null,
  unique (crediario_id, numero)
);
create index if not exists ix_parcela_salao_vence on public.crediario_parcelas(salao_id, vence_em);

create table if not exists public.crediario_recebimentos (
  id            uuid primary key default gen_random_uuid(),
  parcela_id    uuid not null references public.crediario_parcelas(id) on delete cascade,
  crediario_id  uuid not null references public.crediarios(id) on delete cascade,
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  valor         numeric(10,2) not null check (valor > 0),
  forma         text not null check (forma in ('pix', 'dinheiro', 'debito', 'credito', 'transferencia')),
  -- O caixa aberto na hora (como o pagamento, 17): o dinheiro vai para a gaveta.
  caixa_id      uuid references public.caixas(id) on delete set null,
  recebido_em   timestamptz not null default now(),
  recebido_por  uuid references public.perfis(id) on delete set null,
  desfeito_em   timestamptz,
  desfeito_por  uuid references public.perfis(id) on delete set null
);
create index if not exists ix_receb_parcela on public.crediario_recebimentos(parcela_id);
create index if not exists ix_receb_salao on public.crediario_recebimentos(salao_id, recebido_em);
create index if not exists ix_receb_caixa on public.crediario_recebimentos(caixa_id);

-- Dinheiro e venda: o balcão e a gestão leem (como o caixa). Ninguém escreve
-- pela API — só as funções abaixo.
alter table public.crediarios enable row level security;
alter table public.crediario_parcelas enable row level security;
alter table public.crediario_recebimentos enable row level security;
drop policy if exists crediarios_ler on public.crediarios;
create policy crediarios_ler on public.crediarios for select to authenticated
  using (public.ve_agenda_toda(salao_id));
drop policy if exists crediario_parcelas_ler on public.crediario_parcelas;
create policy crediario_parcelas_ler on public.crediario_parcelas for select to authenticated
  using (public.ve_agenda_toda(salao_id));
drop policy if exists crediario_receb_ler on public.crediario_recebimentos;
create policy crediario_receb_ler on public.crediario_recebimentos for select to authenticated
  using (public.ve_agenda_toda(salao_id));
revoke all on public.crediarios, public.crediario_parcelas, public.crediario_recebimentos
  from anon, authenticated;
grant select on public.crediarios, public.crediario_parcelas, public.crediario_recebimentos
  to authenticated;

-- ---------------------------------------------------------------------------
-- 2) O CPF, CONFERIDO PELO DÍGITO
--
-- Crediário é dinheiro emprestado: o CPF precisa ser de verdade, e não onze
-- números quaisquer. 111.111.111-11 passa no dígito e não é de ninguém.
-- ---------------------------------------------------------------------------
create or replace function public.cpf_valido(p_cpf text)
returns boolean language plpgsql immutable set search_path = public as $$
declare d text := public.so_digitos(p_cpf); s int; r int; i int;
begin
  if d is null or d !~ '^[0-9]{11}$' or d ~ '^(.)\1{10}$' then return false; end if;
  s := 0;
  for i in 1..9 loop s := s + substr(d, i, 1)::int * (11 - i); end loop;
  r := (s * 10) % 11; if r = 10 then r := 0; end if;
  if r <> substr(d, 10, 1)::int then return false; end if;
  s := 0;
  for i in 1..10 loop s := s + substr(d, i, 1)::int * (12 - i); end loop;
  r := (s * 10) % 11; if r = 10 then r := 0; end if;
  return r = substr(d, 11, 1)::int;
end $$;

-- ---------------------------------------------------------------------------
-- 3) O PAGAMENTO DA FORMA `crediario` SÓ NASCE PELA VENDA
--
-- A tela grava pagamentos direto na tabela (o caminho de sempre). Um
-- `crediario` gravado assim seria um fiado sem parcelas: a comanda fecharia
-- "paga" e ninguém saberia que alguém deve. Então ele só entra quando a
-- venda (`vender_no_crediario`) já criou o crediário daquele valor — e não
-- muda nem sai enquanto o crediário existir.
-- ---------------------------------------------------------------------------
create or replace function public.tg_pagamento_crediario()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if new.forma = 'crediario' and not exists (
         select 1 from public.crediarios cr
          where cr.comanda_id = new.comanda_id and cr.desfeito_em is null
            and cr.pagamento_id is null and cr.valor = new.valor) then
      raise exception 'Venda no crediário é pelo botão "Vender no crediário" da comanda.'
        using errcode = 'check_violation';
    end if;
    return new;
  end if;
  if tg_op = 'UPDATE' then
    if (old.forma = 'crediario' or new.forma = 'crediario')
       and (new.forma is distinct from old.forma or new.valor is distinct from old.valor
            or new.comanda_id is distinct from old.comanda_id) then
      raise exception 'O pagamento do crediário não se edita: desfaça a venda no crediário.'
        using errcode = 'check_violation';
    end if;
    return new;
  end if;
  -- DELETE
  if old.forma = 'crediario' and exists (
       select 1 from public.crediarios cr
        where cr.pagamento_id = old.id and cr.desfeito_em is null) then
    raise exception 'O pagamento do crediário não se apaga: desfaça a venda no crediário.'
      using errcode = 'check_violation';
  end if;
  return old;
end $$;

drop trigger if exists tg_pagamento_crediario on public.pagamentos;
create trigger tg_pagamento_crediario
  before insert or update or delete on public.pagamentos
  for each row execute function public.tg_pagamento_crediario();

-- Comanda vendida no crediário não reabre por baixo: as parcelas ficariam
-- penduradas numa venda que mudou.
create or replace function public.tg_comanda_crediario()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.status = 'fechada' and new.status <> 'fechada' and exists (
       select 1 from public.crediarios cr
        where cr.comanda_id = new.id and cr.desfeito_em is null) then
    raise exception 'Esta comanda foi vendida no crediário. Para corrigir, desfaça a venda no crediário (no detalhe da comanda).'
      using errcode = 'check_violation';
  end if;
  return new;
end $$;

drop trigger if exists tg_comanda_crediario on public.comandas;
create trigger tg_comanda_crediario
  before update of status on public.comandas
  for each row execute function public.tg_comanda_crediario();

-- ---------------------------------------------------------------------------
-- 4) VENDER NO CREDIÁRIO
--
-- O que falta pagar da comanda vira N parcelas, a primeira em p_primeiro e
-- as outras no mesmo dia dos meses seguintes (dia 31 vira o último dia do
-- mês curto). Os centavos que sobram da divisão vão para a primeira. E a
-- comanda fecha aqui, junto — tudo ou nada.
-- ---------------------------------------------------------------------------
create or replace function public.vender_no_crediario(
  p_comanda uuid, p_parcelas int, p_primeiro date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c public.comandas%rowtype; t record; cli record; v_cr uuid; v_base numeric; v_resto numeric;
  v_hoje date; i int; v_pg uuid; v_lista jsonb := '[]'::jsonb; v_val numeric; v_venc date;
begin
  select * into c from public.comandas where id = p_comanda for update;
  if c.id is null then
    raise exception 'Comanda não encontrada.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(c.salao_id) then
    raise exception 'Só o balcão e a gestão vendem no crediário.' using errcode = 'insufficient_privilege';
  end if;
  perform public.exigir_recurso(c.salao_id, 'crediario', 'Vender no crediário');
  if c.status <> 'aberta' then
    raise exception 'Esta comanda não está aberta.' using errcode = 'check_violation';
  end if;
  if c.cliente_id is null then
    raise exception 'Escolha a cliente da comanda: o crediário é no nome dela.' using errcode = 'check_violation';
  end if;
  select cl.nome, cl.telefone, cl.cpf into cli from public.clientes cl where cl.id = c.cliente_id;
  if coalesce(btrim(cli.nome), '') !~ '\S+\s+\S+' then
    raise exception 'Para vender no crediário, a ficha da cliente precisa do nome completo.'
      using errcode = 'check_violation';
  end if;
  if length(coalesce(public.so_digitos(cli.telefone), '')) < 10 then
    raise exception 'Para vender no crediário, a ficha da cliente precisa do WhatsApp.'
      using errcode = 'check_violation';
  end if;
  if not public.cpf_valido(cli.cpf) then
    raise exception 'Para vender no crediário, a ficha da cliente precisa de um CPF válido.'
      using errcode = 'check_violation';
  end if;
  if p_parcelas is null or p_parcelas < 1 or p_parcelas > 12 then
    raise exception 'Escolha de 1 a 12 parcelas.' using errcode = 'check_violation';
  end if;
  v_hoje := public.hoje_no_salao(c.salao_id);
  if p_primeiro is null or p_primeiro < v_hoje or p_primeiro > v_hoje + 120 then
    raise exception 'O primeiro vencimento vai de hoje até daqui a 4 meses.' using errcode = 'check_violation';
  end if;

  select * into t from public.comandas_totais where id = p_comanda;
  if coalesce(t.subtotal, 0) <= 0 then
    raise exception 'Comanda sem itens não pode ser vendida.' using errcode = 'check_violation';
  end if;
  if coalesce(t.falta, 0) <= 0 then
    raise exception 'Esta comanda já está paga.' using errcode = 'check_violation';
  end if;

  insert into public.crediarios (salao_id, cliente_id, comanda_id, valor, parcelas, criado_por)
       values (c.salao_id, c.cliente_id, c.id, round(t.falta, 2), p_parcelas, auth.uid())
    returning id into v_cr;

  v_base := trunc(round(t.falta, 2) / p_parcelas, 2);
  v_resto := round(t.falta, 2) - v_base * p_parcelas;
  for i in 1 .. p_parcelas loop
    v_val := v_base + case when i = 1 then v_resto else 0 end;
    v_venc := (p_primeiro + make_interval(months => i - 1))::date;
    insert into public.crediario_parcelas (crediario_id, salao_id, numero, valor, vence_em)
         values (v_cr, c.salao_id, i, v_val, v_venc);
    v_lista := v_lista || jsonb_build_object('numero', i, 'valor', v_val, 'venceEm', v_venc);
  end loop;

  insert into public.pagamentos (comanda_id, forma, valor)
       values (c.id, 'crediario', round(t.falta, 2))
    returning id into v_pg;
  update public.crediarios set pagamento_id = v_pg where id = v_cr;
  update public.comandas set status = 'fechada', fechada_em = now() where id = c.id;

  return jsonb_build_object('ok', true, 'crediario', v_cr, 'valor', round(t.falta, 2),
                            'parcelas', v_lista);
end $$;

/* ── A VENDA DIRETO NA TELA DO CREDIÁRIO ────────────────────────────────
   A comanda está desligada na plataforma (o dono trabalha só com a agenda),
   e a venda a prazo não pode depender dela. Aqui a recepção escolhe a
   cliente, os itens e a entrada, e o banco monta a comanda por baixo — é ela
   que leva a venda ao faturamento, ao estoque e à comissão, como qualquer
   venda. O PREÇO É O DO CADASTRO, lido aqui (o desconto, se houver, é à
   parte e conferido pela trava da comanda). */
create or replace function public.nova_venda_no_crediario(
  p_salao uuid, p_cliente uuid, p_itens jsonb, p_profissional uuid,
  p_desconto numeric, p_entrada numeric, p_forma_entrada text,
  p_parcelas int, p_primeiro date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_com uuid; x jsonb; v_qtd numeric; v_preco numeric; v_desc text; v_falta numeric;
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão vendem no crediário.' using errcode = 'insufficient_privilege';
  end if;
  perform public.exigir_recurso(p_salao, 'crediario', 'Vender no crediário');
  if not exists (select 1 from public.clientes c where c.id = p_cliente and c.salao_id = p_salao) then
    raise exception 'Escolha a cliente.' using errcode = 'check_violation';
  end if;
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Some pelo menos um item à venda.' using errcode = 'check_violation';
  end if;
  if p_profissional is not null and not exists (
       select 1 from public.profissionais pr where pr.id = p_profissional and pr.salao_id = p_salao) then
    raise exception 'Quem vendeu não é deste restaurante.' using errcode = 'check_violation';
  end if;

  insert into public.comandas (salao_id, cliente_id, status) values (p_salao, p_cliente, 'aberta')
    returning id into v_com;
  for x in select * from jsonb_array_elements(p_itens) loop
    v_qtd := coalesce(nullif(x->>'qtd', '')::numeric, 1);
    if v_qtd <= 0 or v_qtd > 999 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    v_desc := null;
    if x->>'tipo' = 'produto' then
      select pr.nome, pr.preco into v_desc, v_preco from public.produtos pr
       where pr.id = (x->>'id')::uuid and pr.salao_id = p_salao;
      if v_desc is null then
        raise exception 'Um dos produtos não é deste restaurante.' using errcode = 'check_violation';
      end if;
      insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit, profissional_id)
           values (v_com, 'produto', (x->>'id')::uuid, v_desc, v_qtd, v_preco, p_profissional);
    elsif x->>'tipo' = 'servico' then
      select sv.nome, sv.preco into v_desc, v_preco from public.servicos sv
       where sv.id = (x->>'id')::uuid and sv.salao_id = p_salao;
      if v_desc is null then
        raise exception 'Um dos serviços não é deste restaurante.' using errcode = 'check_violation';
      end if;
      insert into public.comanda_itens (comanda_id, tipo, servico_id, descricao, qtd, preco_unit, profissional_id)
           values (v_com, 'servico', (x->>'id')::uuid, v_desc, v_qtd, v_preco, p_profissional);
    else
      raise exception 'Item de tipo desconhecido.' using errcode = 'check_violation';
    end if;
  end loop;
  if coalesce(p_desconto, 0) < 0 then
    raise exception 'O desconto não pode ser negativo.' using errcode = 'check_violation';
  end if;
  if coalesce(p_desconto, 0) > 0 then
    update public.comandas set desconto = round(p_desconto, 2) where id = v_com;
  end if;
  if coalesce(p_entrada, 0) > 0 then
    if coalesce(p_forma_entrada, '') not in ('pix', 'dinheiro', 'debito', 'credito', 'transferencia') then
      raise exception 'Escolha como ela pagou a entrada.' using errcode = 'check_violation';
    end if;
    select t.total - round(p_entrada, 2) into v_falta from public.comandas_totais t where t.id = v_com;
    if v_falta <= 0 then
      raise exception 'A entrada cobre a venda inteira: não sobra nada para o crediário.'
        using errcode = 'check_violation';
    end if;
    insert into public.pagamentos (comanda_id, forma, valor) values (v_com, p_forma_entrada, round(p_entrada, 2));
  end if;
  return public.vender_no_crediario(v_com, p_parcelas, p_primeiro) || jsonb_build_object('comanda', v_com);
end $$;

-- ---------------------------------------------------------------------------
-- 5) RECEBER UMA PARCELA (OU PARTE DELA)
--
-- Sem trava de módulo de propósito: módulo cancelado não impede receber o
-- que a cliente já deve.
-- ---------------------------------------------------------------------------
create or replace function public.saldo_da_parcela(p_parcela uuid)
returns numeric language sql stable security definer set search_path = public as $$
  select p.valor - coalesce((select sum(r.valor) from public.crediario_recebimentos r
                              where r.parcela_id = p.id and r.desfeito_em is null), 0)
    from public.crediario_parcelas p where p.id = p_parcela
$$;

create or replace function public.receber_parcela(p_parcela uuid, p_valor numeric, p_forma text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p record; v_saldo numeric; v_caixa uuid; v_id uuid;
begin
  select pa.*, cr.desfeito_em as cr_desfeito into p
    from public.crediario_parcelas pa join public.crediarios cr on cr.id = pa.crediario_id
   where pa.id = p_parcela for update of pa;
  if p.id is null or p.cr_desfeito is not null then
    raise exception 'Parcela não encontrada.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(p.salao_id) then
    raise exception 'Só o balcão e a gestão registram recebimento.' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(p_forma, '') not in ('pix', 'dinheiro', 'debito', 'credito', 'transferencia') then
    raise exception 'Escolha como ela pagou: Pix, dinheiro, cartão ou transferência.'
      using errcode = 'check_violation';
  end if;
  v_saldo := public.saldo_da_parcela(p.id);
  if v_saldo <= 0 then
    raise exception 'Esta parcela já está paga.' using errcode = 'check_violation';
  end if;
  if p_valor is null or round(p_valor, 2) <= 0 then
    raise exception 'Diga quanto ela pagou.' using errcode = 'check_violation';
  end if;
  if round(p_valor, 2) > v_saldo then
    raise exception 'Esta parcela tem % em aberto.', public.reais(v_saldo) using errcode = 'check_violation';
  end if;
  select k.id into v_caixa from public.caixas k
   where k.salao_id = p.salao_id and k.fechado_em is null limit 1;
  insert into public.crediario_recebimentos
    (parcela_id, crediario_id, salao_id, valor, forma, caixa_id, recebido_por)
  values (p.id, p.crediario_id, p.salao_id, round(p_valor, 2), p_forma, v_caixa, auth.uid())
  returning id into v_id;
  return jsonb_build_object('ok', true, 'recebimento', v_id, 'saldo', v_saldo - round(p_valor, 2));
end $$;

-- Lançou por engano: sai da conta (e da gaveta), e fica o rastro. É da gestão.
create or replace function public.desfazer_recebimento_crediario(p_recebimento uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r record;
begin
  select * into r from public.crediario_recebimentos where id = p_recebimento for update;
  if r.id is null or r.desfeito_em is not null then
    raise exception 'Recebimento não encontrado.' using errcode = 'check_violation';
  end if;
  if not public.e_gestor(r.salao_id) then
    raise exception 'Só o proprietário ou um administrador desfaz um recebimento.'
      using errcode = 'insufficient_privilege';
  end if;
  update public.crediario_recebimentos set desfeito_em = now(), desfeito_por = auth.uid()
   where id = r.id;
  return jsonb_build_object('ok', true);
end $$;

/* Vendeu errado (3x em vez de 4x, a cliente errada): desfaz a venda no
   crediário — enquanto nada foi recebido. A comanda volta a ficar aberta,
   com o que faltava a pagar, para a recepção refazer. Mesma regra do
   "reabrir" da tela: de outro dia, só a gestão. */
create or replace function public.desfazer_crediario(p_crediario uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare cr record; v_fuso text;
begin
  select x.*, c.fechada_em into cr from public.crediarios x
    join public.comandas c on c.id = x.comanda_id
   where x.id = p_crediario for update of x;
  if cr.id is null or cr.desfeito_em is not null then
    raise exception 'Crediário não encontrado.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(cr.salao_id) then
    raise exception 'Só o balcão e a gestão desfazem a venda.' using errcode = 'insufficient_privilege';
  end if;
  select coalesce(fuso, 'America/Sao_Paulo') into v_fuso from public.saloes where id = cr.salao_id;
  if (cr.fechada_em at time zone v_fuso)::date <> public.hoje_no_salao(cr.salao_id)
     and not public.e_gestor(cr.salao_id) then
    raise exception 'Esta venda é de outro dia: só o proprietário ou um administrador desfaz.'
      using errcode = 'insufficient_privilege';
  end if;
  if exists (select 1 from public.crediario_recebimentos r
              where r.crediario_id = cr.id and r.desfeito_em is null) then
    raise exception 'Já há parcela recebida: desfaça os recebimentos antes.'
      using errcode = 'check_violation';
  end if;
  update public.crediarios set desfeito_em = now(), desfeito_por = auth.uid() where id = cr.id;
  update public.comandas set status = 'aberta', fechada_em = null where id = cr.comanda_id;
  delete from public.pagamentos where id = cr.pagamento_id;
  return jsonb_build_object('ok', true, 'comanda', cr.comanda_id);
end $$;

-- ---------------------------------------------------------------------------
-- 6) A COMISSÃO, CONFORME A CLIENTE PAGA
--
-- Na venda, a comissão da comanda conta só a parte paga na hora
-- (`fator_a_vista`: 1 nas comandas sem crediário, então nada muda nelas).
-- Cada parcela recebida conta a parte dela, por profissional, no dia em que
-- entrou (`crediario_comissoes`). A comanda de R$ 300 com R$ 100 de entrada
-- e 2x de R$ 100: um terço da comissão na venda, um terço em cada parcela.
-- ---------------------------------------------------------------------------
create or replace function public.fator_a_vista(p_comanda uuid)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(1 - (select cr.valor from public.crediarios cr
                        where cr.comanda_id = p_comanda and cr.desfeito_em is null)
                      / nullif((select t.total from public.comandas_totais t where t.id = p_comanda), 0), 1)
$$;

/* ⚠ FUNÇÃO, E NÃO VISTA. Uma vista em cima de `comandas_totais` e de
   `comanda_itens_calculados` trava o `drop view` que o 15, o 16 e o 17 fazem
   a cada colagem do 00_tudo: a SEGUNDA colagem morria com "cannot drop view
   comandas_totais because other objects depend on it". Função não prende. */
drop view if exists public.crediario_comissoes;
create or replace function public.crediario_comissoes(p_salao uuid, p_ini timestamptz, p_fim timestamptz)
returns table (profissional_id uuid, comissao numeric)
language sql stable security definer set search_path = public as $$
  select i.profissional_id,
         round(sum(i.comissao_valor) * r.valor / nullif(t.total, 0), 2)
    from public.crediario_recebimentos r
    join public.crediarios cr on cr.id = r.crediario_id
    join public.comandas_totais t on t.id = cr.comanda_id
    join public.comanda_itens_calculados i on i.comanda_id = cr.comanda_id
   where r.salao_id = p_salao and r.recebido_em >= p_ini and r.recebido_em < p_fim
     and r.desfeito_em is null and cr.desfeito_em is null
   group by r.id, i.profissional_id, r.valor, t.total
$$;

-- ---------------------------------------------------------------------------
-- 7) O RESUMO DO PERÍODO (o relatório, 12) E A TELA DO CREDIÁRIO
-- ---------------------------------------------------------------------------
create or replace function public.crediario_no_periodo(p_salao uuid, p_ini timestamptz, p_fim timestamptz)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'vendido', coalesce((select round(sum(cr.valor), 2) from public.crediarios cr
                           join public.comandas c on c.id = cr.comanda_id
                          where cr.salao_id = p_salao and cr.desfeito_em is null
                            and c.fechada_em >= p_ini and c.fechada_em < p_fim), 0),
    'recebido', coalesce((select round(sum(r.valor), 2) from public.crediario_recebimentos r
                           join public.crediarios cr on cr.id = r.crediario_id
                          where r.salao_id = p_salao and r.desfeito_em is null and cr.desfeito_em is null
                            and r.recebido_em >= p_ini and r.recebido_em < p_fim), 0),
    'aReceber', coalesce((select round(sum(greatest(public.saldo_da_parcela(pa.id), 0)), 2)
                            from public.crediario_parcelas pa
                            join public.crediarios cr on cr.id = pa.crediario_id
                           where pa.salao_id = p_salao and cr.desfeito_em is null), 0),
    'atrasado', coalesce((select round(sum(greatest(public.saldo_da_parcela(pa.id), 0)), 2)
                            from public.crediario_parcelas pa
                            join public.crediarios cr on cr.id = pa.crediario_id
                           where pa.salao_id = p_salao and cr.desfeito_em is null
                             and pa.vence_em < public.hoje_no_salao(p_salao)), 0))
$$;

/* A tela do Crediário: o resumo e as vendas com as parcelas e os
   recebimentos. As quitadas há mais de 60 dias ficam de fora (o histórico
   continua no banco). */
create or replace function public.crediario_painel(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_hoje date; v_fuso text; v_ini timestamptz;
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão veem o crediário.' using errcode = 'insufficient_privilege';
  end if;
  v_hoje := public.hoje_no_salao(p_salao);
  select coalesce(fuso, 'America/Sao_Paulo') into v_fuso from public.saloes where id = p_salao;
  v_ini := (date_trunc('month', v_hoje)::timestamp) at time zone v_fuso;
  return jsonb_build_object(
    'hoje', v_hoje,
    'resumo', public.crediario_no_periodo(p_salao, v_ini, now() + interval '1 day')
              || jsonb_build_object('venceHoje', coalesce((
                   select round(sum(greatest(public.saldo_da_parcela(pa.id), 0)), 2)
                     from public.crediario_parcelas pa join public.crediarios cr on cr.id = pa.crediario_id
                    where pa.salao_id = p_salao and cr.desfeito_em is null and pa.vence_em = v_hoje), 0)),
    'vendas', coalesce((
      select jsonb_agg(v order by v->>'proximo' nulls last, v->>'criadoEm' desc)
        from (select jsonb_build_object(
                'id', cr.id, 'comandaId', cr.comanda_id, 'numero', c.numero,
                'clienteId', cr.cliente_id, 'cliente', cl.nome, 'telefone', cl.telefone,
                'valor', cr.valor, 'criadoEm', cr.criado_em,
                'proximo', (select min(pa.vence_em) from public.crediario_parcelas pa
                             where pa.crediario_id = cr.id and public.saldo_da_parcela(pa.id) > 0),
                'parcelas', (select jsonb_agg(jsonb_build_object(
                               'id', pa.id, 'numero', pa.numero, 'valor', pa.valor, 'venceEm', pa.vence_em,
                               'saldo', public.saldo_da_parcela(pa.id),
                               'recebimentos', coalesce((select jsonb_agg(jsonb_build_object(
                                   'id', r.id, 'valor', r.valor, 'forma', r.forma, 'em', r.recebido_em)
                                   order by r.recebido_em)
                                  from public.crediario_recebimentos r
                                 where r.parcela_id = pa.id and r.desfeito_em is null), '[]'::jsonb))
                               order by pa.numero)
                               from public.crediario_parcelas pa where pa.crediario_id = cr.id)) as v
                from public.crediarios cr
                join public.comandas c on c.id = cr.comanda_id
                join public.clientes cl on cl.id = cr.cliente_id
               where cr.salao_id = p_salao and cr.desfeito_em is null
                 and (exists (select 1 from public.crediario_parcelas pa
                               where pa.crediario_id = cr.id and public.saldo_da_parcela(pa.id) > 0)
                      or exists (select 1 from public.crediario_recebimentos r
                                  where r.crediario_id = cr.id and r.desfeito_em is null
                                    and r.recebido_em > now() - interval '60 days'))) x), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------------
-- 8) QUEM CHAMA
-- ---------------------------------------------------------------------------
revoke all on function public.cpf_valido(text) from public, anon;
grant execute on function public.cpf_valido(text) to authenticated;
revoke all on function public.tg_pagamento_crediario() from public, anon, authenticated;
revoke all on function public.tg_comanda_crediario() from public, anon, authenticated;
revoke all on function public.saldo_da_parcela(uuid) from public, anon, authenticated;
revoke all on function public.fator_a_vista(uuid) from public, anon, authenticated;
revoke all on function public.crediario_comissoes(uuid, timestamptz, timestamptz) from public, anon, authenticated;
revoke all on function public.crediario_no_periodo(uuid, timestamptz, timestamptz) from public, anon, authenticated;
revoke all on function public.vender_no_crediario(uuid, int, date) from public, anon;
revoke all on function public.receber_parcela(uuid, numeric, text) from public, anon;
revoke all on function public.desfazer_recebimento_crediario(uuid) from public, anon;
revoke all on function public.desfazer_crediario(uuid) from public, anon;
revoke all on function public.crediario_painel(uuid) from public, anon;
grant execute on function public.vender_no_crediario(uuid, int, date) to authenticated;
revoke all on function public.nova_venda_no_crediario(uuid, uuid, jsonb, uuid, numeric, numeric, text, int, date) from public, anon;
grant execute on function public.nova_venda_no_crediario(uuid, uuid, jsonb, uuid, numeric, numeric, text, int, date) to authenticated;
grant execute on function public.receber_parcela(uuid, numeric, text) to authenticated;
grant execute on function public.desfazer_recebimento_crediario(uuid) to authenticated;
grant execute on function public.desfazer_crediario(uuid) to authenticated;
grant execute on function public.crediario_painel(uuid) to authenticated;

-- ###########################################################################
-- ## 48_cadastro_link.sql
-- ###########################################################################

-- ===========================================================================
-- 48_cadastro_link.sql — a cliente se cadastra pelo link, sem agendar
--
-- O pedido: "no link tem como a cliente fazer o cadastro sem agendar? Aí ela
-- se cadastra e depois eu coloco ela no pacote." Até aqui, criar a conta no
-- link só LIGAVA a conta a uma ficha que o restaurante já tivesse com o mesmo
-- WhatsApp (`ligar_minha_ficha`, 09); sem ficha, ela só nascia no primeiro
-- horário marcado. A cliente que se cadastrava para entrar num pacote não
-- aparecia em Clientes.
--
-- Agora, quem cria a conta pelo link do restaurante (ou abre o link de cadastro,
-- `?cadastro=1`) ganha a ficha naquele restaurante: nome, WhatsApp e e-mail, com a
-- marca `pelo_link` para o dono saber de onde veio.
--
-- ── SEM DUPLICAR ──────────────────────────────────────────────────────────
-- A mesma regra da ligação: ficha com o mesmo WhatsApp e o mesmo primeiro
-- nome é DELA, e só é ligada. Mesmo WhatsApp com outro nome (mãe e filha no
-- mesmo número, ou um engano) não ganha ficha nova: o telefone já é de outra
-- ficha, e o restaurante resolve no balcão.
--
-- ── O TETO DO PLANO ───────────────────────────────────────────────────────
-- Conta como qualquer cliente (o gatilho do 22 continua valendo). Passou do
-- teto, a conta dela continua criada — só a ficha não nasce, e a função diz
-- por quê, sem derrubar a tela da cliente.
-- ===========================================================================

alter table public.clientes add column if not exists pelo_link boolean not null default false;

create or replace function public.cadastrar_minha_ficha(p_salao uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_perfil uuid := auth.uid(); v_nome text; v_tel text; v_email text; v_nasc date;
  v_ficha jsonb; v_cliente uuid; v_nacional text;
begin
  if v_perfil is null or p_salao is null then return null; end if;
  if not exists (select 1 from public.saloes s where s.id = p_salao and s.status = 'ativo') then
    return null;
  end if;
  -- Primeiro, o caminho de sempre: a ficha que já é dela, ou a que bate.
  v_ficha := public.ligar_minha_ficha(p_salao);
  if v_ficha->>'ficha' is not null then
    /* A ficha do balcão ganha o que a conta tem e ela não: o aniversário (é
       dele que sai Aniversariantes) e o e-mail. Só o VAZIO — a mesma regra
       do `agendar()` (09): quem manda na ficha é o restaurante. */
    update public.clientes c
       set nascimento = coalesce(c.nascimento, nullif(v_ficha->>'nascimento', '')::date),
           email      = coalesce(c.email, nullif(btrim(coalesce(v_ficha->>'email', '')), ''))
     where c.id = (v_ficha->>'ficha')::uuid and (c.nascimento is null or c.email is null);
    return v_ficha || jsonb_build_object('criada', false);
  end if;

  select p.nome, p.telefone, p.email, p.nascimento into v_nome, v_tel, v_email, v_nasc
    from public.perfis p where p.id = v_perfil;
  v_nacional := public.telefone_nacional(v_tel);
  if coalesce(v_nacional, '') = '' or length(v_nacional) < 10 or coalesce(btrim(v_nome), '') = '' then
    return v_ficha || jsonb_build_object('criada', false, 'motivo', 'sem_telefone');
  end if;
  -- O WhatsApp já é de outra ficha deste restaurante (com outro nome): não duplica.
  if exists (select 1 from public.clientes c
              where c.salao_id = p_salao
                and public.telefone_nacional(c.telefone) = v_nacional) then
    return v_ficha || jsonb_build_object('criada', false, 'motivo', 'telefone_de_outra_ficha');
  end if;

  begin
    insert into public.clientes (salao_id, perfil_id, nome, telefone, email, nascimento, pelo_link)
         values (p_salao, v_perfil, btrim(v_nome), v_nacional, v_email, v_nasc, true)
      returning id into v_cliente;
  exception when check_violation or unique_violation then
    -- O teto do plano (22) ou uma corrida com outra ficha: a conta fica.
    return v_ficha || jsonb_build_object('criada', false, 'motivo', 'nao_coube');
  end;
  return v_ficha || jsonb_build_object('ficha', v_cliente, 'criada', true);
end $$;

revoke all on function public.cadastrar_minha_ficha(uuid) from public, anon;
grant execute on function public.cadastrar_minha_ficha(uuid) to authenticated;

-- ###########################################################################
-- ## 49_remarcar.sql
-- ###########################################################################

-- ===========================================================================
-- 49_remarcar.sql — o restaurante remarca um horário
--
-- O pedido: "na onde entro para remarcar caso precise?" — e não havia onde.
-- A janela do atendimento só mudava a situação e a forma de pagamento. O
-- caminho que sobrava era cancelar e marcar outro no "+ Novo", e para sessão
-- de pacote isso estraga: o horário novo nasce como atendimento comum,
-- cobrando o serviço, solto do pacote.
--
-- Remarcar MOVE o próprio horário: o mesmo agendamento, com o mesmo pacote,
-- os mesmos serviços, o mesmo valor e a mesma duração, em outro dia, outra
-- hora ou com outra profissional. O lembrete da cliente e o da equipe vão
-- junto (os gatilhos do 21 reescrevem quando a hora ou a pessoa mudam).
--
-- ── O QUE O BANCO CONFERE ─────────────────────────────────────────────────
--   · quem: o balcão e a gestão remarcam qualquer horário; quem atende,
--     só o próprio, e para si mesma;
--   · o quê: só horário pendente ou confirmado, e para um instante que ainda
--     vem;
--   · onde: a mesma pergunta da agenda (`porque_nao_cabe`, 14), ignorando o
--     próprio horário. Fora da jornada dá para encaixar, com a confirmação de
--     quem remarca (e o encaixe fica com o nome dela); choque e bloqueio, não;
--   · o pacote: dentro da validade e nos dias da semana em que ele vale — as
--     mesmas regras de quando ele foi montado (43).
-- ===========================================================================

create or replace function public.remarcar_pelo_salao(
  p_agendamento uuid, p_inicio timestamptz,
  p_profissional uuid default null, p_encaixe boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  a public.agendamentos%rowtype;
  v_prof uuid; v_fim timestamptz; v_fuso text; v_dia date;
  v_motivo text; v_encaixavel boolean := false; v_encaixe boolean := false;
  v_vence date; v_dias smallint[];
begin
  if auth.uid() is null then
    raise exception 'Entre de novo para remarcar.' using errcode = 'insufficient_privilege';
  end if;
  select * into a from public.agendamentos where id = p_agendamento for update;
  if a.id is null then
    raise exception 'Não achei este horário.' using errcode = 'check_violation';
  end if;
  v_prof := coalesce(p_profissional, a.profissional_id);
  if not public.ve_agenda_toda(a.salao_id) then
    if a.profissional_id is distinct from public.meu_profissional_id(a.salao_id)
       or v_prof is distinct from a.profissional_id then
      raise exception 'Só o balcão e a gestão remarcam o horário de outra pessoa.'
        using errcode = 'insufficient_privilege';
    end if;
  end if;
  if a.arquivado_em is not null or a.status not in ('pendente', 'confirmado') then
    raise exception 'Só dá para remarcar um horário pendente ou confirmado.'
      using errcode = 'check_violation';
  end if;
  if p_inicio is null or p_inicio <= now() then
    raise exception 'Escolha um horário que ainda vai acontecer.' using errcode = 'check_violation';
  end if;
  if not exists (select 1 from public.profissionais pr
                  where pr.id = v_prof and pr.salao_id = a.salao_id and pr.ativo) then
    raise exception 'Escolha quem vai atender.' using errcode = 'check_violation';
  end if;

  v_fim := p_inicio + (a.fim - a.inicio);
  select coalesce(s.fuso, 'America/Sao_Paulo') into v_fuso from public.saloes s where s.id = a.salao_id;
  v_dia := (p_inicio at time zone v_fuso)::date;

  -- Sessão de pacote: a validade e os dias dele.
  if a.pacote_cliente_id is not null then
    select pc.vence_em, p.dias into v_vence, v_dias
      from public.pacote_clientes pc join public.pacotes p on p.id = pc.pacote_id
     where pc.id = a.pacote_cliente_id;
    if v_vence is not null and v_dia > v_vence then
      return jsonb_build_object('ok', false, 'encaixavel', false,
        'motivo', 'Passa da validade do pacote (vence em ' || to_char(v_vence, 'DD/MM') || ').');
    end if;
    if coalesce(cardinality(v_dias), 0) > 0
       and not (extract(dow from v_dia)::smallint = any(v_dias)) then
      return jsonb_build_object('ok', false, 'encaixavel', false,
        'motivo', 'O pacote vale só ' || public.dias_por_extenso(v_dias) || '.');
    end if;
  end if;

  v_motivo := public.porque_nao_cabe(v_prof, p_inicio, v_fim, a.id);
  if v_motivo is not null then
    -- Só a jornada o encaixe afrouxa (a mesma régua do "+ Novo").
    v_encaixavel := v_motivo like 'Fora da jornada%'
      and public.ha_choque(v_prof, p_inicio, v_fim, a.id) is null
      and public.ha_bloqueio(v_prof, p_inicio, v_fim) is null;
    if not (v_encaixavel and coalesce(p_encaixe, false)) then
      return jsonb_build_object('ok', false, 'motivo', v_motivo, 'encaixavel', v_encaixavel);
    end if;
    v_encaixe := true;
  end if;

  begin
    update public.agendamentos
       set inicio = p_inicio, fim = v_fim, profissional_id = v_prof,
           encaixe = v_encaixe,
           encaixe_por = case when v_encaixe then auth.uid() end
     where id = a.id;
  exception when exclusion_violation then
    return jsonb_build_object('ok', false, 'encaixavel', false,
      'motivo', 'Alguém acabou de marcar nesse horário. Escolha outro.');
  end;

  -- Outra profissional: a comissão passa a ser a dela (a do serviço, se
  -- houver; senão a da ficha dela) — a mesma conta de quando se marca.
  if v_prof is distinct from a.profissional_id then
    update public.agendamento_servicos asv
       set comissao_pct = coalesce(sv.comissao_pct, pr.comissao_pct, 0)
      from public.servicos sv, public.profissionais pr
     where asv.agendamento_id = a.id and sv.id = asv.servico_id and pr.id = v_prof;
  end if;

  -- O lembrete que tinha sido cancelado (remarcado em cima da hora, por
  -- exemplo) volta, para a hora nova. O que já saiu não se repete.
  perform public.refazer_lembrete_cliente(a.id);

  -- E a cliente fica sabendo: o horário de antes e o novo (52, depois que
  -- a plataforma liga o modelo e se o restaurante não desligou a chave). A guarda
  -- é para o banco que ainda não tem o 52.
  if to_regprocedure('public.avisar_remarcado(uuid,timestamptz,uuid)') is not null then
    perform public.avisar_remarcado(a.id, a.inicio, a.profissional_id);
  end if;

  return jsonb_build_object('ok', true, 'encaixe', v_encaixe,
    'data', to_char(p_inicio at time zone v_fuso, 'DD/MM/YYYY'),
    'hora', to_char(p_inicio at time zone v_fuso, 'HH24:MI'));
end $$;

revoke all on function public.remarcar_pelo_salao(uuid, timestamptz, uuid, boolean) from public, anon;
grant execute on function public.remarcar_pelo_salao(uuid, timestamptz, uuid, boolean) to authenticated;

/* ── QUEM ATENDEU ──────────────────────────────────────────────────────────
   "Como administrar para saber quem atendeu?" A comissão vai para a
   profissional do horário quando ele é concluído (16, 44). O Remarcar troca
   quem vai atender, mas só antes da hora — e a troca de última hora (a Ju
   faltou, a Bia atendeu às 14h) ficava com a Ju.

   Aqui o balcão diz quem atendeu, também depois da hora, enquanto o horário
   não foi concluído (concluído, a comissão já está contada). Horário de
   outro dia ainda por vir é com o Remarcar, que confere a agenda dela.

   A agenda ainda vale: se a Bia tinha outra cliente nesse mesmo horário, ela
   não atendeu esta — recusa. Fora da jornada dela (ou num bloqueio), ela
   atendeu assim mesmo: fica como ENCAIXE, o jeito que a agenda já tem de
   dizer isso. E a cliente não recebe mensagem: o horário dela não mudou. */
create or replace function public.trocar_quem_atende(p_agendamento uuid, p_profissional uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.agendamentos%rowtype; v_fuso text; v_nome text; v_encaixe boolean;
begin
  if auth.uid() is null then
    raise exception 'Entre de novo para trocar quem atendeu.' using errcode = 'insufficient_privilege';
  end if;
  select * into a from public.agendamentos where id = p_agendamento for update;
  if a.id is null then
    raise exception 'Não achei este horário.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(a.salao_id) then
    raise exception 'Só o balcão e a gestão trocam quem atendeu.' using errcode = 'insufficient_privilege';
  end if;
  if a.arquivado_em is not null or a.status not in ('pendente', 'confirmado', 'em_atendimento') then
    raise exception 'Só dá para trocar quem atendeu antes de concluir o horário.'
      using errcode = 'check_violation';
  end if;
  select coalesce(s.fuso, 'America/Sao_Paulo') into v_fuso from public.saloes s where s.id = a.salao_id;
  if (a.inicio at time zone v_fuso)::date > public.hoje_no_salao(a.salao_id) then
    raise exception 'Este horário é de outro dia: use Remarcar para escolher quem vai atender.'
      using errcode = 'check_violation';
  end if;
  select pr.nome into v_nome from public.profissionais pr
   where pr.id = p_profissional and pr.salao_id = a.salao_id and pr.ativo;
  if v_nome is null then
    raise exception 'Escolha quem atendeu.' using errcode = 'check_violation';
  end if;
  if p_profissional = a.profissional_id then
    return jsonb_build_object('ok', true, 'mudou', false, 'profissional', v_nome);
  end if;
  if public.ha_choque(p_profissional, a.inicio, a.fim, a.id) is not null then
    raise exception '% tem outro horário marcado nesse mesmo horário.', v_nome
      using errcode = 'check_violation';
  end if;

  v_encaixe := a.encaixe
    or not public.cabe_na_jornada(p_profissional, a.inicio, a.fim)
    or public.ha_bloqueio(p_profissional, a.inicio, a.fim) is not null;
  begin
    update public.agendamentos
       set profissional_id = p_profissional, encaixe = v_encaixe,
           encaixe_por = case when v_encaixe and not a.encaixe then auth.uid() else a.encaixe_por end
     where id = a.id;
  exception when exclusion_violation then
    raise exception '% tem outro horário marcado nesse mesmo horário.', v_nome
      using errcode = 'check_violation';
  end;

  -- A comissão passa a ser a dela (a do serviço, se houver; senão a da
  -- ficha dela) — a mesma conta do Remarcar.
  update public.agendamento_servicos asv
     set comissao_pct = coalesce(sv.comissao_pct, pr.comissao_pct, 0)
    from public.servicos sv, public.profissionais pr
   where asv.agendamento_id = a.id and sv.id = asv.servico_id and pr.id = p_profissional;

  -- O lembrete que ainda não saiu diz a profissional: refeito com a nova.
  perform public.refazer_lembrete_cliente(a.id);

  return jsonb_build_object('ok', true, 'mudou', true, 'profissional', v_nome, 'encaixe', v_encaixe);
end $$;

revoke all on function public.trocar_quem_atende(uuid, uuid) from public, anon;
grant execute on function public.trocar_quem_atende(uuid, uuid) to authenticated;

-- ###########################################################################
-- ## 50_pacote_excluir.sql
-- ###########################################################################

-- ===========================================================================
-- 50_pacote_excluir.sql — excluir um pacote que o restaurante não quer mais
--
-- O pedido: "no pacote não tem como excluir caso eu não queira mais; se
-- tiver pessoas agendadas no pacote, não consigo excluir — só excluir quando
-- não tiver pessoas nesse pacote".
--
-- ── AS TRÊS SITUAÇÕES ─────────────────────────────────────────────────────
--   · tem cliente NO pacote (vínculo não cancelado e ainda dentro da
--     validade): NÃO exclui, e diz quem — tire as clientes do pacote primeiro
--     (o "Tirar") ou espere vencer;
--   · nunca foi vendido: apaga de verdade, com os serviços dele;
--   · já foi vendido, e ninguém está mais nele: sai da lista (arquivado), e o
--     HISTÓRICO FICA. Apagar levaria junto, em cascata, os vínculos antigos —
--     e com eles o que diz que aquelas sessões eram do pacote e quanto ele
--     rendeu. Some da tela; não some do passado.
--
-- E o banco segura o resto: apagar direto (pela API, pela sincronização do
-- painel) um pacote com cliente ou com histórico é recusado.
--
-- ── "SÓ SE NÃO TIVER NENHUM ATENDIMENTO MAIS A FAZER" ─────────────────────
-- O segundo pedido: "os pacotes só poderão ser excluídos se não tiver nenhum
-- atendimento mais a se fazer, ou seja, antes de excluir tem que retirar,
-- desvincular". Contar só a validade deixava um furo: o vínculo vencido com
-- uma sessão ainda marcada para a frente (remarcada para depois do
-- vencimento, por exemplo). Ninguém aparecia "no pacote", o pacote saía da
-- lista — e o horário continuava na agenda como sessão de um pacote que não
-- estava mais em lugar nenhum. Agora esse vínculo também conta como gente
-- no pacote, até ser tirado (o Tirar cancela as sessões que ainda viriam).
-- ===========================================================================

alter table public.pacotes add column if not exists arquivado_em timestamptz;

-- Quem está NO pacote agora: não cancelado, e ainda dentro da validade OU
-- com sessão do pacote ainda por acontecer (as mesmas que o Tirar cancela).
create or replace function public.clientes_no_pacote(p_pacote uuid)
returns text language sql stable security definer set search_path = public as $$
  select string_agg(distinct c.nome, ', ' order by c.nome)
    from public.pacote_clientes pc join public.clientes c on c.id = pc.cliente_id
   where pc.pacote_id = p_pacote and pc.cancelado_em is null
     and (pc.vence_em >= public.hoje_no_salao(c.salao_id)
          or exists (select 1 from public.agendamentos a
                      where a.pacote_cliente_id = pc.id
                        and a.status in ('pendente', 'confirmado')
                        and a.inicio > now()))
$$;

create or replace function public.excluir_pacote(p_pacote uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_pac public.pacotes%rowtype; v_quem text;
begin
  select * into v_pac from public.pacotes where id = p_pacote;
  if v_pac.id is null then
    raise exception 'Não achei este pacote.' using errcode = 'check_violation';
  end if;
  if not public.e_gestor(v_pac.salao_id) then
    raise exception 'Só o proprietário ou um administrador exclui pacote.'
      using errcode = 'insufficient_privilege';
  end if;
  v_quem := public.clientes_no_pacote(p_pacote);
  if v_quem is not null then
    raise exception 'Ainda tem cliente neste pacote (%). Tire do pacote primeiro (botão Tirar) e depois exclua.', v_quem
      using errcode = 'check_violation';
  end if;
  if not exists (select 1 from public.pacote_clientes pc where pc.pacote_id = p_pacote) then
    delete from public.pacotes where id = p_pacote;
    return jsonb_build_object('ok', true, 'acao', 'apagado');
  end if;
  update public.pacotes set arquivado_em = now(), ativo = false where id = p_pacote;
  return jsonb_build_object('ok', true, 'acao', 'arquivado');
end $$;

-- A trava do banco: apagar direto não leva cliente nem histórico junto.
create or replace function public.tg_pacote_nao_apaga()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_quem text;
begin
  /* ⚠ EM CASCATA, DEIXA. Excluir a conta (36) apaga o restaurante, e o restaurante leva
     os pacotes junto — aí a trava não pode segurar, ou ninguém conseguiria
     mais excluir o próprio restaurante. A cascata chega aqui de dentro do gatilho
     da chave estrangeira (profundidade > 1); o apagar direto, com 1. */
  if pg_trigger_depth() > 1 then return old; end if;
  v_quem := public.clientes_no_pacote(old.id);
  if v_quem is not null then
    raise exception 'Ainda tem cliente neste pacote (%). Tire do pacote primeiro (botão Tirar) e depois exclua.', v_quem
      using errcode = 'check_violation';
  end if;
  if exists (select 1 from public.pacote_clientes pc where pc.pacote_id = old.id) then
    raise exception 'Este pacote já foi vendido: ele sai da lista, mas o histórico fica. Use Excluir no pacote.'
      using errcode = 'check_violation';
  end if;
  return old;
end $$;
drop trigger if exists tg_pacote_nao_apaga on public.pacotes;
create trigger tg_pacote_nao_apaga before delete on public.pacotes
  for each row execute function public.tg_pacote_nao_apaga();

revoke all on function public.clientes_no_pacote(uuid) from public, anon, authenticated;
revoke all on function public.excluir_pacote(uuid) from public, anon;
grant execute on function public.excluir_pacote(uuid) to authenticated;

-- ###########################################################################
-- ## 51_google.sql
-- ###########################################################################

-- ===========================================================================
-- 51_google.sql — entrar com a conta Google: completar o cadastro
--
-- O pedido: "é possível fazer o cadastro com o Google?". O login em si é do
-- Supabase Auth (o provedor Google ligado no painel do Supabase, com o
-- Client ID e o Client Secret do Google Cloud — que NUNCA passam por aqui
-- nem pelo navegador). O que o Google entrega é só nome e e-mail.
--
-- E o restaurante precisa do WhatsApp (é por ele que a ficha é achada e que as
-- mensagens chegam) e do aniversário (Aniversariantes). Então, na primeira
-- vez, a tela pede os dois — e esta função os grava no perfil de quem está
-- logado. Depois disso o caminho é o de sempre: `cadastrar_minha_ficha`
-- (48) liga ou cria a ficha no restaurante, sem duplicar.
--
-- ── AS REGRAS ─────────────────────────────────────────────────────────────
--   · só a própria pessoa, logada;
--   · o WhatsApp que já é de OUTRA conta não é tomado (o índice único do
--     perfil não deixa, e a frase diz o que fazer: entrar com aquela conta);
--   · o perfil que já tem WhatsApp não troca por aqui;
--   · o aniversário só preenche o vazio (data impossível é recusada).
-- ===========================================================================

create or replace function public.completar_meu_cadastro(
  p_telefone text, p_nascimento date default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_eu uuid := auth.uid(); v_tel text; p public.perfis%rowtype;
begin
  if v_eu is null then
    raise exception 'Entre de novo para completar o cadastro.' using errcode = 'insufficient_privilege';
  end if;
  select * into p from public.perfis where id = v_eu;
  if p.id is null then
    raise exception 'Não achei a sua conta. Entre de novo.' using errcode = 'check_violation';
  end if;
  if p_nascimento is not null and (p_nascimento > current_date or p_nascimento < date '1900-01-01') then
    raise exception 'Confira a data do aniversário.' using errcode = 'check_violation';
  end if;

  if p.telefone is null then
    v_tel := public.para_e164(p_telefone);
    if v_tel is null or length(public.so_digitos(v_tel)) < 12 then
      raise exception 'Falta o WhatsApp com DDD.' using errcode = 'check_violation';
    end if;
    if exists (select 1 from public.perfis o where o.telefone = v_tel and o.id <> v_eu) then
      raise exception 'Este WhatsApp já está em outra conta. Entre com o e-mail e a senha dela, ou fale com o restaurante.'
        using errcode = 'check_violation';
    end if;
    update public.perfis set telefone = v_tel where id = v_eu;
  end if;
  update public.perfis set nascimento = coalesce(nascimento, p_nascimento) where id = v_eu;

  select * into p from public.perfis where id = v_eu;
  return jsonb_build_object('nome', p.nome, 'telefone', p.telefone, 'email', p.email,
                            'nascimento', p.nascimento);
end $$;

revoke all on function public.completar_meu_cadastro(text, date) from public, anon;
grant execute on function public.completar_meu_cadastro(text, date) to authenticated;

-- ###########################################################################
-- ## 52_mensagens_novas.sql
-- ###########################################################################

-- ===========================================================================
-- 52_mensagens_novas.sql — as mensagens do Crediário e a de horário remarcado
--
-- O pedido: "todos os modelos foram enviados para a Meta, aguardando
-- aprovar — e no sistema tem que ter a opção de desligar pelo dono do restaurante;
-- no crediário, uma aba se ele quiser desligar cada mensagem".
--
-- ── O CREDIÁRIO (47): QUATRO AVISOS PARA A CLIENTE ──────────────────────
--   · COMPRA: logo depois da venda, o resumo — o valor e as parcelas;
--   · LEMBRETE: dois dias antes de cada vencimento, às 10h do restaurante;
--   · VENCE HOJE: no dia, às 10h, se a parcela ainda estiver em aberto;
--   · ATRASO: um dia depois, às 10h, se continuar em aberto. Uma vez só.
-- Pagou a parcela (ou a venda foi desfeita), o que estava na fila sai.
-- Pagou uma parte, o texto passa a dizer o que falta. Desfez o recebimento,
-- o aviso volta — se ainda der tempo.
--
-- ⚠ FRANQUIA PRÓPRIA, do plano do Crediário que a loja contratou (200 no
-- de entrada; "200 é para uma loja menor — e a loja maior?": o número mora
-- no catálogo, `adicionais.recursos.mensagens_crediario`, e um plano maior
-- é só mais uma linha lá). Elas não gastam a franquia do plano da agenda, e
-- a da agenda não as segura: o `mensagens_no_mes` deixa de contá-las e o
-- `pode_enviar_tipo` as mede à parte. Passou do limite no mês, as do
-- Crediário esperam o mês seguinte.
--
-- ── O HORÁRIO REMARCADO (49) ─────────────────────────────────────────────
-- O restaurante remarcou pelo painel (o dia ou a hora): a cliente recebe o
-- horário de antes e o novo. Trocar só a profissional não avisa. Remarcou de
-- novo antes de sair, só a última vai.
--
-- ── ⚠ SÓ SAEM COM OS MODELOS APROVADOS NA META ────────────────────────────
-- Como as do pacote (45): até a plataforma ver os modelos aprovados e ligar
-- no admin, NADA vai para a fila. Um interruptor para o Crediário, um para o
-- remarcado — aprovam em dias diferentes.
--
-- ── E O DONO ESCOLHE ─────────────────────────────────────────────────────
-- Uma chave para cada uma, ligadas por padrão (falam do que a cliente já
-- comprou ou marcou): `notifCredCompra`, `notifCredLembrete`,
-- `notifCredVenceHoje`, `notifCredAtraso` (na aba Mensagens do Crediário) e
-- `notifRemarcado` (em Notificações). Desligou, o que estava na fila sai.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) OS TIPOS, OS MODELOS E A FRANQUIA
-- ---------------------------------------------------------------------------
alter table public.notificacoes drop constraint if exists notificacoes_tipo_check;
alter table public.notificacoes add constraint notificacoes_tipo_check
  check (tipo in ('confirmacao','lembrete','resumo','novo','lembrete_equipe',
                  'pedido_novo','pedido_confirmado','pedido_a_caminho',
                  'pedido_pronto','pedido_cancelado',
                  'pacote_renovar','pacote_pagamento','pacote_agenda',
                  -- O Crediário e o remarcado (52).
                  'crediario_compra','crediario_lembrete','crediario_vence_hoje',
                  'crediario_atraso','remarcado'));

/* O modelo aprovado na Meta, por tipo — a lista inteira (a do 37 e as
   novas). Texto e ordem das variáveis no MODELOS.md. */
create or replace function public.modelo_de(p_tipo text)
returns text language sql stable set search_path = public as $$
  select case p_tipo
    when 'confirmacao'       then 'pedihub_confirmacao'
    when 'lembrete'          then 'pedihub_lembrete'
    when 'novo'              then 'pedihub_aviso_profissional'
    when 'resumo'            then 'pedihub_agenda_hoje'
    when 'lembrete_equipe'   then 'pedihub_lembrete_equipe'
    when 'pedido_novo'       then 'pedihub_pedido_novo'
    when 'pedido_confirmado' then 'pedihub_pedido_confirmado'
    when 'pedido_a_caminho'  then 'pedihub_pedido_a_caminho'
    when 'pedido_pronto'     then 'pedihub_pedido_pronto'
    when 'pedido_cancelado'  then 'pedihub_pedido_cancelado'
    -- A última sessão (tipo `pacote_renovar`, o nome antigo do aviso): o
    -- `pedihub_pacote_renovacao` a Meta aprovou como Marketing.
    when 'pacote_renovar'    then 'pedihub_pacote_ultima_sessao'
    when 'pacote_pagamento'  then 'pedihub_pacote_pagamento'
    when 'pacote_agenda'     then 'pedihub_pacote_agenda'
    when 'crediario_compra'     then 'pedihub_crediario_compra'
    when 'crediario_lembrete'   then 'pedihub_crediario_lembrete'
    when 'crediario_vence_hoje' then 'pedihub_crediario_vence_hoje'
    when 'crediario_atraso'     then 'pedihub_crediario_atraso'
    when 'remarcado'            then 'pedihub_remarcado'
  end
  || case when p_tipo in ('confirmacao', 'lembrete', 'novo', 'lembrete_equipe')
               and public.mensagens_com_pagamento()
          -- A confirmação se chama _valor1: o _pagamento dela a Meta passou
          -- para Marketing (MODELOS.md).
          then case when p_tipo = 'confirmacao' then '_valor1' else '_pagamento' end
          else '' end
$$;

-- A franquia do PLANO não conta as do Crediário: elas têm a delas.
create or replace function public.mensagens_no_mes(p_salao uuid)
returns int language sql stable security definer set search_path = public as $$
  with mes as (select c.ini from public.ciclo_mensagens(p_salao) c)
  select ((select count(*)
             from public.notificacoes n, mes
            where n.salao_id = p_salao
              and n.status in ('enviado','entregue','lido')
              and n.enviado_em >= mes.ini
              and n.tipo not like 'crediario%')
        + (select count(*)
             from public.campanha_destinatarios d, mes
            where d.salao_id = p_salao
              and d.status = 'enviado'
              and d.enviado_em >= mes.ini))::int
$$;

-- A franquia do Crediário: a do plano dele que a loja tem ativo (o maior,
-- se por um momento houver dois). Sem nenhum ativo (o teste grátis, que dá o
-- Crediário pelo plano), a do menor do catálogo. Contadas no mesmo ciclo do
-- plano da agenda.
drop function if exists public.crediario_teto_mensagens();
create or replace function public.crediario_teto_mensagens(p_salao uuid)
returns int language sql stable security definer set search_path = public as $$
  select coalesce(
    max(nullif(ad.recursos->>'mensagens_crediario', '')::int)
      filter (where public.adicional_ativo(p_salao, ad.codigo)),
    min(nullif(ad.recursos->>'mensagens_crediario', '')::int),
    200)
    from public.adicionais ad where ad.recurso = 'crediario'
$$;

create or replace function public.crediario_mensagens_no_mes(p_salao uuid)
returns int language sql stable security definer set search_path = public as $$
  select count(*)::int
    from public.notificacoes n, public.ciclo_mensagens(p_salao) c
   where n.salao_id = p_salao
     and n.status in ('enviado','entregue','lido')
     and n.enviado_em >= c.ini
     and n.tipo like 'crediario%'
$$;

/* A cota por tipo (22 e 37), com as novas: as do Crediário só com o módulo
   ativo e dentro das 200 dele; o remarcado vai para a cliente, então segue
   até o teto do plano, como a confirmação. */
create or replace function public.pode_enviar_tipo(p_salao uuid, p_tipo text)
returns boolean language sql stable security definer set search_path = public as $$
  select case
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

-- ---------------------------------------------------------------------------
-- 2) OS INTERRUPTORES DA PLATAFORMA (depois de ver os modelos aprovados)
-- ---------------------------------------------------------------------------
create or replace function public.mensagens_do_crediario()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select a.valor = 'true'::jsonb from public.plataforma_ajustes a
                    where a.chave = 'mensagensCrediario'), false)
$$;

create or replace function public.mensagem_remarcado()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select a.valor = 'true'::jsonb from public.plataforma_ajustes a
                    where a.chave = 'mensagemRemarcado'), false)
$$;

-- ---------------------------------------------------------------------------
-- 3) O QUE DEVE ESTAR NA FILA, PARA UMA VENDA NO CREDIÁRIO
--
-- Uma função diz o que deve estar lá; os gatilhos a chamam sempre que algo
-- muda (a venda, um recebimento, a chave do restaurante, o interruptor). A gravação
-- é a do pacote (`gravar_aviso_do_pacote`, 45): cria, refaz o texto, volta
-- da fila cancelada, e nunca toca no que já saiu.
-- ---------------------------------------------------------------------------
create or replace function public.avisos_do_crediario(p_crediario uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  r record; pa record; v_tel text; v_nome text; v_pix text; v_pag text; v_comum text;
  v_motivo text; v_lista text; v_qual text; v_saldo numeric; v_venc text;
  v_10h timestamptz;
begin
  select cr.id, cr.salao_id, cr.cliente_id, cr.valor, cr.parcelas, cr.criado_em, cr.desfeito_em,
         cr.pagamento_id, sa.nome as casa, coalesce(sa.fuso, 'America/Sao_Paulo') as fuso, sa.cfg,
         c.nome as cliente, c.telefone
    into r
    from public.crediarios cr
    join public.saloes sa on sa.id = cr.salao_id
    join public.clientes c on c.id = cr.cliente_id
   where cr.id = p_crediario;
  if r.id is null then return; end if;
  -- A venda ainda está nascendo (as parcelas entram antes do pagamento que
  -- fecha a comanda): espera o fim, quando o `pagamento_id` chega.
  if r.pagamento_id is null and r.desfeito_em is null then return; end if;

  v_tel := public.so_digitos(r.telefone);
  v_nome := public.variavel_limpa(split_part(btrim(coalesce(r.cliente, 'cliente')), ' ', 1));
  -- A chave Pix só quando o restaurante aceita Pix (como o pacote, 45).
  v_pix := case when coalesce(r.cfg->'pagamentos'->'formas', '[]'::jsonb) ? 'pix'
                then 'Pix (chave: ' || nullif(btrim(coalesce(r.cfg->'pagamentos'->>'pix', '')), '') || ')' end;
  v_pag := coalesce(v_pix, 'combine com o restaurante');

  v_comum := case
    when r.desfeito_em is not null then 'venda desfeita'
    when not public.mensagens_do_crediario() then 'mensagens do crediário desligadas'
    when not coalesce(public.recurso_bool(r.salao_id, 'crediario'), false) then 'módulo Crediário inativo'
    when coalesce(v_tel, '') = '' then 'cliente sem telefone'
  end;

  -- COMPRA: logo depois da venda. Só a venda de agora: ligar o interruptor
  -- não manda resumo de compra antiga (a folga de -1 hora: nasce até uma
  -- hora depois da venda, e não depois disso).
  select string_agg(pa2.numero || 'ª ' || public.reais(pa2.valor) || ' em '
                    || to_char(pa2.vence_em, 'DD/MM'), '; ' order by pa2.numero)
    into v_lista
    from public.crediario_parcelas pa2 where pa2.crediario_id = r.id;
  v_motivo := coalesce(v_comum, case
    when not public.notif_liga(r.salao_id, 'notifCredCompra', true) then 'desligado pelo restaurante' end);
  perform public.gravar_aviso_do_pacote(r.salao_id, 'crediario_compra', 'crediario_compra:' || r.id,
    v_motivo, r.criado_em, interval '-1 hour', r.criado_em + interval '6 hours',
    v_tel, r.cliente_id, null,
    'Olá, ' || v_nome || '. Resumo da sua compra no crediário em ' || r.casa || '.'
      || E'\n\n💰 Valor no crediário: ' || public.reais(r.valor)
      || E'\n🗓️ Parcelas: ' || coalesce(v_lista, '—')
      || E'\n\nGuarde esta mensagem. Mensagem automática do sistema do restaurante.',
    jsonb_build_array(v_nome, public.variavel_limpa(r.casa),
                      public.variavel_limpa(public.reais(r.valor)), public.variavel_limpa(v_lista)));

  -- AS PARCELAS: lembrete, vence hoje e atraso, cada uma com a sua hora.
  for pa in select p.id, p.numero, p.valor, p.vence_em from public.crediario_parcelas p
             where p.crediario_id = r.id order by p.numero loop
    v_saldo := public.saldo_da_parcela(pa.id);
    v_qual := pa.numero || ' de ' || r.parcelas;
    v_venc := to_char(pa.vence_em, 'DD/MM');

    -- Lembrete: dois dias antes, às 10h.
    v_10h := ((pa.vence_em - 2) + time '10:00') at time zone r.fuso;
    v_motivo := coalesce(v_comum, case
      when v_saldo <= 0 then 'parcela paga'
      when not public.notif_liga(r.salao_id, 'notifCredLembrete', true) then 'desligado pelo restaurante' end);
    perform public.gravar_aviso_do_pacote(r.salao_id, 'crediario_lembrete', 'crediario_lembrete:' || pa.id,
      v_motivo, v_10h, interval '0', (pa.vence_em + time '00:00') at time zone r.fuso,
      v_tel, r.cliente_id, null,
      'Olá, ' || v_nome || '. Lembrete da parcela ' || v_qual || ' do seu crediário em ' || r.casa || '.'
        || E'\n\n💰 Valor: ' || public.reais(v_saldo)
        || E'\n📅 Vencimento: ' || v_venc
        || E'\n💳 Pagamento: ' || v_pag
        || E'\n\nSe você já pagou, desconsidere esta mensagem. Mensagem automática do sistema do restaurante.',
      jsonb_build_array(v_nome, v_qual, public.variavel_limpa(r.casa),
                        public.variavel_limpa(public.reais(v_saldo)), v_venc, public.variavel_limpa(v_pag)));

    -- Vence hoje: no dia, às 10h.
    v_10h := (pa.vence_em + time '10:00') at time zone r.fuso;
    v_motivo := coalesce(v_comum, case
      when v_saldo <= 0 then 'parcela paga'
      when not public.notif_liga(r.salao_id, 'notifCredVenceHoje', true) then 'desligado pelo restaurante' end);
    perform public.gravar_aviso_do_pacote(r.salao_id, 'crediario_vence_hoje', 'crediario_vence_hoje:' || pa.id,
      v_motivo, v_10h, interval '0', ((pa.vence_em + 1) + time '00:00') at time zone r.fuso,
      v_tel, r.cliente_id, null,
      'Olá, ' || v_nome || '. A parcela ' || v_qual || ' do seu crediário em ' || r.casa || ' vence hoje.'
        || E'\n\n💰 Valor: ' || public.reais(v_saldo)
        || E'\n💳 Pagamento: ' || v_pag
        || E'\n\nSe você já pagou, desconsidere esta mensagem. Mensagem automática do sistema do restaurante.',
      jsonb_build_array(v_nome, v_qual, public.variavel_limpa(r.casa),
                        public.variavel_limpa(public.reais(v_saldo)), public.variavel_limpa(v_pag)));

    -- Atraso: um dia depois, às 10h. Uma vez só (a chave é da parcela).
    v_10h := ((pa.vence_em + 1) + time '10:00') at time zone r.fuso;
    v_motivo := coalesce(v_comum, case
      when v_saldo <= 0 then 'parcela paga'
      when not public.notif_liga(r.salao_id, 'notifCredAtraso', true) then 'desligado pelo restaurante' end);
    perform public.gravar_aviso_do_pacote(r.salao_id, 'crediario_atraso', 'crediario_atraso:' || pa.id,
      v_motivo, v_10h, interval '0', ((pa.vence_em + 2) + time '00:00') at time zone r.fuso,
      v_tel, r.cliente_id, null,
      'Olá, ' || v_nome || '. A parcela ' || v_qual || ' do seu crediário em ' || r.casa
        || ' venceu em ' || v_venc || ' e ainda aparece em aberto.'
        || E'\n\n💰 Valor: ' || public.reais(v_saldo)
        || E'\n💳 Pagamento: ' || v_pag
        || E'\n\nSe você já pagou, desconsidere esta mensagem. Em caso de dúvida, fale com o restaurante. Mensagem automática do sistema do restaurante.',
      jsonb_build_array(v_nome, v_qual, public.variavel_limpa(r.casa), v_venc,
                        public.variavel_limpa(public.reais(v_saldo)), public.variavel_limpa(v_pag)));
  end loop;
end $$;

/* As vendas de um restaurante (ou de todos) que ainda têm parcela em aberto: ligou
   ou desligou uma chave, ou o interruptor, a fila de todas é refeita. */
create or replace function public.refazer_avisos_do_crediario(p_salao uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare x record; v_n int := 0;
begin
  for x in select cr.id from public.crediarios cr
            where (p_salao is null or cr.salao_id = p_salao)
              and cr.desfeito_em is null
              and exists (select 1 from public.crediario_parcelas pa
                           where pa.crediario_id = cr.id and public.saldo_da_parcela(pa.id) > 0) loop
    perform public.avisos_do_crediario(x.id);
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;

-- Os gatilhos: a venda fechou (o pagamento chegou) ou foi desfeita…
create or replace function public.tg_crediario_avisos()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.avisos_do_crediario(new.id);
  return new;
end $$;
drop trigger if exists tg_crediario_avisos on public.crediarios;
create trigger tg_crediario_avisos
  after update of pagamento_id, desfeito_em on public.crediarios
  for each row execute function public.tg_crediario_avisos();

-- …entrou um recebimento, ou um foi desfeito…
create or replace function public.tg_crediario_receb_avisos()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.avisos_do_crediario(new.crediario_id);
  return new;
end $$;
drop trigger if exists tg_crediario_receb_avisos on public.crediario_recebimentos;
create trigger tg_crediario_receb_avisos
  after insert or update of desfeito_em on public.crediario_recebimentos
  for each row execute function public.tg_crediario_receb_avisos();

-- …ou o dono mexeu numa das quatro chaves.
create or replace function public.tg_salao_avisos_do_crediario()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (old.cfg->'notifCredCompra') is distinct from (new.cfg->'notifCredCompra')
     or (old.cfg->'notifCredLembrete') is distinct from (new.cfg->'notifCredLembrete')
     or (old.cfg->'notifCredVenceHoje') is distinct from (new.cfg->'notifCredVenceHoje')
     or (old.cfg->'notifCredAtraso') is distinct from (new.cfg->'notifCredAtraso')
     or (old.cfg->'pagamentos') is distinct from (new.cfg->'pagamentos') then
    perform public.refazer_avisos_do_crediario(new.id);
  end if;
  return new;
end $$;
drop trigger if exists tg_salao_avisos_do_crediario on public.saloes;
create trigger tg_salao_avisos_do_crediario
  after update of cfg on public.saloes
  for each row execute function public.tg_salao_avisos_do_crediario();

/* A aba Mensagens do Crediário: se já estão saindo, quanto da franquia foi
   usado, e as quatro chaves. Lê quem vê o crediário (o balcão e a gestão). */
create or replace function public.crediario_mensagens(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão veem o crediário.' using errcode = 'insufficient_privilege';
  end if;
  return jsonb_build_object(
    'liberadas', public.mensagens_do_crediario(),
    'usadas', public.crediario_mensagens_no_mes(p_salao),
    'teto', public.crediario_teto_mensagens(p_salao),
    'compra', public.notif_liga(p_salao, 'notifCredCompra', true),
    'lembrete', public.notif_liga(p_salao, 'notifCredLembrete', true),
    'venceHoje', public.notif_liga(p_salao, 'notifCredVenceHoje', true),
    'atraso', public.notif_liga(p_salao, 'notifCredAtraso', true));
end $$;

-- ---------------------------------------------------------------------------
-- 4) O HORÁRIO REMARCADO
--
-- Chamado pelo `remarcar_pelo_salao` (49), com o horário e a profissional
-- de antes. Mudou o dia ou a hora, e o horário novo é no futuro: vai agora.
-- Remarcou de novo antes de sair, a anterior sai da fila — só a última vale.
-- ---------------------------------------------------------------------------
create or replace function public.avisar_remarcado(p_agendamento uuid, p_antes timestamptz,
                                                   p_prof_antes uuid)
returns boolean language plpgsql security definer set search_path = public as $$
declare a record; v_tel text; d jsonb; v_antes text;
  v_dias text[] := array['domingo','segunda','terça','quarta','quinta','sexta','sábado'];
begin
  select ag.id, ag.salao_id, ag.cliente_id, ag.inicio, ag.status, ag.profissional_id,
         coalesce(sa.fuso, 'America/Sao_Paulo') as fuso, c.telefone
    into a
    from public.agendamentos ag
    join public.saloes sa on sa.id = ag.salao_id
    left join public.clientes c on c.id = ag.cliente_id
   where ag.id = p_agendamento;
  if a.id is null or a.inicio <= now() or a.status not in ('pendente', 'confirmado') then
    return false;
  end if;
  -- Só quando muda o DIA ou a HORA: trocar só a profissional (num pacote, a
  -- Bia no lugar da Ju) não é motivo para mensagem — o horário dela é o mesmo.
  if a.inicio = p_antes then return false; end if;
  if not public.mensagem_remarcado() or not public.notif_liga(a.salao_id, 'notifRemarcado', true) then
    return false;
  end if;
  v_tel := public.so_digitos(a.telefone);
  if coalesce(v_tel, '') = '' then return false; end if;

  d := public.pecas_agendamento(a.id);
  v_antes := v_dias[extract(dow from (p_antes at time zone a.fuso))::int + 1] || ', '
             || to_char(p_antes at time zone a.fuso, 'DD/MM "às" HH24:MI');

  update public.notificacoes
     set status = 'cancelado', motivo = 'remarcado de novo'
   where agendamento_id = a.id and tipo = 'remarcado' and status = 'pendente';

  insert into public.notificacoes
    (salao_id, tipo, destino, cliente_id, agendamento_id, quando, corpo, chave, modelo, variaveis)
  values (a.salao_id, 'remarcado', v_tel, a.cliente_id, a.id, now(),
          'Olá, ' || (d->>'primeiro') || '. Seu horário no ' || (d->>'casa') || ' foi remarcado.'
            || E'\n\n🔁 Antes: ' || v_antes
            || E'\n📅 Nova data: ' || (d->>'data')
            || E'\n🕐 Novo horário: ' || (d->>'hora')
            || E'\n✂️ Serviço: ' || (d->>'servico')
            || E'\n👤 Profissional: ' || (d->>'prof')
            || E'\n\nSe o novo horário não for bom para você, fale com o restaurante. Aviso automático do sistema de agendamento.',
          'remarcado:' || a.id || ':' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSUS'),
          public.modelo_de('remarcado'),
          jsonb_build_array(public.variavel_limpa(d->>'primeiro'), public.variavel_limpa(d->>'casa'),
                            public.variavel_limpa(v_antes), public.variavel_limpa(d->>'data'),
                            public.variavel_limpa(d->>'hora'), public.variavel_limpa(d->>'servico'),
                            public.variavel_limpa(d->>'prof')))
  on conflict (salao_id, chave) do nothing;
  return true;
end $$;

-- ---------------------------------------------------------------------------
-- 5) A PLATAFORMA LIGA E DESLIGA
-- ---------------------------------------------------------------------------
create or replace function public.definir_mensagens_do_crediario(p_ligar boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma liga os modelos de mensagem.' using errcode = 'insufficient_privilege';
  end if;
  insert into public.plataforma_ajustes (chave, valor, atualizado_em)
       values ('mensagensCrediario', to_jsonb(coalesce(p_ligar, false)), now())
  on conflict (chave) do update set valor = excluded.valor, atualizado_em = now();
  -- Desligou: o que estava na fila sai. Ligou: as vendas em aberto ganham os
  -- avisos das parcelas que ainda vêm (o resumo de compra antiga, não).
  v_n := public.refazer_avisos_do_crediario(null);
  if not coalesce(p_ligar, false) then
    update public.notificacoes
       set status = 'cancelado', motivo = 'mensagens do crediário desligadas'
     where tipo like 'crediario%' and status = 'pendente';
  end if;
  return jsonb_build_object('ligado', public.mensagens_do_crediario(), 'vendas', v_n);
end $$;

create or replace function public.definir_mensagem_remarcado(p_ligar boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma liga os modelos de mensagem.' using errcode = 'insufficient_privilege';
  end if;
  insert into public.plataforma_ajustes (chave, valor, atualizado_em)
       values ('mensagemRemarcado', to_jsonb(coalesce(p_ligar, false)), now())
  on conflict (chave) do update set valor = excluded.valor, atualizado_em = now();
  if not coalesce(p_ligar, false) then
    update public.notificacoes
       set status = 'cancelado', motivo = 'mensagem de remarcado desligada'
     where tipo = 'remarcado' and status = 'pendente';
  end if;
  return jsonb_build_object('ligado', public.mensagem_remarcado());
end $$;

-- O que o admin lê (21), com os dois interruptores novos.
create or replace function public.ajustes_da_plataforma()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê os ajustes.' using errcode = 'insufficient_privilege';
  end if;
  return jsonb_build_object('mensagensComPagamento', public.mensagens_com_pagamento(),
    'mensagensPacote', coalesce((select a.valor = 'true'::jsonb from public.plataforma_ajustes a
                                  where a.chave = 'mensagensPacote'), false),
    'mensagensCrediario', public.mensagens_do_crediario(),
    'mensagemRemarcado', public.mensagem_remarcado());
end $$;

-- ---------------------------------------------------------------------------
-- 6) QUEM CHAMA
-- ---------------------------------------------------------------------------
revoke all on function public.crediario_teto_mensagens(uuid) from public, anon, authenticated;
revoke all on function public.crediario_mensagens_no_mes(uuid) from public, anon, authenticated;
revoke all on function public.pode_enviar_tipo(uuid, text) from public, anon, authenticated;
revoke all on function public.mensagens_no_mes(uuid) from public, anon, authenticated;
grant execute on function public.mensagens_no_mes(uuid) to service_role;
revoke all on function public.mensagens_do_crediario() from public, anon;
grant execute on function public.mensagens_do_crediario() to authenticated;
revoke all on function public.mensagem_remarcado() from public, anon;
grant execute on function public.mensagem_remarcado() to authenticated;
revoke all on function public.avisos_do_crediario(uuid) from public, anon, authenticated;
revoke all on function public.refazer_avisos_do_crediario(uuid) from public, anon, authenticated;
revoke all on function public.tg_crediario_avisos() from public, anon, authenticated;
revoke all on function public.tg_crediario_receb_avisos() from public, anon, authenticated;
revoke all on function public.tg_salao_avisos_do_crediario() from public, anon, authenticated;
revoke all on function public.avisar_remarcado(uuid, timestamptz, uuid) from public, anon, authenticated;
revoke all on function public.crediario_mensagens(uuid) from public, anon;
grant execute on function public.crediario_mensagens(uuid) to authenticated;
revoke all on function public.definir_mensagens_do_crediario(boolean) from public, anon;
grant execute on function public.definir_mensagens_do_crediario(boolean) to authenticated;
revoke all on function public.definir_mensagem_remarcado(boolean) from public, anon;
grant execute on function public.definir_mensagem_remarcado(boolean) to authenticated;
revoke all on function public.ajustes_da_plataforma() from public, anon;
grant execute on function public.ajustes_da_plataforma() to authenticated;

-- ###########################################################################
-- ## 53_pedidos_loja.sql
-- ###########################################################################

-- ===========================================================================
-- 53_pedidos_loja.sql — o pedido da loja, gravado, e a venda no painel
--
-- O pedido do dono: "caso alguém se interesse pelos produtos e faça seu
-- pedido, no ícone do WhatsApp... a pessoa tem que fazer seu cadastro e
-- depois enviar no WhatsApp do jeito que está, e quando clicar enviar vai
-- aparecer no painel, no módulo pedidos, que aí eu tenho que confirmar a
-- lista e como será o pagamento — e o crediário, se tiver o módulo".
--
-- ── O CAMINHO ─────────────────────────────────────────────────────────────
--   1. a cliente monta o carrinho no link e toca em Enviar pelo WhatsApp;
--   2. sem conta, faz o cadastro (o link pede); a ficha nasce ou é ligada;
--   3. o pedido é GRAVADO aqui (`fazer_pedido_loja`), com número, e o
--      WhatsApp abre com o texto de sempre + "Pedido nº 12" — a conversa
--      continua entre as duas pessoas;
--   4. no painel, a aba Pedidos lista (`pedidos_loja_painel`); o balcão confere
--      os itens e VENDE: Pix, dinheiro ou cartão (`vender_pedido_loja`: a
--      comanda fecha e o estoque baixa, como qualquer venda) ou Crediário
--      (`vender_pedido_no_crediario`: a venda a prazo do 47, de uma vez);
--   5. não fechou: Cancelar.
--
-- ── ⚠ O PREÇO É O DO BANCO ────────────────────────────────────────────────
-- A página manda só quais produtos e quantos. O texto do WhatsApp a cliente
-- pode editar antes de enviar; o pedido gravado, não. E a venda lê o preço do
-- cadastro de novo — quem vende confere, e não confia no que chegou.
--
-- ── ⚠ ISTO NÃO MEXE NO RESTAURANTE ────────────────────────────────────────
-- O modo Pedidos do restaurante (37) tem as tabelas e o andamento dele
-- (entrega, preparo). Este é da loja dos outros tipos: sem entrega, sem
-- andamento — chegou, vendeu ou cancelou.
--
-- ── O ESTOQUE ─────────────────────────────────────────────────────────────
-- Só baixa na venda (a comanda fechada, 26). Pedido que não fecha não segura
-- produto.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) AS TABELAS
-- ---------------------------------------------------------------------------
create table if not exists public.pedidos_loja (
  id               uuid primary key default gen_random_uuid(),
  salao_id         uuid not null references public.saloes(id) on delete cascade,
  numero           int  not null,
  cliente_id       uuid not null references public.clientes(id) on delete cascade,
  perfil_id        uuid references public.perfis(id) on delete set null,
  status           text not null default 'novo' check (status in ('novo', 'vendido', 'cancelado')),
  cupom            text,
  total_estimado   numeric(10,2) not null default 0,
  criado_em        timestamptz not null default now(),
  vendido_em       timestamptz,
  vendido_por      uuid references public.perfis(id) on delete set null,
  comanda_id       uuid references public.comandas(id) on delete set null,
  crediario_id     uuid references public.crediarios(id) on delete set null,
  cancelado_em     timestamptz,
  cancelado_por    uuid references public.perfis(id) on delete set null,
  cancelado_motivo text,
  unique (salao_id, numero)
);
create index if not exists ix_pedido_loja_salao on public.pedidos_loja(salao_id, status, criado_em desc);
create index if not exists ix_pedido_loja_cliente on public.pedidos_loja(cliente_id);

create table if not exists public.pedido_loja_itens (
  id          uuid primary key default gen_random_uuid(),
  pedido_id   uuid not null references public.pedidos_loja(id) on delete cascade,
  produto_id  uuid references public.produtos(id) on delete set null,
  descricao   text not null,
  qtd         numeric(10,2) not null check (qtd > 0),
  preco_unit  numeric(10,2) not null check (preco_unit >= 0)
);
create index if not exists ix_pedido_loja_itens on public.pedido_loja_itens(pedido_id);

-- O balcão e a gestão leem; a cliente lê os dela. Ninguém escreve pela API —
-- só as funções abaixo.
alter table public.pedidos_loja enable row level security;
alter table public.pedido_loja_itens enable row level security;
drop policy if exists pedidos_loja_ler on public.pedidos_loja;
create policy pedidos_loja_ler on public.pedidos_loja for select to authenticated
  using (public.ve_agenda_toda(salao_id) or perfil_id = auth.uid());
drop policy if exists pedido_loja_itens_ler on public.pedido_loja_itens;
create policy pedido_loja_itens_ler on public.pedido_loja_itens for select to authenticated
  using (exists (select 1 from public.pedidos_loja p where p.id = pedido_id
                  and (public.ve_agenda_toda(p.salao_id) or p.perfil_id = auth.uid())));
revoke all on public.pedidos_loja, public.pedido_loja_itens from anon, authenticated;
grant select on public.pedidos_loja, public.pedido_loja_itens to authenticated;

-- ---------------------------------------------------------------------------
-- 2) A CLIENTE FAZ O PEDIDO (a porta do link)
--
-- Só com conta: é o cadastro que diz quem pediu (e o pedido vai para a ficha
-- dela). Sem ficha no restaurante, ela nasce aqui (48). No máximo 5 pedidos
-- esperando por cliente: o resto é a conversa do WhatsApp.
--
-- ⚠ CORRIGIU E MANDOU DE NOVO: o MESMO pedido. A loja sempre deixou a
-- cliente ajustar o carrinho e mandar de novo (o cupom não é gasto outra
-- vez). Com o pedido gravado, mandar de novo com `p_pedido` (o dela, ainda
-- esperando) troca os itens do mesmo número — e não enche o painel de
-- pedidos repetidos. Já vendido ou cancelado pelo restaurante, nasce outro.
-- ---------------------------------------------------------------------------
drop function if exists public.fazer_pedido_loja(uuid, jsonb, text);
create or replace function public.fazer_pedido_loja(p_salao uuid, p_itens jsonb, p_cupom text default null,
                                                    p_pedido uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_eu uuid := auth.uid(); v_cfg jsonb; f jsonb; v_cliente uuid; v_tel text;
  v_id uuid; v_num int; v_total numeric := 0; x record; v_ant public.pedidos_loja%rowtype;
begin
  if v_eu is null then
    raise exception 'Faça seu cadastro (ou entre) para enviar o pedido.' using errcode = 'insufficient_privilege';
  end if;
  select s.cfg into v_cfg from public.saloes s where s.id = p_salao and s.status = 'ativo';
  if not found then
    raise exception 'Este restaurante não está recebendo pedidos agora.' using errcode = 'check_violation';
  end if;
  if lower(btrim(coalesce(v_cfg->>'loja', 'true'))) in ('false', 'f', '0', 'no', 'nao', 'não') then
    raise exception 'Este restaurante não está recebendo pedidos agora.' using errcode = 'check_violation';
  end if;
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'O carrinho está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_itens) > 50 then
    raise exception 'Pedido grande demais: combine com o restaurante pelo WhatsApp.' using errcode = 'check_violation';
  end if;

  -- A ficha dela neste restaurante: a ligada à conta; senão, o cadastro (48).
  select c.id into v_cliente from public.clientes c
   where c.salao_id = p_salao and c.perfil_id = v_eu order by c.criado_em limit 1;
  if v_cliente is null then
    f := public.cadastrar_minha_ficha(p_salao);
    v_cliente := nullif(f->>'ficha', '')::uuid;
    if v_cliente is null and f->>'motivo' = 'telefone_de_outra_ficha' then
      -- O WhatsApp dela já está numa ficha do restaurante: o pedido vai para essa.
      select public.telefone_nacional(p.telefone) into v_tel from public.perfis p where p.id = v_eu;
      select c.id into v_cliente from public.clientes c
       where c.salao_id = p_salao and public.telefone_nacional(c.telefone) = v_tel
       order by c.criado_em limit 1;
    end if;
    if v_cliente is null then
      if f->>'motivo' = 'sem_telefone' then
        raise exception 'Falta o seu WhatsApp no cadastro: complete e envie de novo.' using errcode = 'check_violation';
      end if;
      raise exception 'Não consegui fazer seu cadastro neste restaurante. Fale com ele pelo WhatsApp.'
        using errcode = 'check_violation';
    end if;
  end if;

  -- O pedido que ela já mandou e ainda espera: é ele que muda.
  if p_pedido is not null then
    select * into v_ant from public.pedidos_loja p
     where p.id = p_pedido and p.salao_id = p_salao and p.perfil_id = v_eu for update;
    if v_ant.id is not null and v_ant.status = 'novo' then
      v_id := v_ant.id; v_num := v_ant.numero;
      delete from public.pedido_loja_itens where pedido_id = v_id;
      update public.pedidos_loja
         set cupom = coalesce(nullif(left(btrim(coalesce(p_cupom, '')), 40), ''), cupom)
       where id = v_id;
    end if;
  end if;

  if v_id is null then
    if (select count(*) from public.pedidos_loja p
         where p.salao_id = p_salao and p.cliente_id = v_cliente and p.status = 'novo') >= 5 then
      raise exception 'Você já tem pedidos esperando o restaurante. Aguarde a resposta pelo WhatsApp.'
        using errcode = 'check_violation';
    end if;
    -- O número do pedido, um por restaurante, sem pular nem repetir.
    perform pg_advisory_xact_lock(hashtext('pedido_loja:' || p_salao::text));
    select coalesce(max(p.numero), 0) + 1 into v_num from public.pedidos_loja p where p.salao_id = p_salao;
    insert into public.pedidos_loja (salao_id, numero, cliente_id, perfil_id, cupom)
         values (p_salao, v_num, v_cliente, v_eu, nullif(left(btrim(coalesce(p_cupom, '')), 40), ''))
      returning id into v_id;
  end if;

  -- Os itens: só o que a loja do link mostra, com o preço do cadastro. O
  -- mesmo produto em duas linhas vira uma, com a soma.
  for x in
    select pr.id, pr.nome, pr.preco, sum(greatest(1, least(99, coalesce(nullif(i->>'qtd', '')::numeric, 1))))::numeric as qtd
      from jsonb_array_elements(p_itens) i
      join public.produtos pr on pr.id = nullif(i->>'id', '')::uuid
     where pr.salao_id = p_salao and pr.ativo and pr.venda_online
     group by pr.id, pr.nome, pr.preco
  loop
    insert into public.pedido_loja_itens (pedido_id, produto_id, descricao, qtd, preco_unit)
         values (v_id, x.id, x.nome, least(x.qtd, 99), coalesce(x.preco, 0));
    v_total := v_total + least(x.qtd, 99) * coalesce(x.preco, 0);
  end loop;
  if not exists (select 1 from public.pedido_loja_itens where pedido_id = v_id) then
    raise exception 'Estes produtos não estão mais na loja. Atualize a página.' using errcode = 'check_violation';
  end if;
  update public.pedidos_loja set total_estimado = round(v_total, 2) where id = v_id;
  return jsonb_build_object('ok', true, 'pedido', v_id, 'numero', v_num, 'total', round(v_total, 2),
                            'atualizado', v_id = p_pedido);
end $$;

-- ---------------------------------------------------------------------------
-- 3) O PAINEL: A LISTA
-- Os que esperam, e os vendidos ou cancelados dos últimos 30 dias.
-- ---------------------------------------------------------------------------
create or replace function public.pedidos_loja_painel(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão veem os pedidos.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', p.id, 'numero', p.numero, 'status', p.status, 'criadoEm', p.criado_em,
             'clienteId', p.cliente_id, 'cliente', c.nome, 'telefone', c.telefone,
             'cupom', p.cupom, 'total', p.total_estimado,
             'vendidoEm', p.vendido_em, 'comandaId', p.comanda_id, 'crediarioId', p.crediario_id,
             'canceladoEm', p.cancelado_em, 'motivo', p.cancelado_motivo,
             -- O que foi VENDIDO (a comanda): o total e as formas de pagamento.
             'vendaTotal', (select ct.total from public.comandas_totais ct where ct.id = p.comanda_id),
             'vendaFormas', (select jsonb_agg(distinct pg.forma) from public.pagamentos pg
                              where pg.comanda_id = p.comanda_id),
             'itens', coalesce((select jsonb_agg(jsonb_build_object(
                         'produtoId', i.produto_id, 'descricao', i.descricao,
                         'qtd', i.qtd, 'preco', i.preco_unit) order by i.descricao)
                         from public.pedido_loja_itens i where i.pedido_id = p.id), '[]'::jsonb))
           order by (p.status = 'novo') desc, p.criado_em desc)
      from public.pedidos_loja p
      join public.clientes c on c.id = p.cliente_id
     where p.salao_id = p_salao
       and (p.status = 'novo' or p.criado_em > now() - interval '30 days')), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------------
-- 4) VENDER
--
-- O balcão manda a lista conferida (produtos e quantidades — tirou o que não
-- tem, mudou quantidade). O preço é lido do cadastro aqui. A venda é uma
-- comanda como qualquer outra, montada e fechada de uma vez: entra no
-- faturamento, no caixa aberto e na comissão, e o estoque baixa (15, 17, 26).
-- ---------------------------------------------------------------------------
create or replace function public.pedido_para_vender(p_pedido uuid)
returns public.pedidos_loja language plpgsql security definer set search_path = public as $$
declare p public.pedidos_loja%rowtype;
begin
  select * into p from public.pedidos_loja where id = p_pedido for update;
  if p.id is null then
    raise exception 'Pedido não encontrado.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(p.salao_id) then
    raise exception 'Só o balcão e a gestão vendem.' using errcode = 'insufficient_privilege';
  end if;
  if p.status <> 'novo' then
    raise exception 'Este pedido já foi %.', case when p.status = 'vendido' then 'vendido' else 'cancelado' end
      using errcode = 'check_violation';
  end if;
  return p;
end $$;

create or replace function public.vender_pedido_loja(
  p_pedido uuid, p_itens jsonb, p_forma text, p_desconto numeric default 0, p_profissional uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.pedidos_loja%rowtype; v_com uuid; x jsonb; v_qtd numeric; v_preco numeric; v_desc text; v_total numeric;
begin
  p := public.pedido_para_vender(p_pedido);
  if coalesce(p_forma, '') not in ('pix', 'dinheiro', 'debito', 'credito', 'transferencia') then
    raise exception 'Escolha como ela pagou: Pix, dinheiro, cartão ou transferência.' using errcode = 'check_violation';
  end if;
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Deixe pelo menos um item na venda.' using errcode = 'check_violation';
  end if;
  if p_profissional is not null and not exists (
       select 1 from public.profissionais pr where pr.id = p_profissional and pr.salao_id = p.salao_id) then
    raise exception 'Quem vendeu não é deste restaurante.' using errcode = 'check_violation';
  end if;

  insert into public.comandas (salao_id, cliente_id, status) values (p.salao_id, p.cliente_id, 'aberta')
    returning id into v_com;
  for x in select * from jsonb_array_elements(p_itens) loop
    v_qtd := coalesce(nullif(x->>'qtd', '')::numeric, 1);
    if v_qtd <= 0 or v_qtd > 999 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    select pr.nome, pr.preco into v_desc, v_preco from public.produtos pr
     where pr.id = nullif(x->>'id', '')::uuid and pr.salao_id = p.salao_id;
    if v_desc is null then
      raise exception 'Um dos produtos não é deste restaurante.' using errcode = 'check_violation';
    end if;
    insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit, profissional_id)
         values (v_com, 'produto', nullif(x->>'id', '')::uuid, v_desc, v_qtd, coalesce(v_preco, 0), p_profissional);
  end loop;
  if coalesce(p_desconto, 0) < 0 then
    raise exception 'O desconto não pode ser negativo.' using errcode = 'check_violation';
  end if;
  if coalesce(p_desconto, 0) > 0 then
    update public.comandas set desconto = round(p_desconto, 2) where id = v_com;
  end if;
  select t.total into v_total from public.comandas_totais t where t.id = v_com;
  if coalesce(v_total, 0) > 0 then
    insert into public.pagamentos (comanda_id, forma, valor) values (v_com, p_forma, round(v_total, 2));
  end if;
  update public.comandas set status = 'fechada', fechada_em = now() where id = v_com;

  update public.pedidos_loja
     set status = 'vendido', vendido_em = now(), vendido_por = auth.uid(), comanda_id = v_com
   where id = p.id;
  return jsonb_build_object('ok', true, 'comanda', v_com, 'total', round(coalesce(v_total, 0), 2));
end $$;

/* No crediário: a venda a prazo do 47 (nome completo, WhatsApp e CPF na
   ficha, as parcelas, a entrada), e o pedido vendido — na mesma transação:
   ou os dois, ou nenhum. */
create or replace function public.vender_pedido_no_crediario(
  p_pedido uuid, p_itens jsonb, p_profissional uuid, p_desconto numeric,
  p_entrada numeric, p_forma_entrada text, p_parcelas int, p_primeiro date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.pedidos_loja%rowtype; r jsonb;
begin
  p := public.pedido_para_vender(p_pedido);
  r := public.nova_venda_no_crediario(p.salao_id, p.cliente_id, p_itens, p_profissional,
         p_desconto, p_entrada, p_forma_entrada, p_parcelas, p_primeiro);
  update public.pedidos_loja
     set status = 'vendido', vendido_em = now(), vendido_por = auth.uid(),
         comanda_id = nullif(r->>'comanda', '')::uuid, crediario_id = nullif(r->>'crediario', '')::uuid
   where id = p.id;
  return r || jsonb_build_object('pedido', p.id);
end $$;

-- ---------------------------------------------------------------------------
-- 5) CANCELAR
-- ---------------------------------------------------------------------------
create or replace function public.cancelar_pedido_loja(p_pedido uuid, p_motivo text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.pedidos_loja%rowtype;
begin
  p := public.pedido_para_vender(p_pedido);
  update public.pedidos_loja
     set status = 'cancelado', cancelado_em = now(), cancelado_por = auth.uid(),
         cancelado_motivo = nullif(left(btrim(coalesce(p_motivo, '')), 200), '')
   where id = p.id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- 5b) O RECIBO
--
-- "Nos pedidos preciso ver o que eu vendi, um recibo com todos os itens, e
-- mandar o PDF no WhatsApp ou imprimir." O recibo é o que foi VENDIDO — a
-- comanda, com a lista conferida no balcão —, não o que a cliente pediu:
-- tirou um item que não tinha, ele não aparece. Com o pagamento (as formas,
-- e as parcelas, se foi no crediário) e quem vendeu.
-- ---------------------------------------------------------------------------
create or replace function public.recibo_do_pedido_loja(p_pedido uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare p public.pedidos_loja%rowtype; s public.saloes%rowtype; t record; c record;
begin
  select * into p from public.pedidos_loja where id = p_pedido;
  if p.id is null then
    raise exception 'Pedido não encontrado.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(p.salao_id) then
    raise exception 'Só o balcão e a gestão veem o recibo.' using errcode = 'insufficient_privilege';
  end if;
  if p.status <> 'vendido' or p.comanda_id is null then
    raise exception 'Este pedido ainda não foi vendido.' using errcode = 'check_violation';
  end if;
  select * into s from public.saloes where id = p.salao_id;
  select ct.numero, ct.subtotal, ct.desconto, ct.acrescimo, ct.total, ct.fechada_em into t
    from public.comandas_totais ct where ct.id = p.comanda_id;
  select cl.nome, cl.telefone into c from public.clientes cl where cl.id = p.cliente_id;
  return jsonb_build_object(
    'salao', jsonb_build_object('nome', s.nome,
               'telefone', coalesce(nullif(btrim(coalesce(s.whatsapp, '')), ''), s.telefone),
               'endereco', s.endereco),
    'numero', p.numero, 'comanda', t.numero,
    'vendidoEm', coalesce(p.vendido_em, t.fechada_em),
    'vendidoPor', (select pf.nome from public.perfis pf where pf.id = p.vendido_por),
    'cliente', c.nome, 'telefone', c.telefone,
    'itens', coalesce((select jsonb_agg(jsonb_build_object('descricao', i.descricao, 'qtd', i.qtd,
                 'preco', i.preco_unit, 'total', round(i.qtd * i.preco_unit, 2)) order by i.descricao)
                 from public.comanda_itens i where i.comanda_id = p.comanda_id), '[]'::jsonb),
    'subtotal', t.subtotal, 'desconto', t.desconto, 'acrescimo', t.acrescimo, 'total', t.total,
    'pagamentos', coalesce((select jsonb_agg(jsonb_build_object('forma', pg.forma, 'valor', pg.valor)
                 order by (pg.forma = 'crediario'), pg.recebido_em)
                 from public.pagamentos pg where pg.comanda_id = p.comanda_id), '[]'::jsonb),
    'parcelas', coalesce((select jsonb_agg(jsonb_build_object('numero', pa.numero, 'valor', pa.valor,
                 'venceEm', pa.vence_em) order by pa.numero)
                 from public.crediario_parcelas pa where pa.crediario_id = p.crediario_id), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------------
-- 6) QUEM CHAMA
-- ---------------------------------------------------------------------------
revoke all on function public.fazer_pedido_loja(uuid, jsonb, text, uuid) from public, anon;
grant execute on function public.fazer_pedido_loja(uuid, jsonb, text, uuid) to authenticated;
revoke all on function public.pedidos_loja_painel(uuid) from public, anon;
grant execute on function public.pedidos_loja_painel(uuid) to authenticated;
revoke all on function public.pedido_para_vender(uuid) from public, anon, authenticated;
revoke all on function public.vender_pedido_loja(uuid, jsonb, text, numeric, uuid) from public, anon;
grant execute on function public.vender_pedido_loja(uuid, jsonb, text, numeric, uuid) to authenticated;
revoke all on function public.vender_pedido_no_crediario(uuid, jsonb, uuid, numeric, numeric, text, int, date) from public, anon;
grant execute on function public.vender_pedido_no_crediario(uuid, jsonb, uuid, numeric, numeric, text, int, date) to authenticated;
revoke all on function public.cancelar_pedido_loja(uuid, text) from public, anon;
grant execute on function public.cancelar_pedido_loja(uuid, text) to authenticated;
revoke all on function public.recibo_do_pedido_loja(uuid) from public, anon;
grant execute on function public.recibo_do_pedido_loja(uuid) to authenticated;

-- ###########################################################################
-- ## 54_sino.sql
-- ###########################################################################

-- ===========================================================================
-- 54_sino.sql — o sino do painel
--
-- O pedido: "dentro do painel do dono do restaurante, um ícone de sino para as
-- notificações do sistema". Cada aviso morava num canto: o pedido novo na
-- aba Pedidos, o horário esperando na agenda, a parcela atrasada no
-- Crediário, o fim do teste numa faixa. O sino junta o que PEDE AÇÃO, com
-- o número, e cada item leva à tela onde se resolve.
--
-- ── O QUE ENTRA ───────────────────────────────────────────────────────────
-- Só coisa de verdade, contada aqui, na hora. Nada é gravado para o sino: o
-- item some sozinho quando o motivo some (o horário foi confirmado, a
-- parcela foi paga). Não há "marcar como lido" nesses — lido é resolvido.
--
--   a_confirmar   horários esperando o "sim" do restaurante (sem os de pacote a
--                 receber, que esperam o pagamento, não uma resposta);
--   sinal         horários esperando o restaurante conferir o Pix do sinal;
--   pedidos_loja  pedidos da loja novos (53);
--   pedidos       pedidos do restaurante recebidos e ainda não aceitos (37);
--   parcelas      parcelas do crediário vencidas e não pagas (47);
--   mensagens     mensagens do WhatsApp que falharam nos últimos 7 dias;
--   franquia      80% ou mais das mensagens do mês usadas;
--   assinatura    teste no fim, assinatura vencendo (no Pix) ou vencida,
--                 pagamento pendente;
--   conta_excluida  clientes que excluíram a conta do link (56), até o balcão
--                 ver o aviso.
--
-- E os AVISOS DO PEDIHUB: o que a plataforma escreve no admin (novidade,
-- manutenção, recado) aparece no sino de todos os restaurantes até a pessoa
-- marcar como lido.
--
-- ── QUEM VÊ O QUÊ ─────────────────────────────────────────────────────────
-- A mesma régua das telas, decidida AQUI e não na tela:
--   · quem atende vê só os próprios horários a confirmar;
--   · o balcão (recepção e gestão) vê a agenda toda, o sinal, os pedidos da
--     loja e as parcelas — as telas dessas coisas pedem `ve_agenda_toda`;
--   · mensagens, franquia e assinatura são da gestão (`e_gestor`);
--   · o aviso da plataforma vai para a gestão ou para a equipe toda,
--     conforme quem escreveu escolheu.
-- ===========================================================================

create table if not exists public.avisos_plataforma (
  id            uuid primary key default gen_random_uuid(),
  titulo        text not null check (length(btrim(titulo)) between 3 and 120),
  texto         text not null check (length(btrim(texto)) between 3 and 2000),
  -- 'gestao': dono e gerente; 'equipe': todo mundo que entra no painel.
  para          text not null default 'gestao' check (para in ('gestao', 'equipe')),
  publicado_em  timestamptz not null default now(),
  -- Some depois deste dia, no relógio de Brasília (manutenção marcada,
  -- promoção com prazo).
  ate           date,
  arquivado_em  timestamptz,
  criado_por    uuid references public.perfis(id) on delete set null
);
create index if not exists ix_avisos_plataforma_vivos
  on public.avisos_plataforma(publicado_em desc) where arquivado_em is null;
/* PARA UM RESTAURANTE SÓ ("como envio somente para um usuário?"): com o restaurante
   escolhido, o aviso aparece só no sino dele — a prorrogação da cortesia de
   um dono, um recado para uma casa. Vazio: para todos os restaurantes. */
alter table public.avisos_plataforma
  add column if not exists salao_id uuid references public.saloes(id) on delete cascade;

create table if not exists public.avisos_lidos (
  aviso_id   uuid not null references public.avisos_plataforma(id) on delete cascade,
  perfil_id  uuid not null references public.perfis(id) on delete cascade,
  lido_em    timestamptz not null default now(),
  primary key (aviso_id, perfil_id)
);

-- Ninguém lê nem escreve direto: só pelas funções abaixo.
alter table public.avisos_plataforma enable row level security;
alter table public.avisos_lidos enable row level security;
revoke all on public.avisos_plataforma from public, anon, authenticated;
revoke all on public.avisos_lidos from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- O sino: os itens (contados agora) e os avisos não lidos.
-- ---------------------------------------------------------------------------
create or replace function public.sino_do_painel(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_toda boolean; v_gestor boolean; v_prof uuid; v_hoje date; v_fuso text;
  v_itens jsonb := '[]'::jsonb; v_avisos jsonb; n int; v_valor numeric;
  v_uso int; v_teto int; s record; v_cfg jsonb; v_nomes text[]; v_hor int; v_pac int;
begin
  if auth.uid() is null or p_salao is null or not public.e_equipe(p_salao) then
    raise exception 'Só a equipe do restaurante vê os avisos.' using errcode = 'insufficient_privilege';
  end if;
  v_toda   := public.ve_agenda_toda(p_salao);
  v_gestor := public.e_gestor(p_salao);
  v_prof   := public.meu_profissional_id(p_salao);
  v_hoje   := public.hoje_no_salao(p_salao);
  select coalesce(sa.fuso, 'America/Sao_Paulo'), coalesce(sa.cfg, '{}'::jsonb) into v_fuso, v_cfg
    from public.saloes sa where sa.id = p_salao;

  -- Horários a confirmar. Para o balcão, os do sinal ficam no item deles.
  select count(*) into n
    from public.agendamentos ag
   where ag.salao_id = p_salao and ag.status = 'pendente' and ag.arquivado_em is null
     and (ag.inicio at time zone v_fuso)::date >= v_hoje
     and (v_toda or (v_prof is not null and ag.profissional_id = v_prof))
     and not (v_toda and coalesce(ag.sinal_exigido, 0) > 0
              and coalesce(ag.sinal_pago, 0) < ag.sinal_exigido)
     and not exists (select 1 from public.pacote_clientes pc
                      where pc.id = ag.pacote_cliente_id and coalesce(pc.valor, 0) > 0
                        and pc.pago_em is null and pc.cancelado_em is null);
  if n > 0 then
    v_itens := v_itens || jsonb_build_object('tipo', 'a_confirmar', 'qtd', n);
  end if;

  if v_toda then
    -- O sinal por Pix esperando o restaurante conferir (o prazo ainda não venceu:
    -- vencido, o agendador libera o horário sozinho).
    select count(*) into n
      from public.agendamentos ag
     where ag.salao_id = p_salao and ag.status = 'pendente' and ag.arquivado_em is null
       and coalesce(ag.sinal_exigido, 0) > 0 and coalesce(ag.sinal_pago, 0) < ag.sinal_exigido
       and (ag.sinal_ate is null or ag.sinal_ate >= now())
       and (ag.inicio at time zone v_fuso)::date >= v_hoje;
    if n > 0 then
      v_itens := v_itens || jsonb_build_object('tipo', 'sinal', 'qtd', n);
    end if;

    -- Pedidos da loja esperando a venda — só com a loja ligada em Meu
    -- negócio (Produtos à venda: Sim), a mesma chave da aba Pedidos.
    select count(*) into n from public.pedidos_loja pl
     where pl.salao_id = p_salao and pl.status = 'novo'
       and lower(btrim(coalesce(v_cfg->>'loja', 'true'))) not in ('false', 'f', '0', 'no', 'nao', 'não');
    if n > 0 then
      v_itens := v_itens || jsonb_build_object('tipo', 'pedidos_loja', 'qtd', n);
    end if;

    -- Parcelas vencidas do crediário, com o que falta receber delas.
    select count(*), coalesce(round(sum(x.saldo), 2), 0) into n, v_valor
      from (select public.saldo_da_parcela(pa.id) as saldo
              from public.crediario_parcelas pa
              join public.crediarios cr on cr.id = pa.crediario_id
             where pa.salao_id = p_salao and cr.desfeito_em is null
               and pa.vence_em < v_hoje) x
     where x.saldo > 0;
    if n > 0 then
      v_itens := v_itens || jsonb_build_object('tipo', 'parcelas', 'qtd', n, 'valor', v_valor);
    end if;

    -- Clientes que excluíram a conta do link (56) e o balcão ainda não viu:
    -- quem, e quantas ainda têm horário marcado ou pacote ativo.
    select count(*), (array_agg(c.nome order by c.conta_excluida_em desc))[1:3],
           count(*) filter (where exists (select 1 from public.agendamentos a
                                           where a.cliente_id = c.id and a.arquivado_em is null
                                             and a.status in ('pendente', 'confirmado') and a.inicio > now())),
           count(*) filter (where exists (select 1 from public.pacote_clientes pc
                                           where pc.cliente_id = c.id and pc.cancelado_em is null
                                             and pc.vence_em >= v_hoje))
      into n, v_nomes, v_hor, v_pac
      from public.clientes c
     where c.salao_id = p_salao and c.conta_excluida_em is not null
       and c.conta_excluida_vista_em is null
       and c.conta_excluida_em > now() - interval '30 days';
    if n > 0 then
      v_itens := v_itens || jsonb_build_object('tipo', 'conta_excluida', 'qtd', n,
        'nomes', to_jsonb(coalesce(v_nomes, '{}'::text[])), 'comHorario', v_hor, 'comPacote', v_pac);
    end if;
  end if;

  -- Pedidos do restaurante recebidos e ainda não aceitos (a equipe toda vê).
  select count(*) into n from public.pedidos pe
   where pe.salao_id = p_salao and pe.status = 'recebido';
  if n > 0 then
    v_itens := v_itens || jsonb_build_object('tipo', 'pedidos', 'qtd', n);
  end if;

  if v_gestor then
    -- Mensagens que falharam na última semana.
    select count(*) into n from public.notificacoes nt
     where nt.salao_id = p_salao and nt.status = 'falhou'
       and nt.criado_em >= now() - interval '7 days';
    if n > 0 then
      v_itens := v_itens || jsonb_build_object('tipo', 'mensagens', 'qtd', n);
    end if;

    -- A franquia de mensagens do mês (sem teto, ou teto zero: nada a dizer).
    v_teto := public.teto_mensagens(p_salao);
    if coalesce(v_teto, 0) > 0 then
      v_uso := public.mensagens_no_mes(p_salao);
      if v_uso >= ceil(v_teto * 0.8) then
        v_itens := v_itens || jsonb_build_object('tipo', 'franquia', 'qtd', 1,
          'usado', v_uso, 'teto', v_teto, 'pct', least(round(v_uso * 100.0 / v_teto), 100));
      end if;
    end if;

    -- A assinatura. No cartão a renovação é automática: vencer não é aviso.
    select a.status, a.trial_ate, a.vence_em, a.mp_preapproval into s
      from public.assinaturas a where a.salao_id = p_salao;
    if s.status = 'inadimplente' then
      v_itens := v_itens || jsonb_build_object('tipo', 'assinatura', 'qtd', 1, 'situacao', 'inadimplente');
    elsif s.status = 'trial' and s.trial_ate between v_hoje and v_hoje + 3 then
      v_itens := v_itens || jsonb_build_object('tipo', 'assinatura', 'qtd', 1, 'situacao', 'teste',
        'dias', s.trial_ate - v_hoje);
    elsif s.status = 'ativa' and s.vence_em is not null and s.mp_preapproval is null
          and s.vence_em between v_hoje and v_hoje + 5 then
      v_itens := v_itens || jsonb_build_object('tipo', 'assinatura', 'qtd', 1, 'situacao', 'vence',
        'dias', s.vence_em - v_hoje);
    elsif s.status = 'ativa' and s.vence_em is not null
          and s.vence_em < v_hoje and s.vence_em >= v_hoje - 30 then
      v_itens := v_itens || jsonb_build_object('tipo', 'assinatura', 'qtd', 1, 'situacao', 'venceu',
        'dias', v_hoje - s.vence_em);
    end if;
  end if;

  -- Os avisos do PediHub que esta pessoa ainda não leu.
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'titulo', x.titulo, 'texto', x.texto,
           'publicadoEm', x.publicado_em) order by x.publicado_em desc), '[]'::jsonb)
    into v_avisos
    from (select ap.* from public.avisos_plataforma ap
           where ap.arquivado_em is null
             and (ap.ate is null or ap.ate >= (now() at time zone 'America/Sao_Paulo')::date)
             and (ap.para = 'equipe' or v_gestor)
             and (ap.salao_id is null or ap.salao_id = p_salao)
             and not exists (select 1 from public.avisos_lidos al
                              where al.aviso_id = ap.id and al.perfil_id = auth.uid())
           order by ap.publicado_em desc limit 10) x;

  return jsonb_build_object('itens', v_itens, 'avisos', v_avisos);
end $$;

revoke all on function public.sino_do_painel(uuid) from public, anon;
grant execute on function public.sino_do_painel(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- "Marcar como lido": o aviso sai do sino desta pessoa (dos outros, não).
-- ---------------------------------------------------------------------------
create or replace function public.marcar_aviso_lido(p_aviso uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then
    raise exception 'Entre de novo para marcar o aviso.' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from public.avisos_plataforma ap where ap.id = p_aviso) then
    raise exception 'Este aviso não existe mais.' using errcode = 'check_violation';
  end if;
  insert into public.avisos_lidos (aviso_id, perfil_id) values (p_aviso, auth.uid())
  on conflict (aviso_id, perfil_id) do nothing;
  return jsonb_build_object('ok', true);
end $$;

revoke all on function public.marcar_aviso_lido(uuid) from public, anon;
grant execute on function public.marcar_aviso_lido(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- O admin: publicar, listar e arquivar os avisos. Só a plataforma.
-- ---------------------------------------------------------------------------
-- A versão de antes, sem o restaurante: sai, para não ficarem duas.
drop function if exists public.publicar_aviso_plataforma(text, text, text, date);
create or replace function public.publicar_aviso_plataforma(
  p_titulo text, p_texto text, p_para text default 'gestao', p_ate date default null,
  p_salao uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_titulo text := btrim(coalesce(p_titulo, '')); v_texto text := btrim(coalesce(p_texto, ''));
begin
  if not public.is_super() then
    raise exception 'Só a plataforma publica avisos para os restaurantes.' using errcode = 'insufficient_privilege';
  end if;
  if length(v_titulo) < 3 or length(v_titulo) > 120 then
    raise exception 'O título precisa ter de 3 a 120 letras.' using errcode = 'check_violation';
  end if;
  if length(v_texto) < 3 or length(v_texto) > 2000 then
    raise exception 'O texto precisa ter de 3 a 2.000 letras.' using errcode = 'check_violation';
  end if;
  if coalesce(p_para, 'gestao') not in ('gestao', 'equipe') then
    raise exception 'Escolha para quem é o aviso.' using errcode = 'check_violation';
  end if;
  if p_ate is not null and p_ate < (now() at time zone 'America/Sao_Paulo')::date then
    raise exception 'A data de saída já passou.' using errcode = 'check_violation';
  end if;
  if p_salao is not null and not exists (select 1 from public.saloes s where s.id = p_salao) then
    raise exception 'Não achei esse restaurante.' using errcode = 'check_violation';
  end if;
  insert into public.avisos_plataforma (titulo, texto, para, ate, criado_por, salao_id)
       values (v_titulo, v_texto, coalesce(p_para, 'gestao'), p_ate, auth.uid(), p_salao)
    returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.arquivar_aviso_plataforma(p_aviso uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma tira avisos do ar.' using errcode = 'insufficient_privilege';
  end if;
  update public.avisos_plataforma set arquivado_em = now()
   where id = p_aviso and arquivado_em is null;
  return jsonb_build_object('ok', found);
end $$;

create or replace function public.avisos_plataforma_admin()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê os avisos publicados.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', ap.id, 'titulo', ap.titulo, 'texto', ap.texto,
           'para', ap.para, 'publicadoEm', ap.publicado_em, 'ate', ap.ate,
           'salaoId', ap.salao_id, 'salao', (select s.nome from public.saloes s where s.id = ap.salao_id),
           'noAr', ap.arquivado_em is null
                    and (ap.ate is null or ap.ate >= (now() at time zone 'America/Sao_Paulo')::date),
           'lidos', (select count(*) from public.avisos_lidos al where al.aviso_id = ap.id))
           order by ap.publicado_em desc)
      from (select * from public.avisos_plataforma order by publicado_em desc limit 30) ap), '[]'::jsonb);
end $$;

revoke all on function public.publicar_aviso_plataforma(text, text, text, date, uuid) from public, anon;
revoke all on function public.arquivar_aviso_plataforma(uuid) from public, anon;
revoke all on function public.avisos_plataforma_admin() from public, anon;
grant execute on function public.publicar_aviso_plataforma(text, text, text, date, uuid) to authenticated;
grant execute on function public.arquivar_aviso_plataforma(uuid) to authenticated;
grant execute on function public.avisos_plataforma_admin() to authenticated;

-- ###########################################################################
-- ## 55_relatorio_vendas.sql
-- ###########################################################################

-- ===========================================================================
-- 55_relatorio_vendas.sql — a loja e os pacotes no Relatórios
--
-- O pedido: "acrescentar tudo que fizemos de ontem pra hoje; no relatório,
-- deixar bem organizado de forma que todos entendam". O Relatórios já tinha
-- o faturamento, a comissão, as formas de pagamento, o crediário, o que mais
-- saiu, as clientes e a agenda. Faltavam as vendas que nasceram depois:
--
--   · a LOJA PELO LINK (53): quantos pedidos chegaram, quantos viraram venda
--     (e quantos no crediário), quantos foram cancelados, quanto rendeu e o
--     que mais saiu por ela;
--   · os PACOTES (27, 43): quantos foram vendidos e por quanto, quanto foi
--     recebido e quanto está a receber, e as sessões feitas e as faltas (que
--     gastam a sessão, 27).
--
-- Uma função à parte do `relatorio()` (12), e não mais um pedaço dele: o
-- relatório de sempre continua igual, e banco sem este arquivo só não mostra
-- os dois blocos novos. As mesmas regras: só a gestão, o mesmo recurso do
-- plano, o dia do restaurante.
--
-- ⚠ O VALOR DA LOJA E O DOS PACOTES JÁ ESTÃO NO FATURAMENTO. A venda da loja
-- é uma comanda fechada; o pacote, a comanda do pagamento. Aqui é o detalhe
-- de onde veio parte do dinheiro — não um dinheiro a mais. A tela diz isso.
-- ===========================================================================

create or replace function public.relatorio_vendas(p_salao uuid, p_de date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_fuso text; v_ini timestamptz; v_fim timestamptz;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  perform public.exigir_recurso(p_salao, 'relatorios', 'O relatório');
  if p_de is null or p_ate is null or p_ate < p_de then
    raise exception 'Confira as datas do período.' using errcode = 'check_violation';
  end if;
  select coalesce(s.fuso, 'America/Sao_Paulo') into v_fuso from public.saloes s where s.id = p_salao;
  v_ini := (p_de::timestamp) at time zone v_fuso;
  v_fim := ((p_ate + 1)::timestamp) at time zone v_fuso;   -- fim exclusivo

  return jsonb_build_object(
    -- ── A LOJA PELO LINK ──────────────────────────────────────────────────
    -- Chegou conta pela data do pedido; vendido, pela data da venda;
    -- cancelado, pela do cancelamento. "Esperando" é agora, não do período.
    'loja', jsonb_build_object(
      'recebidos', (select count(*) from public.pedidos_loja pl
                     where pl.salao_id = p_salao and pl.criado_em >= v_ini and pl.criado_em < v_fim),
      'vendidos', (select count(*) from public.pedidos_loja pl
                    where pl.salao_id = p_salao and pl.status = 'vendido'
                      and pl.vendido_em >= v_ini and pl.vendido_em < v_fim),
      'noCrediario', (select count(*) from public.pedidos_loja pl
                       where pl.salao_id = p_salao and pl.status = 'vendido' and pl.crediario_id is not null
                         and pl.vendido_em >= v_ini and pl.vendido_em < v_fim),
      'cancelados', (select count(*) from public.pedidos_loja pl
                      where pl.salao_id = p_salao and pl.status = 'cancelado'
                        and pl.cancelado_em >= v_ini and pl.cancelado_em < v_fim),
      'esperando', (select count(*) from public.pedidos_loja pl
                     where pl.salao_id = p_salao and pl.status = 'novo'),
      'valor', coalesce((select round(sum(ct.total), 2) from public.pedidos_loja pl
                          join public.comandas_totais ct on ct.id = pl.comanda_id
                         where pl.salao_id = p_salao and pl.status = 'vendido'
                           and pl.vendido_em >= v_ini and pl.vendido_em < v_fim), 0),
      'produtos', coalesce((select jsonb_agg(jsonb_build_object('nome', y.nome, 'qtd', y.qtd, 'valor', y.valor)
                                    order by y.valor desc)
                              from (select i.descricao as nome, round(sum(i.qtd), 2) as qtd,
                                           round(sum(i.qtd * i.preco_unit), 2) as valor
                                      from public.comanda_itens i
                                      join public.pedidos_loja pl on pl.comanda_id = i.comanda_id
                                     where pl.salao_id = p_salao and pl.status = 'vendido'
                                       and pl.vendido_em >= v_ini and pl.vendido_em < v_fim
                                     group by i.descricao
                                     order by 3 desc limit 8) y), '[]'::jsonb)),

    -- ── OS PACOTES ────────────────────────────────────────────────────────
    -- Vendido conta pela data da venda (o vínculo da cliente com o pacote);
    -- recebido, pela do pagamento. "A receber" é agora. As sessões e as
    -- faltas, pelo dia do atendimento — a falta gasta a sessão (27).
    'pacotes', jsonb_build_object(
      'vendidos', (select count(*) from public.pacote_clientes pc
                     join public.pacotes p on p.id = pc.pacote_id
                    where p.salao_id = p_salao and pc.cancelado_em is null
                      and pc.criado_em >= v_ini and pc.criado_em < v_fim),
      'valorVendido', coalesce((select round(sum(coalesce(pc.valor, p.preco)), 2)
                                  from public.pacote_clientes pc
                                  join public.pacotes p on p.id = pc.pacote_id
                                 where p.salao_id = p_salao and pc.cancelado_em is null
                                   and pc.criado_em >= v_ini and pc.criado_em < v_fim), 0),
      'recebido', coalesce((select round(sum(pc.valor), 2)
                              from public.pacote_clientes pc
                              join public.pacotes p on p.id = pc.pacote_id
                             where p.salao_id = p_salao and pc.pago_em >= v_ini and pc.pago_em < v_fim), 0),
      'aReceber', coalesce((select round(sum(pc.valor), 2)
                              from public.pacote_clientes pc
                              join public.pacotes p on p.id = pc.pacote_id
                             where p.salao_id = p_salao and coalesce(pc.valor, 0) > 0
                               and pc.pago_em is null and pc.cancelado_em is null), 0),
      'sessoesFeitas', (select count(*) from public.agendamentos a
                         where a.salao_id = p_salao and a.pacote_cliente_id is not null
                           and a.status = 'concluido' and a.arquivado_em is null
                           and a.inicio >= v_ini and a.inicio < v_fim),
      'faltas', (select count(*) from public.agendamentos a
                  where a.salao_id = p_salao and a.pacote_cliente_id is not null
                    and a.status = 'faltou' and a.arquivado_em is null
                    and a.inicio >= v_ini and a.inicio < v_fim),
      'porPacote', coalesce((select jsonb_agg(jsonb_build_object('nome', z.nome, 'vendidos', z.n, 'valor', z.valor)
                                     order by z.valor desc, z.nome)
                               from (select p.nome, count(*) as n, round(sum(coalesce(pc.valor, p.preco)), 2) as valor
                                       from public.pacote_clientes pc
                                       join public.pacotes p on p.id = pc.pacote_id
                                      where p.salao_id = p_salao and pc.cancelado_em is null
                                        and pc.criado_em >= v_ini and pc.criado_em < v_fim
                                      group by p.nome) z), '[]'::jsonb))
  );
end $$;

revoke all on function public.relatorio_vendas(uuid, date, date) from public, anon;
grant execute on function public.relatorio_vendas(uuid, date, date) to authenticated;

-- ###########################################################################
-- ## 56_conta_excluida.sql
-- ###########################################################################

-- ===========================================================================
-- 56_conta_excluida.sql — a cliente excluiu a conta: o restaurante fica sabendo
--
-- O pedido: "e quando algum cliente excluir a conta dele, o que aparece pro
-- dono do restaurante?" Não aparecia nada. A exclusão (36) tira só o login dela: a
-- ficha é do RESTAURANTE e continua em Clientes (`clientes.perfil_id` vira nulo),
-- com os horários marcados — e os lembretes, que vão para o WhatsApp da
-- ficha. O dono não tinha como saber que ela não entra mais pelo link.
--
-- Agora a ficha guarda QUANDO a conta sumiu (`conta_excluida_em`), Clientes
-- mostra "excluiu a conta do link em 04/11", e o sino avisa o balcão — com
-- quantas ainda têm horário marcado ou pacote ativo, que é o que pede uma
-- ligação. Visto o aviso, ele sai do sino (`conta_excluida_vista_em`); a
-- marca na ficha fica.
--
-- ── COMO O BANCO SABE ─────────────────────────────────────────────────────
-- Pelo próprio caminho da exclusão: apagar a conta (auth.users) apaga o
-- perfil, e a chave `clientes.perfil_id ... on delete set null` desliga a
-- ficha. O gatilho abaixo vê esse desligamento e confere que o perfil não
-- existe mais — então foi a CONTA que sumiu (pelo botão Excluir conta ou
-- pelo painel do Supabase), e não outra coisa desligando a ficha. Se ela
-- voltar e criar conta de novo com o mesmo WhatsApp, a ficha é religada e a
-- marca sai.
-- ===========================================================================

alter table public.clientes add column if not exists conta_excluida_em timestamptz;
alter table public.clientes add column if not exists conta_excluida_vista_em timestamptz;

create or replace function public.tg_cliente_conta_excluida()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.perfil_id is not null and new.perfil_id is null
     and not exists (select 1 from public.perfis p where p.id = old.perfil_id) then
    new.conta_excluida_em := now();
    new.conta_excluida_vista_em := null;
  elsif new.perfil_id is not null and old.perfil_id is null then
    -- Voltou: criou conta de novo e a ficha foi religada.
    new.conta_excluida_em := null;
    new.conta_excluida_vista_em := null;
  end if;
  return new;
end $$;
revoke all on function public.tg_cliente_conta_excluida() from public, anon, authenticated;
drop trigger if exists tg_cliente_conta_excluida on public.clientes;
create trigger tg_cliente_conta_excluida
  before update of perfil_id on public.clientes
  for each row execute function public.tg_cliente_conta_excluida();

-- O balcão viu o aviso do sino: sai de lá (a marca na ficha fica).
create or replace function public.ver_contas_excluidas(p_salao uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão veem este aviso.' using errcode = 'insufficient_privilege';
  end if;
  update public.clientes set conta_excluida_vista_em = now()
   where salao_id = p_salao and conta_excluida_em is not null and conta_excluida_vista_em is null;
  get diagnostics n = row_count;
  return jsonb_build_object('ok', true, 'vistas', n);
end $$;

revoke all on function public.ver_contas_excluidas(uuid) from public, anon;
grant execute on function public.ver_contas_excluidas(uuid) to authenticated;

-- ###########################################################################
-- ## 57_plano_fechado.sql
-- ###########################################################################

-- ===========================================================================
-- 57_plano_fechado.sql — a consulta do plano deixa de ser pública
--
-- ── O QUE ESTAVA ABERTO ───────────────────────────────────────────────────
-- `plano_efetivo(salao)` respondia a QUALQUER UM, sem login, qual plano um
-- restaurante paga. O id do restaurante não é segredo: sai da própria vitrine pública.
-- Então bastava abrir o link de um concorrente e perguntar ao banco:
--
--     plano_efetivo(id)            → 'gratuito', 'basico', 'salao'...
--     recurso_bool(id, 'caixa')    → tem ou não tem o módulo
--     recurso_num(id, 'mensagens_mes'), limite_profissionais(id)
--
-- E, com uma conta qualquer (criar conta é grátis): `mensagens_no_mes(id)`,
-- quantas mensagens o restaurante mandou este mês; `pode_enviar(id)`, se ele já
-- bateu na franquia; `teto_mensagens(id)` e `usa_comanda(id)`.
--
-- Nada disso vazava cliente, agenda ou dinheiro — é "que plano o vizinho
-- assina e quanto ele usa". Mas é informação comercial do restaurante, e ninguém
-- de fora tem por que saber.
--
-- ── POR QUE ESTAVAM ABERTAS ───────────────────────────────────────────────
-- O portas.test.sql as justificava assim: "usada em policy e nos limites".
-- Era verdade no começo do projeto e deixou de ser: hoje nenhuma policy as
-- cita, e TODO caminho que chega nelas passa antes por uma função ou por um
-- gatilho `security definer` — que roda como o dono do banco, não como quem
-- chamou. Conferido no próprio banco (pg_proc, pg_policies, pg_views) antes
-- de fechar, e pela bateria inteira depois.
--
-- As três que não são `security definer` (`exigir_recurso`, `teto_mensagens`
-- e `usa_comanda`) só são chamadas de dentro de quem é. E nenhuma tela chama
-- nenhuma delas: o painel lê o plano pelo `plano_do_salao()`, pelo
-- `uso_do_plano()` e pela vista `minha_assinatura`, que conferem quem pede.
--
-- ── A QUE FICA ABERTA, E POR QUÊ ──────────────────────────────────────────
-- `profissional_na_cota(prof)` continua: a vista pública
-- `profissionais_publicos` a usa no filtro, e função dentro de vista roda
-- com a permissão de QUEM CONSULTA (só as tabelas é que usam a do dono).
-- Fechá-la apagaria a equipe inteira do link. E ela não conta nada que o
-- link já não mostre: quem está na cota é exatamente quem aparece lá.
--
-- ── POR NOME, E NÃO POR ASSINATURA ────────────────────────────────────────
-- O laço fecha TODA função com estes nomes, com os argumentos que tiver. Um
-- banco que veio sendo atualizado pode guardar uma versão antiga com outra
-- assinatura, e um `revoke` escrito para a assinatura de hoje a deixaria
-- aberta sem ninguém notar.
--
-- O `grant ... to service_role` vem junto de propósito: no Supabase o
-- `service_role` (o worker de mensagens) recebe o direito por padrão, mas
-- num banco em que ele só herdava do `public` o revoke o deixaria de fora.
-- ===========================================================================

do $$
declare r record;
begin
  for r in
    select p.oid::regprocedure as funcao
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname in ('plano_efetivo', 'limite_profissionais',
                         'recurso_num', 'recurso_bool', 'exigir_recurso',
                         'teto_mensagens', 'usa_comanda',
                         'mensagens_no_mes', 'pode_enviar')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', r.funcao);
    execute format('grant execute on function %s to service_role', r.funcao);
  end loop;
end $$;

-- ###########################################################################
-- ## 58_fuso.sql
-- ###########################################################################

-- ===========================================================================
-- 58_fuso.sql — o fuso horário do restaurante: escolher, e trocar sem mexer em
--               nenhum horário marcado
--
-- ── O QUE FALTAVA ─────────────────────────────────────────────────────────
-- `saloes.fuso` existe desde o primeiro dia e TUDO o respeita: o link da
-- cliente, a agenda, os lembretes, os relatórios, o "hoje" do caixa. Só que
-- não havia onde escolher. Todo restaurante nascia em 'America/Sao_Paulo' e ficava
-- lá — inclusive os de Manaus, Cuiabá, Campo Grande, Porto Velho, Boa Vista
-- e Rio Branco, que vivem uma ou duas horas atrás de Brasília.
--
-- Para esse restaurante a agenda PARECE certa: ele escreve 14:00, a tela mostra
-- 14:00, a cliente marca 14:00. O que erra é o relógio por baixo. O sistema
-- acha que agora é uma hora mais tarde do que é ali, então:
--   · o lembrete de "2 horas antes" sai 3 horas antes;
--   · o link para de oferecer o horário das 14:00 às 13:00 (acha que passou);
--   · o "hoje" vira à 23h, e o caixa do fim da noite cai no dia seguinte;
--   · o resumo das 8h chega às 7h.
--
-- ── O QUE ESTE ARQUIVO FAZ ────────────────────────────────────────────────
--   1. valida o fuso (nome que o Postgres E o navegador conhecem);
--   2. ao trocar, MOVE os instantes guardados para que cada horário continue
--      no MESMO horário de parede: quem marcou às 14:00 continua às 14:00;
--   3. guarda o histórico da troca;
--   4. trava a agenda do restaurante por 90 segundos depois da troca, para aparelho
--      com a tela aberta no relógio antigo não marcar com uma hora de erro;
--   5. dá ao painel a função `mudar_fuso()`.
--
-- ── POR QUE MOVER, E NÃO SÓ TROCAR O NOME ─────────────────────────────────
-- O banco guarda INSTANTES (timestamptz). "14:00 em São Paulo" e "14:00 em
-- Manaus" são instantes diferentes, com uma hora entre eles. Trocar só o
-- texto do fuso faria toda a agenda — passada e futura — aparecer uma hora
-- mais cedo: a cliente das 14:00 viraria cliente das 13:00, e chegaria com o
-- restaurante já tendo desistido dela. É o pior defeito possível numa agenda.
--
-- Então a regra é uma só, e vale para todo caminho (o painel, o cadastro, o
-- suporte no SQL Editor, uma chamada direta na API): o fuso mudou, os
-- horários de parede NÃO mudam. Quem garante é um gatilho em `saloes`, e não
-- uma função que alguém pode esquecer de chamar.
--
-- O QUE É MOVIDO — o que foi ESCRITO como hora de parede:
--   · agendamentos.inicio/fim (todos: o histórico também tem que continuar
--     dizendo 14:00, senão o relatório do mês passado muda de dia);
--   · bloqueios.inicio/fim;
--   · notificacoes.quando das que ainda vão sair (o lembrete acompanha o
--     horário dele);
--   · campanhas.agendada_para das que ainda não começaram.
-- O QUE NÃO É — o que foi CARIMBADO com o relógio de verdade (criado_em,
-- pagamento recebido, comanda fechada, mensagem enviada): esses instantes
-- estão certos, e passam a aparecer na hora certa da cidade.
--
-- ── POR QUE OS GATILHOS DA AGENDA SÃO DESLIGADOS DURANTE A MUDANÇA ────────
-- Mover o `inicio` é, para os gatilhos, uma remarcação: o `tg_notif_agenda_
-- mudou` mandaria "seu horário foi remarcado" para TODA cliente com horário
-- futuro, o `tg_agend_cabe` recusaria os do passado, o limite do plano
-- contaria tudo de novo. Nada disso aconteceu: nenhum horário mudou de
-- lugar no relógio de ninguém.
--
-- `alter table ... disable trigger user` vale só dentro desta transação e
-- segura a tabela enquanto ela dura — ninguém grava agendamento no meio, em
-- restaurante nenhum, por uma fração de segundo. Se qualquer coisa falhar, tudo
-- volta: os horários, o fuso e os gatilhos. A trava `agenda_sem_choque` NÃO
-- é gatilho e continua valendo o tempo todo.
--
-- ── POR QUE EM DOIS PASSOS ────────────────────────────────────────────────
-- A `agenda_sem_choque` confere linha por linha, na hora. Com dois horários
-- colados (9h–10h e 10h–11h), mover o primeiro uma hora para a frente bate
-- no segundo, que ainda não saiu do lugar — e a troca inteira cairia por um
-- choque que não existe. Então tudo vai primeiro para 100 anos adiante (em
-- horas exatas, para a volta ser a mesma conta) e de lá para o lugar certo.
-- ===========================================================================

alter table public.saloes add column if not exists fuso_mudou_em timestamptz;

create table if not exists public.fuso_mudancas (
  id            bigint generated always as identity primary key,
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  de            text not null,
  para          text not null,
  quando        timestamptz not null default now(),
  quem          uuid,
  agendamentos  int not null default 0,
  bloqueios     int not null default 0,
  lembretes     int not null default 0,
  campanhas     int not null default 0,
  obs           text
);
create index if not exists ix_fuso_mudancas_salao on public.fuso_mudancas(salao_id, id);

-- Histórico de suporte: ninguém lê nem escreve pela API. Quem grava é o
-- gatilho; quem lê é o `mudar_fuso()` (o resultado da própria troca) e o
-- dono do banco.
alter table public.fuso_mudancas enable row level security;
revoke all on public.fuso_mudancas from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 1) FUSO VÁLIDO
--
-- O Postgres aceita muita coisa como fuso: 'BRT', 'UTC+3', 'posix/...'. O
-- navegador não — `Intl.DateTimeFormat` levanta com qualquer coisa que não
-- seja um nome da lista. E um fuso que o navegador recusa derruba a agenda,
-- o link e o caixa de uma vez, porque todos formatam hora com ele.
--
-- Então vale só nome no formato Região/Cidade que o Postgres conheça.
-- ---------------------------------------------------------------------------
create or replace function public.fuso_valido(p_fuso text)
returns boolean language sql stable set search_path = public as $$
  select p_fuso is not null
     and (p_fuso = 'UTC' or p_fuso ~ '^[A-Za-z_]+(/[A-Za-z0-9_+-]+){1,2}$')
     and p_fuso !~* '^(posix|right)/'
     and exists (select 1 from pg_timezone_names z where z.name = p_fuso)
$$;

-- ---------------------------------------------------------------------------
-- 2) A MUDANÇA
-- ---------------------------------------------------------------------------
create or replace function public.fuso_mover_horarios(p_salao uuid, p_de text, p_para text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c_longe constant interval := interval '876000 hours';
  g        record;
  v_parados text[] := '{}';
  v_cmd    text;
  n_ag int := 0; n_bl int := 0; n_no int := 0; n_ca int := 0;
  v_obs    text;
begin
  if p_de is not distinct from p_para then
    return jsonb_build_object('agendamentos', 0, 'bloqueios', 0, 'lembretes', 0, 'campanhas', 0);
  end if;

  /* O fuso antigo não era um fuso (alguém gravou lixo pela API quando ainda
     não havia validação): não existe hora de parede para preservar, e toda
     conta com ele já levantava. Só registra. */
  if not public.fuso_valido(p_de) then
    insert into public.fuso_mudancas (salao_id, de, para, quem, obs)
    values (p_salao, coalesce(p_de, ''), p_para, auth.uid(),
            'o fuso anterior não era válido: nenhum horário foi movido');
    return jsonb_build_object('agendamentos', 0, 'bloqueios', 0, 'lembretes', 0, 'campanhas', 0);
  end if;

  /* Ninguém marca neste restaurante enquanto os horários andam: é a mesma trava
     que o `agendar()` pega antes de olhar a agenda. */
  perform public.travar_agenda(p_salao);

  /* Os que JÁ estavam desligados continuam desligados depois. */
  for g in
    select c.relname as tabela, t.tgname
      from pg_trigger t
      join pg_class c on c.oid = t.tgrelid
     where t.tgrelid in ('public.agendamentos'::regclass, 'public.bloqueios'::regclass)
       and not t.tgisinternal and t.tgenabled = 'D'
  loop
    v_parados := v_parados || format('alter table public.%I disable trigger %I', g.tabela, g.tgname);
  end loop;

  alter table public.agendamentos disable trigger user;
  alter table public.bloqueios    disable trigger user;

  /* Passo 1: para longe. Passo 2: de lá para a mesma hora de parede no fuso
     novo. A duração é copiada, não recalculada — um horário de 45 minutos
     continua com 45 minutos mesmo que um dia um dos fusos tenha horário de
     verão no meio. */
  update public.agendamentos
     set inicio = inicio + c_longe, fim = fim + c_longe
   where salao_id = p_salao;

  update public.agendamentos
     set inicio = ((inicio - c_longe) at time zone p_de) at time zone p_para,
         fim    = (((inicio - c_longe) at time zone p_de) at time zone p_para) + (fim - inicio),
         /* O prazo do sinal é relógio de verdade e não anda. Só não pode
            passar a vencer DEPOIS de o horário começar. */
         sinal_ate = case when sinal_ate is null then null
                          else least(sinal_ate,
                                     ((inicio - c_longe) at time zone p_de) at time zone p_para) end
   where salao_id = p_salao;
  get diagnostics n_ag = row_count;

  update public.bloqueios
     set inicio = (inicio at time zone p_de) at time zone p_para,
         fim    = ((inicio at time zone p_de) at time zone p_para) + (fim - inicio)
   where salao_id = p_salao;
  get diagnostics n_bl = row_count;

  alter table public.agendamentos enable trigger user;
  alter table public.bloqueios    enable trigger user;
  foreach v_cmd in array v_parados loop
    execute v_cmd;
  end loop;

  /* O que ainda vai sair acompanha o horário dele. O que já devia ter saído
     (quando <= agora) sai agora, como ia sair. */
  update public.notificacoes
     set quando = (quando at time zone p_de) at time zone p_para
   where salao_id = p_salao and status = 'pendente' and quando > now();
  get diagnostics n_no = row_count;

  update public.campanhas
     set agendada_para = (agendada_para at time zone p_de) at time zone p_para
   where salao_id = p_salao and status in ('rascunho', 'agendada')
     and agendada_para is not null and agendada_para > now();
  get diagnostics n_ca = row_count;

  insert into public.fuso_mudancas
    (salao_id, de, para, quem, agendamentos, bloqueios, lembretes, campanhas, obs)
  values (p_salao, p_de, p_para, auth.uid(), n_ag, n_bl, n_no, n_ca, v_obs);

  return jsonb_build_object('agendamentos', n_ag, 'bloqueios', n_bl,
                            'lembretes', n_no, 'campanhas', n_ca);
exception
  when exclusion_violation then
    /* Só acontece se a hora de parede de dois horários coincidir no fuso
       novo e não coincidia no antigo (virada de horário de verão). Nada foi
       gravado: a transação inteira volta. */
    raise exception 'Não deu para trocar o fuso: dois horários do mesmo profissional ficariam um em cima do outro. Nada foi alterado. Fale com o suporte.'
      using errcode = 'exclusion_violation';
end $$;

-- ---------------------------------------------------------------------------
-- 3) OS GATILHOS EM `saloes`
--
-- ANTES: valida o nome e carimba a hora da troca. `fuso_mudou_em` não é
-- campo de ninguém: o que vier escrito nele é ignorado.
--
-- ⚠ Restaurante criado há menos de 10 minutos não é carimbado: é o cadastro
-- ajustando o próprio fuso (criar.html), com um aparelho só e nenhuma tela
-- antiga aberta. Sem isso, o dono de Manaus passaria o primeiro minuto e
-- meio do sistema sem conseguir marcar o primeiro horário.
-- ---------------------------------------------------------------------------
create or replace function public.tg_salao_fuso()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.fuso := nullif(btrim(coalesce(new.fuso, '')), '');

  if tg_op = 'INSERT' then
    if new.fuso is null then new.fuso := 'America/Sao_Paulo'; end if;
    if new.fuso <> 'America/Sao_Paulo' and not public.fuso_valido(new.fuso) then
      raise exception 'Não conheço o fuso horário "%". Use um nome como America/Sao_Paulo ou America/Manaus.', new.fuso
        using errcode = 'check_violation';
    end if;
    new.fuso_mudou_em := null;
    return new;
  end if;

  if new.fuso is null then
    raise exception 'O restaurante precisa de um fuso horário.' using errcode = 'check_violation';
  end if;

  if new.fuso is distinct from old.fuso then
    if not public.fuso_valido(new.fuso) then
      raise exception 'Não conheço o fuso horário "%". Use um nome como America/Sao_Paulo ou America/Manaus.', new.fuso
        using errcode = 'check_violation';
    end if;
    new.fuso_mudou_em := case
      when old.criado_em > now() - interval '10 minutes' then old.fuso_mudou_em
      else now() end;
  elsif coalesce(current_setting('role', true), 'none') in ('anon', 'authenticated') then
    /* Carimbo não é campo de quem usa: o que vier da API é ignorado. O dono
       do banco (o suporte, no SQL Editor) pode adiantar o fim da trava. */
    new.fuso_mudou_em := old.fuso_mudou_em;
  end if;
  return new;
end $$;

drop trigger if exists tg_salao_fuso on public.saloes;
create trigger tg_salao_fuso
  before insert or update on public.saloes
  for each row execute function public.tg_salao_fuso();

create or replace function public.tg_salao_fuso_mover()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.fuso is distinct from old.fuso then
    perform public.fuso_mover_horarios(new.id, old.fuso, new.fuso);
  end if;
  return null;
end $$;

drop trigger if exists tg_salao_fuso_mover on public.saloes;
create trigger tg_salao_fuso_mover
  after update of fuso on public.saloes
  for each row execute function public.tg_salao_fuso_mover();

-- ---------------------------------------------------------------------------
-- 4) A TRAVA DE 90 SEGUNDOS
--
-- O painel escreve o horário JUNTO com o nome do fuso que ele tem na memória
-- ('2026-08-22 14:00:00 America/Sao_Paulo'), e o link devolve o instante que
-- recebeu antes. Um aparelho com a tela aberta desde antes da troca ainda
-- pensa no relógio antigo — e o horário que ele gravasse nasceria com uma
-- hora de erro, sem aviso nenhum.
--
-- Por 90 segundos depois da troca, ninguém grava horário neste restaurante. É o
-- tempo de toda tela aberta notar a mudança e se atualizar sozinha (o painel
-- confere a cada 40 segundos e ao voltar para a aba). Pega também a gravação
-- que estava no ar esperando a troca terminar.
--
-- Chama `aa_` para rodar ANTES dos outros gatilhos da agenda: a pessoa tem
-- que ler "o relógio foi ajustado", e não "fora da jornada" — que é o que o
-- horário com uma hora de erro pareceria para o `tg_agend_cabe`.
--
-- Só `inicio` e `fim`: concluir, cancelar e cobrar continuam funcionando.
-- ---------------------------------------------------------------------------
create or replace function public.tg_fuso_recem_mudado()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.saloes s
              where s.id = new.salao_id
                and s.fuso_mudou_em is not null
                and s.fuso_mudou_em > now() - interval '90 seconds') then
    raise exception 'O relógio do restaurante acabou de ser ajustado. Espere um minuto, atualize a página e tente de novo.'
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  return new;
end $$;

drop trigger if exists aa_fuso_recente on public.agendamentos;
create trigger aa_fuso_recente
  before insert or update of inicio, fim on public.agendamentos
  for each row execute function public.tg_fuso_recem_mudado();

drop trigger if exists aa_fuso_recente on public.bloqueios;
create trigger aa_fuso_recente
  before insert or update of inicio, fim on public.bloqueios
  for each row execute function public.tg_fuso_recem_mudado();

-- ---------------------------------------------------------------------------
-- 5) O QUE O PAINEL CHAMA
--
-- Devolve o que aconteceu, para a tela poder dizer "47 horários continuam no
-- mesmo horário" em vez de só "pronto".
-- ---------------------------------------------------------------------------
create or replace function public.mudar_fuso(p_salao uuid, p_fuso text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_de   text;
  v_para text := nullif(btrim(coalesce(p_fuso, '')), '');
  v_log  public.fuso_mudancas%rowtype;
begin
  if auth.uid() is null or p_salao is null
     or not (public.e_gestor(p_salao) or public.is_super()) then
    raise exception 'Só quem administra o restaurante troca o fuso horário.'
      using errcode = 'insufficient_privilege';
  end if;
  if v_para is null or not public.fuso_valido(v_para) then
    raise exception 'Não conheço o fuso horário "%".', coalesce(p_fuso, '')
      using errcode = 'check_violation';
  end if;

  select s.fuso into v_de from public.saloes s where s.id = p_salao for update;
  if not found then
    raise exception 'Não achei este restaurante.' using errcode = 'no_data_found';
  end if;
  if v_de = v_para then
    return jsonb_build_object('ok', true, 'mudou', false, 'fuso', v_para);
  end if;

  update public.saloes set fuso = v_para where id = p_salao;

  select * into v_log from public.fuso_mudancas
   where salao_id = p_salao order by id desc limit 1;

  return jsonb_build_object(
    'ok', true, 'mudou', true, 'de', v_de, 'fuso', v_para,
    'agendamentos', coalesce(v_log.agendamentos, 0),
    'bloqueios',    coalesce(v_log.bloqueios, 0),
    'lembretes',    coalesce(v_log.lembretes, 0),
    'campanhas',    coalesce(v_log.campanhas, 0));
end $$;

revoke all on function public.fuso_valido(text)                      from public, anon, authenticated;
revoke all on function public.fuso_mover_horarios(uuid, text, text)  from public, anon, authenticated;
revoke all on function public.tg_salao_fuso()                        from public, anon, authenticated;
revoke all on function public.tg_salao_fuso_mover()                  from public, anon, authenticated;
revoke all on function public.tg_fuso_recem_mudado()                 from public, anon, authenticated;
revoke all on function public.mudar_fuso(uuid, text)                 from public, anon;
grant execute on function public.mudar_fuso(uuid, text) to authenticated;

-- ###########################################################################
-- ## 59_push.sql
-- ###########################################################################

-- ===========================================================================
-- 59_push.sql — avisos no celular (push), sem gastar a franquia de mensagens
--
-- ── O QUE É ───────────────────────────────────────────────────────────────
-- O aviso que faz o celular tocar com o app fechado, como o WhatsApp faz:
-- horário novo pelo link, horário cancelado pela cliente, pedido novo. É o
-- Web Push do próprio navegador — de graça, sem Meta no meio, e por isso
-- NUNCA desconta da franquia de mensagens do plano.
--
-- Cada pessoa da equipe liga no próprio aparelho (Meu negócio →
-- Notificações). No iPhone só funciona com o PediHub instalado na tela de
-- início; no Android funciona direto. Quem nunca ligou não recebe nada, e
-- nada deste arquivo muda o WhatsApp das clientes.
--
-- ── AS TRÊS PEÇAS ─────────────────────────────────────────────────────────
-- push_config    as chaves do correio (VAPID). O worker gera UMA vez e
--                guarda aqui; a pública vai ao painel na hora de ligar.
--                Trocar as chaves mataria TODAS as inscrições — por isso
--                `push_config_gravar` se recusa a sobrescrever.
-- push_aparelhos cada celular/computador que pediu para ser avisado, amarrado
--                à PESSOA (perfil) e ao restaurante. A pessoa vê e remove só os
--                dela. O endereço (endpoint) é um segredo do navegador:
--                quem o tem consegue mandar aviso — então ninguém além do
--                worker o lê de volta.
-- push_fila      o que falta entregar, uma linha por aparelho, no mesmo
--                desenho da fila do WhatsApp: o worker pega com
--                `push_proxima`, entrega, e anota com `push_resultado`.
--                Nada é marcado enviado sem ter sido enviado.
--
-- ── QUEM É AVISADO (v1) ───────────────────────────────────────────────────
-- Quem cuida do balcão (dono, admin, recepção) recebe tudo; quem atende
-- recebe o que é da própria agenda. Sempre limitado a quem LIGOU o aviso
-- naquele aparelho.
--
--   horário novo pelo link       → balcão + quem vai atender
--   horário cancelado de fora    → balcão + quem ia atender (inclui o
--     (pela cliente, ou o sinal     cancelamento automático por sinal
--      que venceu)                  vencido — o horário voltou a ficar livre)
--   pedido novo (restaurante)    → balcão
--   pedido da loja               → balcão
--
-- Cancelamento FEITO PELA EQUIPE não avisa: foi a própria casa que mexeu.
-- A peneira é `e_equipe()`: quem cancela de dentro está logado com papel de
-- equipe; a cliente (com ou sem login) e o worker do sinal, não.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) AS CHAVES DO CORREIO
-- ---------------------------------------------------------------------------
create table if not exists public.push_config (
  um        boolean primary key default true check (um),   -- uma linha só
  chaves    jsonb not null,       -- { publica, privadaJwk, contato }
  criado_em timestamptz not null default now()
);
alter table public.push_config enable row level security;
revoke all on table public.push_config from public, anon, authenticated;

create or replace function public.push_config_ler()
returns jsonb language sql stable security definer set search_path = public as $$
  select chaves from public.push_config
$$;

-- Grava SÓ quando ainda não há chave. Sobrescrever desligaria o aviso de
-- todo mundo sem ninguém perceber: as inscrições dos aparelhos são amarradas
-- à chave pública, e uma chave nova as torna todas inválidas.
create or replace function public.push_config_gravar(p_chaves jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if jsonb_typeof(p_chaves) <> 'object'
     or coalesce(p_chaves->>'publica', '') = ''
     or p_chaves->'privadaJwk' is null then
    raise exception 'Chaves incompletas.' using errcode = 'check_violation';
  end if;
  insert into public.push_config (chaves) values (p_chaves)
  on conflict (um) do nothing;
  return (select chaves from public.push_config);
end $$;

-- A chave pública não é segredo (todo visitante da página a recebe no
-- `subscribe`), mas só a equipe logada tem o que fazer com ela.
create or replace function public.push_chave_publica()
returns text language sql stable security definer set search_path = public as $$
  select chaves->>'publica' from public.push_config
$$;

-- ---------------------------------------------------------------------------
-- 2) OS APARELHOS
-- ---------------------------------------------------------------------------
create table if not exists public.push_aparelhos (
  id        uuid primary key default gen_random_uuid(),
  salao_id  uuid not null references public.saloes(id) on delete cascade,
  perfil_id uuid not null,         -- a pessoa; sem FK para auth por desenho
  endpoint  text not null check (endpoint like 'https://%' and length(endpoint) <= 1024),
  p256dh    text not null check (length(p256dh) between 32 and 256),
  auth      text not null check (length(auth) between 8 and 64),
  rotulo    text,                  -- "Celular · Chrome", escolhido pela tela
  falhas    int  not null default 0,
  criado_em timestamptz not null default now(),
  unique (salao_id, endpoint)
);
create index if not exists ix_push_aparelho_perfil on public.push_aparelhos(perfil_id, salao_id);
alter table public.push_aparelhos enable row level security;
revoke all on table public.push_aparelhos from public, anon, authenticated;

create or replace function public.push_registrar(
  p_salao uuid, p_endpoint text, p_p256dh text, p_auth text, p_rotulo text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null or not public.e_equipe(p_salao) then
    raise exception 'Só a equipe do restaurante liga os avisos.' using errcode = 'insufficient_privilege';
  end if;
  -- Teto por pessoa: aparelho trocado re-registra com outro endpoint, e sem
  -- teto a lista só cresce. Vinte dá para família inteira de aparelhos.
  select count(*) into n from public.push_aparelhos
   where salao_id = p_salao and perfil_id = auth.uid();
  if n >= 20 and not exists (select 1 from public.push_aparelhos
     where salao_id = p_salao and endpoint = p_endpoint) then
    delete from public.push_aparelhos where id in (
      select id from public.push_aparelhos
       where salao_id = p_salao and perfil_id = auth.uid()
       order by criado_em asc limit 1);
  end if;
  insert into public.push_aparelhos (salao_id, perfil_id, endpoint, p256dh, auth, rotulo)
  values (p_salao, auth.uid(), p_endpoint, p_p256dh, p_auth,
          nullif(left(btrim(coalesce(p_rotulo, '')), 80), ''))
  on conflict (salao_id, endpoint) do update
     set perfil_id = excluded.perfil_id, p256dh = excluded.p256dh,
         auth = excluded.auth, falhas = 0,
         rotulo = coalesce(excluded.rotulo, push_aparelhos.rotulo);
  return jsonb_build_object('ok', true);
end $$;

-- A pessoa remove um aparelho DELA (pelo endpoint, que só o aparelho sabe).
create or replace function public.push_remover(p_endpoint text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null then
    raise exception 'Sem login.' using errcode = 'insufficient_privilege';
  end if;
  delete from public.push_aparelhos
   where endpoint = p_endpoint and perfil_id = auth.uid();
  get diagnostics n = row_count;
  return jsonb_build_object('ok', true, 'removidos', n);
end $$;

-- E remove pela lista da tela (o id), também só o dela.
create or replace function public.push_remover_aparelho(p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null then
    raise exception 'Sem login.' using errcode = 'insufficient_privilege';
  end if;
  delete from public.push_aparelhos where id = p_id and perfil_id = auth.uid();
  get diagnostics n = row_count;
  return jsonb_build_object('ok', true, 'removidos', n);
end $$;

-- A lista da tela: SÓ os aparelhos de quem pergunta, e sem o endpoint — o
-- endereço é o segredo que permite mandar aviso, e a tela não precisa dele.
create or replace function public.push_meus_aparelhos(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', a.id, 'rotulo', a.rotulo, 'criadoEm', a.criado_em,
           'falhas', a.falhas) order by a.criado_em), '[]'::jsonb)
    from public.push_aparelhos a
   where a.salao_id = p_salao and a.perfil_id = auth.uid()
$$;

-- Este aparelho (pelo endpoint, que só ele sabe) está ligado NESTE restaurante,
-- para QUEM pergunta? A inscrição do navegador é uma só para todos os
-- restaurantes; ligar num não liga no outro.
create or replace function public.push_ligado(p_salao uuid, p_endpoint text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.push_aparelhos a
                  where a.salao_id = p_salao and a.endpoint = p_endpoint
                    and a.perfil_id = auth.uid())
$$;

-- ---------------------------------------------------------------------------
-- 3) A FILA
-- ---------------------------------------------------------------------------
create table if not exists public.push_fila (
  id          bigint generated always as identity primary key,
  salao_id    uuid not null references public.saloes(id) on delete cascade,
  aparelho_id uuid not null references public.push_aparelhos(id) on delete cascade,
  titulo      text not null check (length(titulo) <= 80),
  corpo       text not null check (length(corpo) <= 200),
  url         text not null default './app.html',
  chave       text unique,
  status      text not null default 'pendente'
              check (status in ('pendente','enviando','enviado','falhou','cancelado')),
  tentativas  int not null default 0,
  motivo      text,
  criado_em   timestamptz not null default now(),
  tentada_em  timestamptz,
  enviado_em  timestamptz
);
create index if not exists ix_push_fila_pend on public.push_fila(status, id) where status = 'pendente';
alter table public.push_fila enable row level security;
revoke all on table public.push_fila from public, anon, authenticated;

-- Enfileira para cada aparelho das pessoas certas. Quem não ligou o aviso
-- não tem aparelho e não ganha linha. `p_chave` segura o repetido: o mesmo
-- fato, re-disparado, não toca duas vezes no mesmo aparelho.
create or replace function public.push_avisar(
  p_salao uuid, p_perfis uuid[], p_titulo text, p_corpo text,
  p_url text default './app.html', p_chave text default null)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  insert into public.push_fila (salao_id, aparelho_id, titulo, corpo, url, chave)
  select a.salao_id, a.id, left(p_titulo, 80), left(coalesce(p_corpo, ''), 200),
         coalesce(p_url, './app.html'),
         case when p_chave is null then null else p_chave || ':' || a.id end
    from public.push_aparelhos a
   where a.salao_id = p_salao and a.perfil_id = any(p_perfis)
  on conflict (chave) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

-- Quem cuida do balcão: dono, admin e recepção, com vínculo vivo.
create or replace function public.push_quem_cuida(p_salao uuid)
returns uuid[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(v.perfil_id), '{}')
    from public.vinculos v
   where v.salao_id = p_salao and v.status = 'ativo'
     and v.papel in ('dono', 'admin', 'recepcao')
$$;

-- ── O worker pega e anota ──────────────────────────────────────────────────
create or replace function public.push_proxima(p_lote int default 5)
returns table (id bigint, titulo text, corpo text, url text,
               endpoint text, p256dh text, auth text)
language plpgsql security definer set search_path = public as $$
begin
  -- Aviso velho não toca: "horário novo" de duas horas atrás só confunde.
  update public.push_fila f
     set status = 'cancelado', motivo = 'venceu'
   where f.status = 'pendente' and f.criado_em < now() - interval '2 hours';
  -- O 'enviando' órfão de um worker que caiu volta para a fila.
  update public.push_fila f
     set status = 'pendente'
   where f.status = 'enviando'
     and coalesce(f.tentada_em, f.criado_em) < now() - interval '10 minutes';

  return query
  with pega as (
    select f.id from public.push_fila f
     where f.status = 'pendente'
     order by f.id
     for update skip locked
     limit greatest(1, least(p_lote, 20))
  )
  update public.push_fila f
     set status = 'enviando', tentativas = f.tentativas + 1, tentada_em = now()
    from pega, public.push_aparelhos a
   where f.id = pega.id and a.id = f.aparelho_id
  returning f.id, f.titulo, f.corpo, f.url, a.endpoint, a.p256dh, a.auth;
end $$;

create or replace function public.push_resultado(p_id bigint, p_ok boolean, p_codigo text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_ap uuid;
begin
  select aparelho_id into v_ap from public.push_fila where id = p_id;
  if v_ap is null then return; end if;

  if p_ok then
    update public.push_fila set status = 'enviado', enviado_em = now(), motivo = null
     where id = p_id;
    update public.push_aparelhos set falhas = 0 where id = v_ap;
    return;
  end if;

  /* 404/410 do serviço de push: a inscrição morreu (app desinstalado,
     permissão revogada). O aparelho sai — e leva junto, pelo cascade, o que
     ainda estava na fila para ele. Guardar aparelho morto é mandar para
     ninguém em toda volta do worker. */
  if p_codigo = 'sumiu' then
    delete from public.push_aparelhos where id = v_ap;
    return;
  end if;

  update public.push_fila
     set status = case when tentativas >= 3 then 'falhou' else 'pendente' end,
         motivo = left(coalesce(p_codigo, 'falhou'), 120)
   where id = p_id;
  update public.push_aparelhos set falhas = falhas + 1 where id = v_ap;
end $$;

-- O botão "Mandar um aviso de teste": só para os aparelhos de quem tocou,
-- e no máximo um por minuto (a chave repete dentro do mesmo minuto).
create or replace function public.push_testar(p_salao uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null or not public.e_equipe(p_salao) then
    raise exception 'Só a equipe do restaurante testa os avisos.' using errcode = 'insufficient_privilege';
  end if;
  n := public.push_avisar(p_salao, array[auth.uid()], 'Aviso de teste',
         'Se você está lendo isto, os avisos do PediHub chegam neste aparelho.',
         './app.html', 'teste:' || auth.uid() || ':' || to_char(now(), 'YYYYMMDDHH24MI'));
  return jsonb_build_object('ok', true, 'aparelhos', n);
end $$;

-- ---------------------------------------------------------------------------
-- 4) OS GATILHOS — o que vira aviso
-- ---------------------------------------------------------------------------
create or replace function public.tg_push_agendamento()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_fuso text; v_quem text; v_prof uuid; v_nome text;
begin
  if new.origem <> 'online' or new.status not in ('pendente', 'confirmado')
     or new.arquivado_em is not null then
    return null;
  end if;
  select coalesce(nullif(s.fuso, ''), 'America/Sao_Paulo') into v_fuso
    from public.saloes s where s.id = new.salao_id;
  select p.perfil_id, coalesce(p.apelido, p.nome) into v_prof, v_nome
    from public.profissionais p where p.id = new.profissional_id;
  v_quem := coalesce(nullif(btrim(coalesce(new.atendido_nome, '')), ''),
                     (select c.nome from public.clientes c where c.id = new.cliente_id),
                     'Cliente');
  perform public.push_avisar(new.salao_id,
    public.push_quem_cuida(new.salao_id) || coalesce(v_prof, '00000000-0000-0000-0000-000000000000'),
    'Horário novo pelo link',
    v_quem || ' · ' || to_char(new.inicio at time zone v_fuso, 'DD/MM "às" HH24:MI')
           || coalesce(' · com ' || v_nome, ''),
    './app.html#agenda',
    'ag-novo:' || new.id);
  return null;
end $$;

drop trigger if exists tg_push_agendamento on public.agendamentos;
create trigger tg_push_agendamento
  after insert on public.agendamentos
  for each row execute function public.tg_push_agendamento();

create or replace function public.tg_push_cancelado()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_fuso text; v_quem text; v_prof uuid; v_motivo text;
begin
  if old.status not in ('pendente', 'confirmado') or new.status <> 'cancelado' then
    return null;
  end if;
  if new.inicio <= now() then return null; end if;   -- passado não toca
  /* Cancelou de dentro (recepção, dono, quem atende)? A casa já sabe. A
     cliente pelo link — logada ou não — e o robô do sinal vencido, não. */
  if public.e_equipe(new.salao_id) then return null; end if;

  select coalesce(nullif(s.fuso, ''), 'America/Sao_Paulo') into v_fuso
    from public.saloes s where s.id = new.salao_id;
  select p.perfil_id into v_prof
    from public.profissionais p where p.id = new.profissional_id;
  v_quem := coalesce(nullif(btrim(coalesce(new.atendido_nome, '')), ''),
                     (select c.nome from public.clientes c where c.id = new.cliente_id),
                     'Cliente');
  v_motivo := case when new.cancelado_motivo = 'sinal não pago no prazo'
                   then ' · sinal não pago' else '' end;
  perform public.push_avisar(new.salao_id,
    public.push_quem_cuida(new.salao_id) || coalesce(v_prof, '00000000-0000-0000-0000-000000000000'),
    'Horário cancelado',
    v_quem || ' · ' || to_char(new.inicio at time zone v_fuso, 'DD/MM "às" HH24:MI')
           || v_motivo || ' — a vaga voltou a ficar livre',
    './app.html#agenda',
    'ag-cancel:' || new.id);
  return null;
end $$;

drop trigger if exists tg_push_cancelado on public.agendamentos;
create trigger tg_push_cancelado
  after update of status on public.agendamentos
  for each row execute function public.tg_push_cancelado();

create or replace function public.tg_push_pedido()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.push_avisar(new.salao_id, public.push_quem_cuida(new.salao_id),
    'Pedido novo',
    coalesce(nullif(btrim(coalesce(new.nome, '')), ''), 'Cliente')
      || ' · R$ ' || replace(to_char(coalesce(new.total, 0), 'FM999990.00'), '.', ',')
      || case when new.tipo_entrega = 'entrega' then ' · entrega' else ' · retirada' end,
    './app.html#pedidos',
    'pedido:' || new.id);
  return null;
end $$;

drop trigger if exists tg_push_pedido on public.pedidos;
create trigger tg_push_pedido
  after insert on public.pedidos
  for each row execute function public.tg_push_pedido();

create or replace function public.tg_push_pedido_loja()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.push_avisar(new.salao_id, public.push_quem_cuida(new.salao_id),
    'Pedido da loja',
    coalesce((select c.nome from public.clientes c where c.id = new.cliente_id), 'Cliente')
      || ' · R$ ' || replace(to_char(coalesce(new.total_estimado, 0), 'FM999990.00'), '.', ','),
    './app.html#pedidos',
    'pedido-loja:' || new.id);
  return null;
end $$;

drop trigger if exists tg_push_pedido_loja on public.pedidos_loja;
create trigger tg_push_pedido_loja
  after insert on public.pedidos_loja
  for each row execute function public.tg_push_pedido_loja();

-- ---------------------------------------------------------------------------
-- 5) QUEM CHAMA O QUÊ
-- ---------------------------------------------------------------------------
revoke all on function public.push_config_ler()                       from public, anon, authenticated;
revoke all on function public.push_config_gravar(jsonb)               from public, anon, authenticated;
revoke all on function public.push_proxima(int)                       from public, anon, authenticated;
revoke all on function public.push_resultado(bigint, boolean, text)   from public, anon, authenticated;
revoke all on function public.push_avisar(uuid, uuid[], text, text, text, text) from public, anon, authenticated;
revoke all on function public.push_quem_cuida(uuid)                   from public, anon, authenticated;
revoke all on function public.tg_push_agendamento()                   from public, anon, authenticated;
revoke all on function public.tg_push_cancelado()                     from public, anon, authenticated;
revoke all on function public.tg_push_pedido()                        from public, anon, authenticated;
revoke all on function public.tg_push_pedido_loja()                   from public, anon, authenticated;
grant execute on function public.push_config_ler()                     to service_role;
grant execute on function public.push_config_gravar(jsonb)             to service_role;
grant execute on function public.push_proxima(int)                     to service_role;
grant execute on function public.push_resultado(bigint, boolean, text) to service_role;

revoke all on function public.push_chave_publica()        from public, anon;
revoke all on function public.push_registrar(uuid, text, text, text, text) from public, anon;
revoke all on function public.push_remover(text)          from public, anon;
revoke all on function public.push_remover_aparelho(uuid) from public, anon;
revoke all on function public.push_meus_aparelhos(uuid)   from public, anon;
revoke all on function public.push_ligado(uuid, text)     from public, anon;
revoke all on function public.push_testar(uuid)           from public, anon;
grant execute on function public.push_chave_publica()        to authenticated;
grant execute on function public.push_registrar(uuid, text, text, text, text) to authenticated;
grant execute on function public.push_remover(text)          to authenticated;
grant execute on function public.push_remover_aparelho(uuid) to authenticated;
grant execute on function public.push_meus_aparelhos(uuid)   to authenticated;
grant execute on function public.push_ligado(uuid, text)     to authenticated;
grant execute on function public.push_testar(uuid)           to authenticated;

-- ###########################################################################
-- ## 60_dashboard.sql
-- ###########################################################################

-- ===========================================================================
-- 60_dashboard.sql — o Ranking: quem mais marca, quem mais atende, quem é
--                    nova, quem volta, e quantos abrem o link
--
-- O pedido: "quem mais marcou, quem foi a pessoa que mais atendeu, quantas
-- pessoas novas entraram pelo link, os recorrentes, pessoas que visualizam
-- meu link — bem completo e com ranking".
--
-- ── DUAS PEÇAS ────────────────────────────────────────────────────────────
-- 1. O CONTADOR DE VISITAS DO LINK. Não existia: a página da cliente nunca
--    contou quem a abria. Passa a contar a partir de agora — não há como
--    saber o passado.
-- 2. A FUNÇÃO `dashboard(salao, de, ate)`, que devolve tudo de uma vez num
--    jsonb pequeno: a conta é feita onde o dado mora (ver o 12_relatorios).
--
-- ── AS VISITAS SÃO SÓ NÚMEROS ─────────────────────────────────────────────
-- Escolha do dono: contar sem saber quem é. A página guarda no aparelho um
-- código aleatório (não é nome, telefone nem conta), e o banco guarda só um
-- resumo embaralhado dele COM O DIA (md5 de restaurante + dia + código): a mesma
-- pessoa vira uma linha por dia, e duas linhas de dias diferentes não se
-- ligam. Dá para dizer "73 pessoas diferentes abriram o link hoje, 41 pelo
-- Instagram", e não dá para dizer "a Maria abriu". Sem dado pessoal, sem
-- aviso de cookies, sem risco com a LGPD.
--
-- Quem é da equipe abrindo o próprio link não conta: o dono confere a página
-- dez vezes por dia, e isso inflaria o número que ele quer ler.
--
-- ── QUEM VÊ O QUÊ ─────────────────────────────────────────────────────────
-- Do Básico para cima (como os Relatórios: a mesma chave `relatorios`).
-- A gestão (dono e admin) vê o restaurante inteiro. Quem atende vê SÓ os próprios
-- números: as clientes dela, os serviços dela, a posição dela — sem o
-- faturamento da casa, sem as outras profissionais, sem as visitas do link.
-- A recepção sem ficha de quem atende não vê (a regra dos Relatórios).
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) AS VISITAS
-- ---------------------------------------------------------------------------
create table if not exists public.link_visitas (
  salao_id    uuid not null references public.saloes(id) on delete cascade,
  dia         date not null,
  visitante   text not null,           -- md5(restaurante + dia + código do aparelho)
  origem      text not null default 'direto'
              check (origem in ('instagram','whatsapp','facebook','google','tiktok','direto','outro')),
  vezes       int  not null default 1,
  primeira_em timestamptz not null default now(),
  primary key (salao_id, dia, visitante)
);
create index if not exists ix_link_visitas_dia on public.link_visitas(salao_id, dia);
alter table public.link_visitas enable row level security;
revoke all on table public.link_visitas from public, anon, authenticated;

/* A página da cliente chama ao abrir. Sem login, como a própria página.
   Nunca reclama: visita é estatística, e um erro aqui não pode atrapalhar
   quem veio marcar horário. */
create or replace function public.registrar_visita(p_slug text, p_visitante text, p_origem text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_salao uuid; v_fuso text; v_dia date; v_origem text; n int;
begin
  if p_visitante is null or p_visitante !~ '^[A-Za-z0-9_-]{16,64}$' then return; end if;
  select s.id, coalesce(nullif(s.fuso, ''), 'America/Sao_Paulo') into v_salao, v_fuso
    from public.saloes s where s.slug = p_slug and s.status = 'ativo';
  if v_salao is null then return; end if;
  -- A equipe olhando a própria página não é visita.
  if auth.uid() is not null and public.e_equipe(v_salao) then return; end if;

  v_dia := (now() at time zone v_fuso)::date;
  v_origem := lower(coalesce(p_origem, ''));
  if v_origem not in ('instagram','whatsapp','facebook','google','tiktok','direto') then
    v_origem := case when v_origem = '' then 'direto' else 'outro' end;
  end if;

  -- Teto por restaurante e por dia: códigos inventados em série não enchem o banco.
  select count(*) into n from public.link_visitas where salao_id = v_salao and dia = v_dia;
  if n >= 5000 then return; end if;

  insert into public.link_visitas (salao_id, dia, visitante, origem)
  values (v_salao, v_dia, md5(v_salao::text || v_dia::text || p_visitante), v_origem)
  on conflict (salao_id, dia, visitante)
  do update set vezes = least(public.link_visitas.vezes + 1, 100);
end $$;

-- ---------------------------------------------------------------------------
-- 2) O DASHBOARD
-- ---------------------------------------------------------------------------
create or replace function public.dashboard(p_salao uuid, p_de date, p_ate date)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_gestor boolean;
  v_prof   uuid;          -- nulo = o restaurante inteiro
  v_fuso   text;
  v_ini    timestamptz;
  v_fim    timestamptz;
  v_ini_a  timestamptz;
  v_dias   int;
  r        jsonb;
begin
  if auth.uid() is null or p_salao is null or not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  v_gestor := coalesce(public.e_gestor(p_salao), false);
  if not v_gestor then
    select p.id into v_prof from public.profissionais p
     where p.salao_id = p_salao and p.perfil_id = auth.uid() and p.ativo
     order by p.criado_em limit 1;
    if v_prof is null then
      raise exception 'O Ranking é da gestão do restaurante e de quem atende.'
        using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform public.exigir_recurso(p_salao, 'relatorios', 'O Ranking');
  if p_de is null or p_ate is null or p_ate < p_de or p_ate - p_de > 400 then
    raise exception 'Confira as datas do período.' using errcode = 'check_violation';
  end if;

  select coalesce(nullif(fuso, ''), 'America/Sao_Paulo') into v_fuso
    from public.saloes where id = p_salao;
  v_ini   := (p_de::timestamp) at time zone v_fuso;
  v_fim   := ((p_ate + 1)::timestamp) at time zone v_fuso;
  v_dias  := (p_ate - p_de) + 1;
  v_ini_a := v_ini - make_interval(days => v_dias);

  with
  -- Toda a agenda do escopo (o restaurante, ou só a profissional), fora o arquivo.
  todos as (
    select a.* from public.agendamentos a
     where a.salao_id = p_salao and a.arquivado_em is null
       and (v_prof is null or a.profissional_id = v_prof)
  ),
  ag as (select * from todos where inicio >= v_ini and inicio < v_fim),
  ag_a as (select * from todos where inicio >= v_ini_a and inicio < v_ini),
  -- A primeira vez de cada cliente NO RESTAURANTE (horário que não foi cancelado).
  primeira as (
    select distinct on (a.cliente_id) a.cliente_id, a.inicio, a.origem, a.profissional_id
      from public.agendamentos a
     where a.salao_id = p_salao and a.cliente_id is not null
       and a.status <> 'cancelado' and a.arquivado_em is null
     order by a.cliente_id, a.inicio
  ),
  novas as (
    select * from primeira
     where inicio >= v_ini and inicio < v_fim
       and (v_prof is null or profissional_id = v_prof)
  ),
  novas_a as (
    select * from primeira
     where inicio >= v_ini_a and inicio < v_ini
       and (v_prof is null or profissional_id = v_prof)
  ),
  vieram as (       -- quem teve horário (não cancelado) no período
    select a.cliente_id, count(*) as n
      from ag a where a.cliente_id is not null and a.status <> 'cancelado'
     group by a.cliente_id
  ),
  por_cliente as (
    select a.cliente_id,
           count(*) filter (where a.status <> 'cancelado')                         as marcados,
           count(*) filter (where a.status = 'concluido')                          as atendidos,
           count(*) filter (where a.status = 'faltou')                             as faltas,
           coalesce(sum(a.valor_previsto) filter (where a.status = 'concluido'), 0) as valor,
           max(a.inicio) filter (where a.status <> 'cancelado')                    as ultima
      from ag a where a.cliente_id is not null
     group by a.cliente_id
  ),
  por_prof as (
    select a.profissional_id,
           count(*) filter (where a.status = 'concluido')                          as atendidos,
           count(*) filter (where a.status <> 'cancelado')                         as marcados,
           count(*) filter (where a.status = 'faltou')                             as faltas,
           count(*) filter (where a.status = 'cancelado')                          as cancelados,
           count(*) filter (where a.origem = 'online' and a.status <> 'cancelado') as pelo_link,
           count(distinct a.cliente_id) filter (where a.status = 'concluido')      as clientes,
           coalesce(sum(a.valor_previsto) filter (where a.status = 'concluido'), 0) as valor
      from ag a group by a.profissional_id
  ),
  visitas as (
    select * from public.link_visitas v
     where v.salao_id = p_salao and v.dia between p_de and p_ate and v_prof is null
  )
  select jsonb_build_object(
    'de', p_de, 'ate', p_ate, 'dias', v_dias,
    'escopo', case when v_prof is null then 'salao' else 'meu' end,

    -- ── O RESUMO, COM O PERÍODO ANTERIOR DO MESMO TAMANHO ──────────────────
    'resumo', jsonb_build_object(
      'marcados',   (select count(*) from ag where status <> 'cancelado'),
      'atendidos',  (select count(*) from ag where status = 'concluido'),
      'cancelados', (select count(*) from ag where status = 'cancelado'),
      'faltas',     (select count(*) from ag where status = 'faltou'),
      'peloLink',   (select count(*) from ag where origem = 'online' and status <> 'cancelado'),
      'valor',      (select coalesce(sum(valor_previsto), 0) from ag where status = 'concluido'),
      'clientes',   (select count(*) from vieram),
      'novas',      (select count(*) from novas),
      'novasPeloLink', (select count(*) from novas where origem = 'online'),
      'novasNoBalcao', (select count(*) from novas where origem <> 'online'),
      /* Voltaram: tiveram horário no período E já tinham vindo antes dele. */
      'recorrentes', (select count(*) from vieram v
                       where exists (select 1 from todos t
                                      where t.cliente_id = v.cliente_id
                                        and t.status <> 'cancelado' and t.inicio < v_ini)),
      'maisDeUmaVez', (select count(*) from vieram where n >= 2),
      'cadastrosPeloLink', case when v_prof is null then
          (select count(*) from public.clientes c
            where c.salao_id = p_salao and c.pelo_link
              and c.criado_em >= v_ini and c.criado_em < v_fim) end
    ),
    'antes', jsonb_build_object(
      'marcados',  (select count(*) from ag_a where status <> 'cancelado'),
      'atendidos', (select count(*) from ag_a where status = 'concluido'),
      'peloLink',  (select count(*) from ag_a where origem = 'online' and status <> 'cancelado'),
      'valor',     (select coalesce(sum(valor_previsto), 0) from ag_a where status = 'concluido'),
      'novas',     (select count(*) from novas_a),
      'visitantes', case when v_prof is null then
          (select count(*) from public.link_visitas v where v.salao_id = p_salao
             and v.dia between p_de - v_dias and p_de - 1) end
    ),

    -- ── OS RANKINGS ────────────────────────────────────────────────────────
    'clientesQueMaisMarcaram', coalesce((
      select jsonb_agg(t.x order by t.ord) from (
        select row_number() over (order by pc.marcados desc, pc.valor desc, c.nome) as ord,
               jsonb_build_object('nome', c.nome, 'marcados', pc.marcados, 'atendidos', pc.atendidos,
                                  'faltas', pc.faltas, 'valor', pc.valor,
                                  'ultima', pc.ultima) as x
          from por_cliente pc join public.clientes c on c.id = pc.cliente_id
         where pc.marcados > 0
         order by pc.marcados desc, pc.valor desc, c.nome limit 10) t), '[]'::jsonb),

    'clientesQueMaisGastaram', coalesce((
      select jsonb_agg(t.x order by t.ord) from (
        select row_number() over (order by pc.valor desc, pc.atendidos desc, c.nome) as ord,
               jsonb_build_object('nome', c.nome, 'valor', pc.valor, 'atendidos', pc.atendidos) as x
          from por_cliente pc join public.clientes c on c.id = pc.cliente_id
         where pc.valor > 0
         order by pc.valor desc, pc.atendidos desc, c.nome limit 10) t), '[]'::jsonb),

    'profissionais', coalesce((
      select jsonb_agg(t.x order by t.ord) from (
        select row_number() over (order by pp.atendidos desc, pp.valor desc, p.nome) as ord,
               jsonb_build_object('nome', coalesce(p.apelido, p.nome), 'atendidos', pp.atendidos,
                                  'marcados', pp.marcados, 'faltas', pp.faltas,
                                  'cancelados', pp.cancelados, 'peloLink', pp.pelo_link,
                                  'clientes', pp.clientes, 'valor', pp.valor) as x
          from por_prof pp join public.profissionais p on p.id = pp.profissional_id
         order by pp.atendidos desc, pp.valor desc, p.nome) t), '[]'::jsonb),

    'servicos', coalesce((
      select jsonb_agg(t.x order by t.ord) from (
        select row_number() over (order by count(*) desc, s.nome) as ord,
               jsonb_build_object('nome', s.nome, 'vezes', count(*),
                                  'valor', coalesce(sum(i.preco) filter (where a.status = 'concluido'), 0)) as x
          from ag a join public.agendamento_servicos i on i.agendamento_id = a.id
                    join public.servicos s on s.id = i.servico_id
         where a.status <> 'cancelado'
         group by s.id, s.nome
         order by count(*) desc, s.nome limit 10) t), '[]'::jsonb),

    -- Quem vinha com frequência e sumiu: 3 ou mais atendimentos na história e
    -- nenhum horário (nem futuro) depois de 45 dias antes do fim do período.
    -- É a lista para mandar um "estamos com saudade".
    'sumidas', coalesce((
      select jsonb_agg(t.x order by t.ord) from (
        select row_number() over (order by count(*) desc, max(t.inicio) desc) as ord,
               jsonb_build_object('nome', c.nome, 'atendimentos', count(*),
                                  'ultima', max(t.inicio)) as x
          from todos t join public.clientes c on c.id = t.cliente_id
         where t.status = 'concluido'
         group by c.id, c.nome
        having count(*) >= 3
           and max(t.inicio) < v_fim - interval '45 days'
           and not exists (select 1 from todos f where f.cliente_id = c.id
                             and f.status <> 'cancelado' and f.inicio >= v_fim - interval '45 days')
         order by count(*) desc, max(t.inicio) desc limit 10) t), '[]'::jsonb),

    -- ── QUANDO A AGENDA ENCHE ──────────────────────────────────────────────
    'porDiaDaSemana', (
      select jsonb_agg(coalesce(n, 0) order by d) from generate_series(0, 6) d
        left join (select extract(dow from inicio at time zone v_fuso)::int as dw, count(*) as n
                     from ag where status <> 'cancelado' group by 1) q on q.dw = d),
    'porHora', coalesce((
      select jsonb_agg(jsonb_build_object('hora', h, 'n', n) order by h)
        from (select extract(hour from inicio at time zone v_fuso)::int as h, count(*) as n
                from ag where status <> 'cancelado' group by 1) q), '[]'::jsonb),

    -- ── O LINK (só a gestão) ───────────────────────────────────────────────
    'link', case when v_prof is null then jsonb_build_object(
      'contandoDesde', (select min(dia) from public.link_visitas where salao_id = p_salao),
      'visitantes', (select count(*) from visitas),
      'visitas',    (select coalesce(sum(vezes), 0) from visitas),
      'marcaramPeloLink', (select count(*) from public.agendamentos a
                            where a.salao_id = p_salao and a.origem = 'online'
                              and a.status <> 'cancelado' and a.arquivado_em is null
                              and a.criado_em >= v_ini and a.criado_em < v_fim),
      'porOrigem', coalesce((select jsonb_agg(jsonb_build_object('origem', origem, 'n', n) order by n desc)
                               from (select origem, count(*) as n from visitas group by origem) q), '[]'::jsonb),
      'porDia', coalesce((select jsonb_agg(jsonb_build_object('dia', dia, 'n', n) order by dia)
                            from (select dia, count(*) as n from visitas group by dia) q), '[]'::jsonb)
    ) end
  ) into r;
  return r;
end $$;

revoke all on function public.registrar_visita(text, text, text) from public;
grant execute on function public.registrar_visita(text, text, text) to anon, authenticated;
revoke all on function public.dashboard(uuid, date, date) from public, anon;
grant execute on function public.dashboard(uuid, date, date) to authenticated;

-- ###########################################################################
-- ## 61_teste_30_dias.sql
-- ###########################################################################

-- ===========================================================================
-- 61_teste_30_dias.sql — o teste grátis passa a ser de 30 dias, com 2
--                        profissionais
--
-- Pedido do dono: "a partir de agora todos os negócios que cadastrar têm 30
-- dias para usar no plano de 2 profissionais". E, perguntado, as mensagens
-- do teste continuam 100 no mês: o restaurante ainda não paga, e a Meta cobra.
--
-- ── O QUE MUDA ────────────────────────────────────────────────────────────
--   · cadastro NOVO nasce com 30 dias de teste (eram 7);
--   · o plano "Teste grátis" passa a caber 2 profissionais, com os limites
--     de clientes, serviços e produtos da Dupla (1000 / 100 / 100);
--   · as 100 mensagens do teste não mudam.
--
-- ── O QUE NÃO MUDA ────────────────────────────────────────────────────────
--   · quem já está no teste continua com a data que tinha — "a partir de
--     agora" é para os cadastros novos. Ganha, sim, a vaga da 2ª pessoa
--     enquanto o teste durar: o limite é do plano, e não faria sentido o
--     mesmo plano valer 1 para um restaurante e 2 para o outro;
--   · o teste continua UM por pessoa (39_teste_unico): quem já usou nasce no
--     Grátis, com ou sem os 30 dias.
--
-- ── POR QUE A FUNÇÃO DO CADASTRO ESTÁ AQUI DE NOVO ────────────────────────
-- `criar_salao` mora no 03, que vai na PARTE 1 do SQL. Copiada aqui (só com
-- os 30 dias), quem atualiza colando a parte 2 já recebe a regra nova. Como
-- em todo este projeto, vale a definição do arquivo de número maior: uma
-- mudança futura no cadastro precisa ser feita AQUI (e no 03, para quem
-- instala do zero).
-- ===========================================================================

update public.planos
   set max_profissionais = 2,
       recursos = recursos || jsonb_build_object(
         'max_clientes', 1000, 'max_servicos', 100, 'max_produtos', 100,
         'mensagens_mes', 100)
 where codigo = 'trial';

create or replace function public.criar_salao(
  p_nome_salao   text,
  p_tipo         text default 'salao',
  p_slug         text default null,
  p_telefone     text default null,
  p_documento    text default null,      -- CPF ou CNPJ, para a cobrança
  p_origem       text default null,      -- por onde a pessoa nos achou
  p_indicado_por text default null
)
returns table (salao_id uuid, slug text)
language plpgsql security definer set search_path = public as $$
declare
  v_perfil uuid := auth.uid();
  v_slug   text;
  v_salao  uuid;
  v_dias   int := 30;                     -- duração do teste grátis (era 7)
begin
  if v_perfil is null then
    raise exception 'Faça login antes de criar o restaurante.'
      using errcode = 'insufficient_privilege';
  end if;

  if not exists (select 1 from public.perfis where id = v_perfil) then
    raise exception 'Complete seu cadastro antes de criar o restaurante.'
      using errcode = 'foreign_key_violation';
  end if;

  if length(btrim(coalesce(p_nome_salao,''))) < 2 then
    raise exception 'Dê um nome ao estabelecimento.'
      using errcode = 'check_violation';
  end if;

  -- Uma pessoa dona de muitos restaurantes é possível (rede de barbearias), mas
  -- dezenas viram fábrica de teste grátis. O limite é folgado de propósito.
  if (select count(*) from public.vinculos
       where perfil_id = v_perfil and papel = 'dono') >= 10 then
    raise exception 'Você já tem 10 estabelecimentos. Fale com a gente para abrir mais.'
      using errcode = 'check_violation';
  end if;

  v_slug := coalesce(nullif(btrim(p_slug), ''), public.sugerir_slug(p_nome_salao));
  v_slug := public.virar_slug(v_slug);

  if not public.slug_disponivel(v_slug) then
    -- Não devolve erro seco: escolhe o próximo livre e avisa qual ficou.
    v_slug := public.sugerir_slug(v_slug);
  end if;

  insert into public.saloes (slug, nome, tipo, telefone, whatsapp, status)
  values (v_slug, btrim(p_nome_salao),
          coalesce(nullif(p_tipo,''), 'salao'),
          p_telefone, p_telefone, 'ativo')
  returning id into v_salao;

  insert into public.assinaturas
    (salao_id, plano, status, trial_ate, origem, indicado_por)
  /* O "hoje" do teste é o do RESTAURANTE, e não o do servidor (UTC). Depois das
     21h em Brasília o servidor já está no dia seguinte, e o teste de 7 dias
     nascia com 8 — a tela dizia "faltam 8 dias" logo depois de prometer 7. */
  values (v_salao, 'trial', 'trial',
          (now() at time zone coalesce((select s.fuso from public.saloes s where s.id = v_salao),
                                       'America/Sao_Paulo'))::date + v_dias,
          p_origem, p_indicado_por);

  insert into public.vinculos (perfil_id, salao_id, papel, status)
  values (v_perfil, v_salao, 'dono', 'ativo');

  -- O dono também atende, na esmagadora maioria dos casos. Já entra como o
  -- primeiro profissional — e é justamente o 1 que o teste grátis permite.
  insert into public.profissionais (salao_id, perfil_id, nome, comissao_pct)
  select v_salao, v_perfil, p.nome, 100 from public.perfis p where p.id = v_perfil;

  -- O documento é da COBRANÇA, não do restaurante: guardar CPF junto do cadastro
  -- público seria expor documento em tabela que o cliente final lê.
  --
  -- ⚠ Repare no `documentos_cobranca.salao_id` escrito por extenso. Esta
  -- função declara `returns table (salao_id …)`, e isso cria uma variável de
  -- saída com o MESMO NOME da coluna. Um `where salao_id = …` solto aqui
  -- dentro para o Postgres com "column reference is ambiguous" — foi
  -- exatamente o que aconteceu na primeira versão. Dentro de plpgsql com
  -- OUT params, qualifique sempre.
  -- Insert simples, sem `on conflict`: o restaurante nasceu duas linhas acima,
  -- então não existe documento para conflitar. E o alvo do `on conflict` é
  -- um dos poucos lugares do SQL que NÃO aceita qualificação por tabela,
  -- então ali a ambiguidade não teria conserto.
  if p_documento is not null and btrim(p_documento) <> '' then
    insert into public.documentos_cobranca (salao_id, documento)
    values (v_salao, regexp_replace(p_documento, '\D', '', 'g'));
  end if;

  return query select v_salao, v_slug;
end $$;

revoke all on function public.criar_salao(text,text,text,text,text,text,text) from public;
grant execute on function public.criar_salao(text,text,text,text,text,text,text)
  to authenticated;

-- ###########################################################################
-- ## 62_ficha_servico.sql
-- ###########################################################################

-- ===========================================================================
-- 62_ficha_servico.sql — a ficha do serviço para a CLIENTE ver no link
--
-- O pedido: "preciso criar algo que cliente entre para saber como funciona...
-- unhas de gel, pq tem vários tipos" e "nos serviços cada serviço tem um lugar
-- de explicação, o que está incluso".
--
-- Quem chega pela primeira vez não sabe a diferença entre gel, fibra e
-- acrílico, nem o que vem junto no preço. Hoje ela pergunta no WhatsApp — ou
-- desiste. A ficha responde antes: o que é, o que está incluso, o que não
-- está, quanto dura, a manutenção, os cuidados e as dúvidas comuns.
--
-- ── POR QUE UMA COLUNA jsonb NO SERVIÇO ────────────────────────────────────
-- A ficha é do serviço e vive e morre com ele. Um campo só, com as partes
-- dentro, e TUDO opcional: serviço sem ficha continua igual ao de hoje.
--
-- ── ⚠ QUEM LIMPA É O BANCO ──────────────────────────────────────────────────
-- O texto é publicado num link sem login. O gatilho abaixo guarda só as
-- chaves conhecidas, com tamanho máximo em cada uma, e joga fora o resto.
-- A tela escapa o HTML na hora de mostrar; o banco garante o formato.
--
-- ── ⚠ E QUEM ENTREGA É UMA FUNÇÃO À PARTE, E NÃO A vitrine() ───────────────
-- A vitrine é a função mais sensível do projeto (preço de verdade, campos
-- nomeados um a um). Mexer nela para pendurar texto seria arriscar o resto.
-- `fichas_dos_servicos(slug)` devolve só as fichas dos serviços que JÁ
-- aparecem no link: ativos, que aceitam marcação online, de restaurante ativo.
-- O "como fazer" da equipe (`procedimento`, 41) não passa por aqui.
-- ===========================================================================

alter table public.servicos add column if not exists ficha jsonb;

do $$ begin
  alter table public.servicos add constraint servicos_ficha_formato
    check (ficha is null or (jsonb_typeof(ficha) = 'object'
                             and octet_length(ficha::text) <= 16000));
exception when duplicate_object then null; end $$;

/* Um texto da ficha: só string, aparado, com teto. Vazio vira nulo. */
create or replace function public.ficha_texto(p jsonb, p_max int)
returns text language sql immutable set search_path = public as $$
  select nullif(left(btrim(p #>> '{}'), p_max), '')
   where p is not null and jsonb_typeof(p) = 'string'
$$;

/* A ficha limpa. Devolve nulo quando não sobra nada — serviço sem ficha. */
create or replace function public.ficha_limpa(p jsonb)
returns jsonb language plpgsql immutable set search_path = public as $$
declare
  r jsonb := '{}'::jsonb;
  v text;
  lista jsonb;
  item jsonb;
  k text;
  maximo int;
begin
  if p is null or jsonb_typeof(p) <> 'object' then return null; end if;

  foreach k in array array['explicacao','naoInclui','dura','manutencao',
                           'cuidadosAntes','cuidadosDepois'] loop
    maximo := case k when 'explicacao' then 1200
                     when 'dura' then 40 when 'manutencao' then 40
                     else 500 end;
    v := public.ficha_texto(p -> k, maximo);
    if v is not null then r := r || jsonb_build_object(k, v); end if;
  end loop;

  -- O que está incluso: uma lista de frases curtas, até 15.
  lista := '[]'::jsonb;
  if jsonb_typeof(p -> 'inclui') = 'array' then
    for item in select x from jsonb_array_elements(p -> 'inclui') x loop
      v := public.ficha_texto(item, 120);
      if v is not null and jsonb_array_length(lista) < 15 then
        lista := lista || to_jsonb(v);
      end if;
    end loop;
  end if;
  if jsonb_array_length(lista) > 0 then r := r || jsonb_build_object('inclui', lista); end if;

  -- As dúvidas comuns: pergunta e resposta, as duas preenchidas, até 8.
  lista := '[]'::jsonb;
  if jsonb_typeof(p -> 'duvidas') = 'array' then
    for item in select x from jsonb_array_elements(p -> 'duvidas') x loop
      if jsonb_typeof(item) = 'object'
         and public.ficha_texto(item -> 'p', 150) is not null
         and public.ficha_texto(item -> 'r', 600) is not null
         and jsonb_array_length(lista) < 8 then
        lista := lista || jsonb_build_object('p', public.ficha_texto(item -> 'p', 150),
                                             'r', public.ficha_texto(item -> 'r', 600));
      end if;
    end loop;
  end if;
  if jsonb_array_length(lista) > 0 then r := r || jsonb_build_object('duvidas', lista); end if;

  -- Comparar com outro serviço: só o id; quem confere o restaurante é o gatilho.
  v := public.ficha_texto(p -> 'compararCom', 40);
  if v ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    r := r || jsonb_build_object('compararCom', lower(v));
  end if;

  if r = '{}'::jsonb then return null; end if;
  return r;
end $$;

create or replace function public.tg_servico_ficha()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.ficha := public.ficha_limpa(new.ficha);
  /* Comparar só com serviço do MESMO restaurante, e nunca consigo mesmo. Um id de
     outro restaurante publicaria, no link deste, o nome e o preço do serviço de um
     concorrente. Apontou errado: a ligação cai, o resto da ficha fica. */
  if new.ficha ? 'compararCom' and (
       (new.ficha->>'compararCom')::uuid = new.id
       or not exists (select 1 from public.servicos s
                       where s.id = (new.ficha->>'compararCom')::uuid
                         and s.salao_id = new.salao_id)) then
    new.ficha := nullif(new.ficha - 'compararCom', '{}'::jsonb);
  end if;
  return new;
end $$;

drop trigger if exists tg_servico_ficha on public.servicos;
create trigger tg_servico_ficha before insert or update of ficha on public.servicos
  for each row execute function public.tg_servico_ficha();

/* A entrega para o link: { "<id do serviço>": ficha, ... }. Só dos serviços
   que o link já mostra; nada da equipe, nada de preço. */
create or replace function public.fichas_dos_servicos(p_slug text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(v.id, v.ficha), '{}'::jsonb)
    from public.servicos v
    join public.saloes s on s.id = v.salao_id
   where s.slug = p_slug and s.status = 'ativo'
     and v.ativo and v.aceita_online and v.ficha is not null
$$;

revoke all on function public.ficha_texto(jsonb, int) from public, anon, authenticated;
revoke all on function public.ficha_limpa(jsonb) from public, anon, authenticated;
revoke all on function public.tg_servico_ficha() from public, anon, authenticated;
revoke all on function public.fichas_dos_servicos(text) from public;
grant execute on function public.fichas_dos_servicos(text) to anon, authenticated;

-- ###########################################################################
-- ## 63_duvidas_casa.sql
-- ###########################################################################

-- ===========================================================================
-- 63_duvidas_casa.sql — as DÚVIDAS FREQUENTES da casa, no link da cliente
--
-- O pedido: "colocar Dúvidas ao lado do Horário e Informações... e um lugar
-- para o profissional colocar as dúvidas mais frequentes, exemplo: como
-- funciona a unha em gel? Aí o profissional vai escrever tudo... e diversas
-- molduras com título de dúvidas que o profissional queira colocar".
--
-- A ficha de cada serviço (62) responde "o que é ESTE serviço". Estas são as
-- perguntas da CASA, que o dono escreve livre: como funciona a unha em gel,
-- precisa chegar antes, atende criança, tem estacionamento...
--
-- ── ONDE MORA: saloes.cfg.duvidas ───────────────────────────────────────────
-- Uma lista [{p, r}] no cfg que já existe e que o "Salvar dados" de Meu restaurante
-- já grava. Nenhuma tabela nova, nenhuma coluna nova.
--
-- ── ⚠ QUEM ENTREGA É UMA FUNÇÃO À PARTE, E NÃO A vitrine() ───────────────
-- Pelo mesmo motivo da 62: a vitrine é a função mais sensível do projeto.
-- `duvidas_da_casa(slug)` lê só a chave `duvidas`, de restaurante ativo, e devolve
-- só pergunta e resposta, aparadas e com teto. Nada mais do cfg sai daqui.
-- A tela escapa o HTML na hora de mostrar.
-- ===========================================================================

/* A lista limpa: só objetos com pergunta E resposta em texto, até 20, na
   ordem em que o dono pôs. */
create or replace function public.duvidas_limpas(p jsonb)
returns jsonb language sql immutable set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('p', x.p, 'r', x.r) order by x.n), '[]'::jsonb)
    from (
      select n,
             nullif(left(btrim(e ->> 'p'), 150), '')  as p,
             nullif(left(btrim(e ->> 'r'), 2000), '') as r
        from jsonb_array_elements(case when jsonb_typeof(p) = 'array' then p
                                       else '[]'::jsonb end) with ordinality as t(e, n)
       where jsonb_typeof(e) = 'object'
         and jsonb_typeof(e -> 'p') = 'string'
         and jsonb_typeof(e -> 'r') = 'string'
         and nullif(btrim(e ->> 'p'), '') is not null
         and nullif(btrim(e ->> 'r'), '') is not null
       order by n
       limit 20
    ) x
$$;

/* A entrega para o link: { "duvidas": [{p, r}, ...] }. Restaurante fora do ar:
   lista vazia. Num objeto, e não a lista solta, porque o PostgREST devolve
   o jsonb como veio — e uma lista solta se confundiria com "uma linha por
   resultado" do lado de lá (a página pegaria só a primeira dúvida). */
create or replace function public.duvidas_da_casa(p_slug text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('duvidas',
    coalesce((select public.duvidas_limpas(s.cfg -> 'duvidas')
                from public.saloes s
               where s.slug = p_slug and s.status = 'ativo'), '[]'::jsonb))
$$;

revoke all on function public.duvidas_limpas(jsonb) from public, anon, authenticated;
revoke all on function public.duvidas_da_casa(text) from public;
grant execute on function public.duvidas_da_casa(text) to anon, authenticated;

-- ###########################################################################
-- ## 64_so_restaurante.sql
-- ###########################################################################

-- ===========================================================================
-- 64_so_restaurante.sql — no PediHub, toda casa é restaurante
--
-- O PediHub nasceu do AgendaPro, que atende restaurante, barbearia, estética... e,
-- como um tipo entre outros, o restaurante (37_pedidos). Aqui é o contrário:
-- o sistema é SÓ de pedidos — restaurante, lanchonete, pizzaria, delivery.
--
-- Todo o modo Pedidos já pergunta `tipo = 'restaurante'` (o cardápio, a
-- entrega, o andamento, `fazer_pedido`). Em vez de mexer em cada uma dessas
-- perguntas, a casa simplesmente não consegue ser outra coisa:
--
--   · a coluna nasce 'restaurante';
--   · o gatilho abaixo grava 'restaurante' em qualquer cadastro ou troca,
--     venha de onde vier (a tela de cadastro, uma página antiga em cache, o
--     `criar_salao()` com o padrão antigo 'salao');
--   · e quem já existia vira restaurante agora.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

alter table public.saloes alter column tipo set default 'restaurante';

create or replace function public.saloes_so_restaurante()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.tipo := 'restaurante';
  return new;
end $$;

drop trigger if exists saloes_so_restaurante on public.saloes;
create trigger saloes_so_restaurante
  before insert or update of tipo on public.saloes
  for each row execute function public.saloes_so_restaurante();

update public.saloes set tipo = 'restaurante' where tipo is distinct from 'restaurante';

-- ###########################################################################
-- ## 65_pedido_vira_venda.sql
-- ###########################################################################

-- ===========================================================================
-- 65_pedido_vira_venda.sql — o pedido entregue entra no faturamento
--
-- O pedido do restaurante (37_pedidos) tinha andamento — recebido, em
-- preparo, saiu, entregue — mas não virava dinheiro em lugar nenhum: o Caixa,
-- o Dashboard e os Relatórios contam COMANDAS, e o pedido nunca abria uma.
-- Um restaurante que vendeu R$ 5 mil pelo link via R$ 0 no relatório.
--
-- Agora, no instante em que o pedido vira `entregue`, nasce uma comanda
-- FECHADA com ele — o mesmo caminho da venda da loja (53_pedidos_loja):
--
--   · os itens com o nome e o PREÇO DO PEDIDO (o que o cliente pagou, e não
--     o do cardápio de hoje);
--   · a taxa de entrega como acréscimo da comanda;
--   · o pagamento na forma que o cliente escolheu: Pix, dinheiro ou cartão
--     (o cartão na entrega entra como crédito: a maquininha não diz qual);
--   · o estoque baixa, como em qualquer venda (26_estoque).
--
-- E daí em diante é venda como outra qualquer: aparece no caixa do dia, no
-- faturamento, no ticket médio e no "o que mais saiu".
--
-- ── ⚠ ENTREGAR NUNCA FALHA POR CAUSA DISTO ────────────────────────────────
-- Se a venda não puder ser gravada (a ficha do cliente não pôde ser criada,
-- por exemplo), o pedido fica entregue do mesmo jeito e o motivo fica em
-- `pedidos.venda_erro`. Travar a entrega na mão do motoboy seria pior.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

alter table public.pedidos
  add column if not exists comanda_id uuid references public.comandas(id) on delete set null;
alter table public.pedidos
  add column if not exists venda_erro text;

create or replace function public.pedido_vira_venda(p_pedido uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  p       public.pedidos%rowtype;
  v_cli   uuid;
  v_com   uuid;
  v_total numeric;
begin
  select * into p from public.pedidos where id = p_pedido for update;
  if p.id is null or p.status <> 'entregue' or p.comanda_id is not null then
    return p.comanda_id;
  end if;

  -- A comanda pede uma ficha. A do pedido, ou a que der para achar/criar agora.
  v_cli := p.cliente_id;
  if v_cli is null then
    begin
      v_cli := public.ficha_do_cliente(p.salao_id, p.nome, p.telefone);
    exception when others then
      v_cli := null;
    end;
  end if;
  if v_cli is null then
    update public.pedidos
       set venda_erro = 'Não deu para criar a ficha do cliente; a venda não entrou no caixa.'
     where id = p.id;
    return null;
  end if;

  insert into public.comandas (salao_id, cliente_id, status, acrescimo)
       values (p.salao_id, v_cli, 'aberta', coalesce(p.taxa_entrega, 0))
    returning id into v_com;

  insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit)
  select v_com, 'produto', i.produto_id, i.nome, i.quantidade, i.preco
    from public.pedido_itens i
   where i.pedido_id = p.id
   order by i.ordem;

  select t.total into v_total from public.comandas_totais t where t.id = v_com;
  if coalesce(v_total, 0) > 0 then
    insert into public.pagamentos (comanda_id, forma, valor)
         values (v_com, case p.pagamento when 'cartao' then 'credito' else p.pagamento end,
                 round(v_total, 2));
  end if;
  update public.comandas set status = 'fechada', fechada_em = coalesce(p.entregue_em, now())
   where id = v_com;

  update public.pedidos
     set comanda_id = v_com, venda_erro = null,
         cliente_id = coalesce(cliente_id, v_cli)
   where id = p.id;
  return v_com;
end $$;
revoke all on function public.pedido_vira_venda(uuid) from public, anon, authenticated;

/* O gatilho: só na passagem para `entregue`, uma vez. Qualquer erro vira
   recado no próprio pedido, e a entrega segue. */
create or replace function public.pedido_entregue_vira_venda()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  begin
    perform public.pedido_vira_venda(new.id);
  exception when others then
    update public.pedidos set venda_erro = left('A venda não entrou no caixa: ' || sqlerrm, 300)
     where id = new.id;
  end;
  return null;
end $$;

drop trigger if exists pedido_entregue_vira_venda on public.pedidos;
create trigger pedido_entregue_vira_venda
  after update of status on public.pedidos
  for each row
  when (new.status = 'entregue' and old.status is distinct from 'entregue')
  execute function public.pedido_entregue_vira_venda();

-- ###########################################################################
-- ## 66_planos_pedihub.sql
-- ###########################################################################

-- ===========================================================================
-- 66_planos_pedihub.sql — os planos do PediHub
--
-- Sem comissão por pedido e sem limite de pedidos nos planos pagos: cobrar
-- por pedido pune quem vende mais, e "sem comissão" é o motivo de o
-- restaurante sair do aplicativo grande. O que cresce com o uso e custa de
-- verdade são as mensagens automáticas do WhatsApp (a Meta cobra por
-- mensagem) — por isso a diferença entre os planos está SÓ nelas.
--
--   Grátis        R$ 0       cardápio no link e até 50 pedidos por mês;
--                            sem caixa, relatórios nem mensagens automáticas
--   Essencial     R$ 97      tudo para vender, sem o WhatsApp automático:
--                            pedidos ilimitados, entrega, mesas, caixa,
--                            relatórios, cupons, a aparência do link, 1.000
--                            itens e 20.000 clientes
--   Profissional  R$ 147     o Essencial, igualzinho, + os avisos automáticos
--                            no WhatsApp (1.000 por mês)
--
-- "De pedidos não precisa de diversos planos: só o Grátis, o plano que usa
-- sem WhatsApp e o plano que usa com WhatsApp — que ainda não está pronto, mas
-- pode deixar os planos prontos" (28/11/2026). Por isso o Essencial ganhou os
-- limites do Profissional. O Crediário continua MÓDULO À PARTE (46): no
-- Essencial ele se contrata como adicional; no Profissional ele vem junto — e,
-- fora da venda na plataforma, não vale para ninguém. O Profissional fica PRONTO aqui; o
-- painel e a página de venda o mostram como "em breve", sem venda, até a conta
-- da Meta estar ligada (`WHATSAPP_AUTOMATICO_PRONTO`, no app.html).
--
-- Este arquivo pode ser colado de novo, sozinho, num banco já instalado: a
-- única função dele (o teto do Grátis) não é refeita por nenhum outro, e os
-- recursos são somados (||), não trocados — o que os módulos seguintes
-- puseram nos planos continua lá.
--
-- O Teste grátis (30 dias, tudo liberado) continua como era. Os planos do
-- salão (Básico, Dupla, Equipe, Restaurante grande) saem da vitrine: ficam
-- na tabela, desligados, para não quebrar assinatura antiga.
--
-- Os códigos ficam os que o sistema já usa (`individual` é o Essencial,
-- `time` é o Profissional): a cobrança, o cartão e o painel da plataforma
-- já sabem lidar com eles. Preço muda com um UPDATE (PRECOS.sql).
--
-- ⚠ ESTE PREÇO E O DO PRECOS.sql SÃO O MESMO, SEMPRE. Este arquivo entra no
-- 00_tudo e no 98_modulos, que são colados de novo a cada atualização, e grava
-- o preço toda vez. Um preço mudado só no PRECOS.sql voltaria sozinho na
-- colagem seguinte. Por isso preço muda nos DOIS arquivos juntos, e o
-- planos_pedihub.test.sql confere que eles dizem o mesmo. (Os preços eram
-- R$ 69,90 e R$ 119,90; desde 28/11/2026, R$ 97 e R$ 147.)
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

update public.planos set
  nome = 'Grátis', preco_mes = 0, ordem = 0, ativo = true,
  recursos = recursos || jsonb_build_object(
    'loja', true, 'max_produtos', 40, 'pedidos_mes', 50, 'max_clientes', 300,
    'caixa', false, 'relatorios', false, 'cupons', false, 'pacotes', false,
    'aparencia', false, 'crediario', false,
    'mensagens_mes', 0, 'lembrete_whatsapp', false)
 where codigo = 'gratuito';

update public.planos set
  nome = 'Essencial', preco_mes = 129.90, ordem = 2, ativo = true,
  recursos = (recursos - 'pedidos_mes') || jsonb_build_object(
    'loja', true, 'max_produtos', 1000, 'max_clientes', 20000,
    'caixa', true, 'relatorios', true, 'cupons', true, 'pacotes', false,
    'aparencia', true, 'crediario', false,
    'mensagens_mes', 0, 'lembrete_whatsapp', false)
 where codigo = 'individual';

update public.planos set
  nome = 'Profissional', preco_mes = 147.00, ordem = 3, ativo = true,
  recursos = (recursos - 'pedidos_mes') || jsonb_build_object(
    'loja', true, 'max_produtos', 1000, 'max_clientes', 20000,
    'caixa', true, 'relatorios', true, 'cupons', true, 'pacotes', false,
    'aparencia', true, 'crediario', true,
    'mensagens_mes', 1000, 'lembrete_whatsapp', true)
 where codigo = 'time';

-- O Essencial é o Profissional sem o WhatsApp automático (e sem o Crediário,
-- que é módulo à parte). Copiar daqui garante isso também para as chaves que
-- vieram do AgendaPro (o `max_servicos`, que era 50 num e 200 no outro) e para
-- as que um módulo futuro puser no Profissional.
update public.planos e
   set recursos = e.recursos || (t.recursos - 'mensagens_mes' - 'lembrete_whatsapp' - 'crediario')
  from public.planos t
 where e.codigo = 'individual' and t.codigo = 'time';

update public.planos set ativo = false
 where codigo in ('basico', 'duo', 'equipe', 'salao');

/* ── O LIMITE DO GRÁTIS: 50 PEDIDOS POR MÊS PELO LINK ─────────────────────
   Conferido no banco, na hora de gravar — a página não decide nada. Conta os
   pedidos do mês no horário do restaurante; cancelado também conta (senão o
   limite viraria um botão de "cancelar e pedir de novo"). Plano sem a chave
   `pedidos_mes` não tem limite. */
create or replace function public.pedidos_limite_do_plano()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_teto int; v_feitos int; v_inicio timestamptz; v_fuso text;
begin
  v_teto := public.recurso_num(new.salao_id, 'pedidos_mes');
  if v_teto is null then return new; end if;
  select coalesce(fuso, 'America/Sao_Paulo') into v_fuso from public.saloes where id = new.salao_id;
  v_inicio := date_trunc('month', now() at time zone v_fuso) at time zone v_fuso;
  select count(*) into v_feitos from public.pedidos
   where salao_id = new.salao_id and criado_em >= v_inicio;
  if v_feitos >= v_teto then
    raise exception 'Este restaurante chegou ao limite de pedidos pelo link neste mês. Faça o pedido pelo WhatsApp do restaurante.'
      using errcode = 'check_violation';
  end if;
  return new;
end $$;

drop trigger if exists pedidos_limite_do_plano on public.pedidos;
create trigger pedidos_limite_do_plano
  before insert on public.pedidos
  for each row execute function public.pedidos_limite_do_plano();

-- ###########################################################################
-- ## 67_complementos.sql
-- ###########################################################################

-- ===========================================================================
-- 67_complementos.sql — complementos e variações do cardápio
--
-- Sem isto, pizzaria, hamburgueria, açaí e marmita não montam o cardápio:
-- "Pizza grande" precisa de sabores (meio a meio), borda e adicionais;
-- "X-Burger" precisa de ponto da carne e extras. Cada item do cardápio
-- ganha GRUPOS de opções:
--
--   produto_grupos   "Tamanho", "Sabores", "Borda", "Adicionais"...
--                    min / max  quantas opções a pessoa escolhe (min 0 =
--                               opcional; min 1 max 1 = escolha obrigatória)
--                    regra      como as opções entram no preço:
--                                 soma   cada opção soma (adicionais)
--                                 maior  vale a mais cara (meio a meio,
--                                        o jeito mais comum de pizzaria)
--                                 media  a média das escolhidas
--   produto_opcoes   "Calabresa" R$ 0, "Catupiry" R$ 8, "Bacon" R$ 5...
--
-- ── ⚠ O PREÇO É DO BANCO, COMO SEMPRE ─────────────────────────────────────
-- A página manda QUAIS opções (os ids). O preço do item, a regra do meio a
-- meio, o mínimo e o máximo de cada grupo são conferidos aqui, no
-- `preco_com_opcoes()`. Uma opção de outro item, de outro restaurante ou
-- desligada é recusada.
--
-- ── O PEDIDO GUARDA A FOTOGRAFIA ─────────────────────────────────────────
-- `pedido_itens.nome` passa a levar as opções escritas ("Pizza grande —
-- ½ Calabresa, ½ Frango · Borda: Catupiry") e `preco` é o preço da unidade
-- já com elas. Assim o painel, a impressão, a mensagem, o acompanhamento da
-- cliente e a venda (65) mostram tudo sem mudar nada — e mudar o cardápio
-- amanhã não reescreve o pedido de hoje. A lista estruturada fica em
-- `pedido_itens.opcoes`.
--
-- Leitura e escrita só por funções: as tabelas não abrem para a tela.
-- Pode rodar mais de uma vez.
-- ===========================================================================

create table if not exists public.produto_grupos (
  id          uuid primary key default gen_random_uuid(),
  salao_id    uuid not null references public.saloes(id) on delete cascade,
  produto_id  uuid not null references public.produtos(id) on delete cascade,
  nome        text not null check (length(btrim(nome)) between 1 and 60),
  min         smallint not null default 0 check (min between 0 and 20),
  max         smallint not null default 1 check (max between 1 and 20),
  regra       text not null default 'soma' check (regra in ('soma', 'maior', 'media')),
  ordem       smallint not null default 1,
  check (min <= max)
);
create index if not exists ix_grupo_produto on public.produto_grupos(produto_id, ordem);

create table if not exists public.produto_opcoes (
  id        uuid primary key default gen_random_uuid(),
  grupo_id  uuid not null references public.produto_grupos(id) on delete cascade,
  salao_id  uuid not null references public.saloes(id) on delete cascade,
  nome      text not null check (length(btrim(nome)) between 1 and 60),
  preco     numeric(10,2) not null default 0 check (preco >= 0),
  ativo     boolean not null default true,
  ordem     smallint not null default 1
);
create index if not exists ix_opcao_grupo on public.produto_opcoes(grupo_id, ordem);

alter table public.produto_grupos enable row level security;
alter table public.produto_grupos force row level security;
alter table public.produto_opcoes enable row level security;
alter table public.produto_opcoes force row level security;
revoke all on public.produto_grupos from public, anon, authenticated;
revoke all on public.produto_opcoes from public, anon, authenticated;

alter table public.pedido_itens add column if not exists opcoes jsonb;

-- ---------------------------------------------------------------------------
-- 1) OS GRUPOS DE UM ITEM — para o cadastro do cardápio (equipe lê, gestão grava)
-- ---------------------------------------------------------------------------
create or replace function public.grupos_do_produto(p_produto uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', g.id, 'nome', g.nome, 'min', g.min, 'max', g.max, 'regra', g.regra,
           'opcoes', coalesce((select jsonb_agg(jsonb_build_object(
                         'id', o.id, 'nome', o.nome, 'preco', o.preco, 'ativo', o.ativo)
                         order by o.ordem, o.nome)
                       from public.produto_opcoes o where o.grupo_id = g.id), '[]'::jsonb))
         order by g.ordem, g.nome), '[]'::jsonb)
    from public.produto_grupos g
   where g.produto_id = p_produto
$$;

create or replace function public.opcoes_do_produto(p_produto uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_salao uuid;
begin
  select salao_id into v_salao from public.produtos where id = p_produto;
  if v_salao is null or not public.e_equipe(v_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  return public.grupos_do_produto(p_produto);
end $$;

/* Grava TODOS os grupos de um item de uma vez: o que veio substitui o que
   havia. Os ids que vierem e existirem são mantidos (o pedido antigo aponta
   para eles só como fotografia, então trocar não quebra nada). */
create or replace function public.salvar_opcoes_do_produto(p_produto uuid, p_grupos jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_salao uuid; g jsonb; o jsonb; v_grupo uuid; v_og smallint := 0; v_oo smallint;
  v_min int; v_max int; v_nome text;
begin
  select salao_id into v_salao from public.produtos where id = p_produto;
  if v_salao is null or not public.e_gestor(v_salao) then
    raise exception 'Só a gestão muda o cardápio.' using errcode = 'insufficient_privilege';
  end if;
  if p_grupos is null or jsonb_typeof(p_grupos) <> 'array' then
    raise exception 'Os complementos vieram num formato que não entendo.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_grupos) > 15 then
    raise exception 'No máximo 15 grupos de complementos por item.' using errcode = 'check_violation';
  end if;

  delete from public.produto_grupos where produto_id = p_produto;
  for g in select value from jsonb_array_elements(p_grupos) loop
    v_og := v_og + 1;
    v_nome := nullif(left(btrim(coalesce(g->>'nome', '')), 60), '');
    if v_nome is null then
      raise exception 'Dê um nome a cada grupo (por exemplo: Tamanho, Borda, Adicionais).'
        using errcode = 'check_violation';
    end if;
    if jsonb_typeof(g->'opcoes') <> 'array' or jsonb_array_length(g->'opcoes') = 0 then
      raise exception 'O grupo "%" está sem opções.', v_nome using errcode = 'check_violation';
    end if;
    if jsonb_array_length(g->'opcoes') > 60 then
      raise exception 'O grupo "%" tem opções demais (máximo 60).', v_nome using errcode = 'check_violation';
    end if;
    v_min := coalesce(nullif(g->>'min', '')::int, 0);
    v_max := coalesce(nullif(g->>'max', '')::int, 1);
    if v_min < 0 or v_max < 1 or v_min > v_max or v_max > 20 then
      raise exception 'No grupo "%", confira o mínimo e o máximo.', v_nome using errcode = 'check_violation';
    end if;
    if v_min > jsonb_array_length(g->'opcoes') then
      raise exception 'O grupo "%" pede mais escolhas do que tem opções.', v_nome using errcode = 'check_violation';
    end if;
    insert into public.produto_grupos (id, salao_id, produto_id, nome, min, max, regra, ordem)
    values (coalesce(nullif(g->>'id', '')::uuid, gen_random_uuid()), v_salao, p_produto, v_nome,
            v_min, v_max,
            case when g->>'regra' in ('soma', 'maior', 'media') then g->>'regra' else 'soma' end,
            v_og)
    returning id into v_grupo;
    v_oo := 0;
    for o in select value from jsonb_array_elements(g->'opcoes') loop
      v_oo := v_oo + 1;
      if nullif(btrim(coalesce(o->>'nome', '')), '') is null then
        raise exception 'No grupo "%", uma opção está sem nome.', v_nome using errcode = 'check_violation';
      end if;
      if coalesce(o->>'preco', '0') !~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'No grupo "%", confira o preço de "%".', v_nome, o->>'nome'
          using errcode = 'check_violation';
      end if;
      insert into public.produto_opcoes (id, grupo_id, salao_id, nome, preco, ativo, ordem)
      values (coalesce(nullif(o->>'id', '')::uuid, gen_random_uuid()), v_grupo, v_salao,
              left(btrim(o->>'nome'), 60),
              replace(coalesce(nullif(o->>'preco', ''), '0'), ',', '.')::numeric,
              coalesce((o->>'ativo')::boolean, true), v_oo);
    end loop;
  end loop;
  return public.grupos_do_produto(p_produto);
end $$;

-- ---------------------------------------------------------------------------
-- 2) O CARDÁPIO DO LINK — os grupos de cada item à venda (público)
-- ---------------------------------------------------------------------------
create or replace function public.opcoes_da_casa(p_slug text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(pr.id, public.grupos_do_produto(pr.id)), '{}'::jsonb)
    from public.saloes s
    join public.produtos pr on pr.salao_id = s.id and pr.ativo and pr.venda_online
   where s.slug = p_slug and s.status = 'ativo'
     and exists (select 1 from public.produto_grupos g where g.produto_id = pr.id)
$$;

-- ---------------------------------------------------------------------------
-- 3) O PREÇO DE UM ITEM COM AS OPÇÕES — a única conta, no banco
-- ---------------------------------------------------------------------------
create or replace function public.preco_com_opcoes(p_produto uuid, p_base numeric, p_opcoes jsonb)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  g       record;
  v_ids   uuid[];
  v_sel   record;
  v_preco numeric := coalesce(p_base, 0);
  v_partes text[] := '{}';
  v_lista jsonb := '[]'::jsonb;
  v_txt   text;
  v_frac  text;
begin
  if p_opcoes is not null and jsonb_typeof(p_opcoes) <> 'array' then
    raise exception 'As opções do item vieram num formato que não entendo.' using errcode = 'check_violation';
  end if;
  begin
    select coalesce(array_agg(distinct x::uuid), '{}') into v_ids
      from jsonb_array_elements_text(coalesce(p_opcoes, '[]'::jsonb)) x;
  exception when others then
    raise exception 'Uma das opções do item não existe mais. Confira o pedido.' using errcode = 'check_violation';
  end;

  -- Toda opção escolhida tem de ser deste item e estar ligada.
  if exists (select 1 from unnest(v_ids) i
              where not exists (select 1 from public.produto_opcoes o
                                  join public.produto_grupos gg on gg.id = o.grupo_id
                                 where o.id = i and gg.produto_id = p_produto and o.ativo)) then
    raise exception 'Uma das opções escolhidas não está mais disponível. Confira o pedido.'
      using errcode = 'check_violation';
  end if;

  for g in select * from public.produto_grupos where produto_id = p_produto order by ordem, nome loop
    select count(*) as n, coalesce(sum(o.preco), 0) as soma, coalesce(max(o.preco), 0) as maior,
           coalesce(avg(o.preco), 0) as media,
           string_agg(o.nome, ', ' order by o.ordem, o.nome) as nomes,
           array_agg(o.nome order by o.ordem, o.nome) as lista
      into v_sel
      from public.produto_opcoes o where o.grupo_id = g.id and o.id = any(v_ids);
    if v_sel.n < g.min then
      raise exception '%', case when g.min = 1 then format('Escolha %s.', lower(g.nome))
                                else format('Em "%s", escolha pelo menos %s.', g.nome, g.min) end
        using errcode = 'check_violation';
    end if;
    if v_sel.n > g.max then
      raise exception 'Em "%", escolha no máximo %.', g.nome, g.max using errcode = 'check_violation';
    end if;
    if v_sel.n = 0 then continue; end if;

    v_preco := v_preco + round(case g.regra when 'maior' then v_sel.maior
                                            when 'media' then v_sel.media
                                            else v_sel.soma end, 2);
    -- Meio a meio: "½ Calabresa, ½ Frango" (um terço, um quarto...).
    if g.regra <> 'soma' and v_sel.n > 1 then
      v_frac := case v_sel.n when 2 then '½' when 3 then '⅓' when 4 then '¼' else '1/' || v_sel.n end;
      select string_agg(v_frac || ' ' || n, ', ') into v_txt from unnest(v_sel.lista) n;
    else
      v_txt := v_sel.nomes;
    end if;
    v_partes := v_partes || (g.nome || ': ' || v_txt);
    v_lista := v_lista || jsonb_build_object('grupo', g.nome, 'opcoes', to_jsonb(v_sel.lista));
  end loop;

  return jsonb_build_object('preco', round(v_preco, 2),
                            'texto', array_to_string(v_partes, ' · '),
                            'opcoes', v_lista);
end $$;

-- ---------------------------------------------------------------------------
-- 4) FAZER O PEDIDO — a versão com as opções mora no 68_cupom_no_pedido.sql,
--    que acrescenta o cupom. Uma definição só, no arquivo de número maior.
-- ---------------------------------------------------------------------------

revoke all on function public.grupos_do_produto(uuid) from public, anon, authenticated;
revoke all on function public.opcoes_do_produto(uuid) from public, anon;
grant execute on function public.opcoes_do_produto(uuid) to authenticated;
revoke all on function public.salvar_opcoes_do_produto(uuid, jsonb) from public, anon;
grant execute on function public.salvar_opcoes_do_produto(uuid, jsonb) to authenticated;
revoke all on function public.opcoes_da_casa(text) from public;
grant execute on function public.opcoes_da_casa(text) to anon, authenticated;
revoke all on function public.preco_com_opcoes(uuid, numeric, jsonb) from public, anon, authenticated;

-- ###########################################################################
-- ## 68_cupom_no_pedido.sql
-- ###########################################################################

-- ===========================================================================
-- 68_cupom_no_pedido.sql — o cupom de desconto no pedido do restaurante
--
-- O cupom (34_cupons) nasceu para o agendamento e a loja do salão, e calcula
-- o desconto sobre o preço do CADASTRO do produto. No pedido do restaurante
-- o item tem complementos (67): a pizza de base R$ 0 custa R$ 88 com os
-- sabores. Então o cupom do pedido vale sobre o SUBTOTAL que o banco
-- calculou, com as mesmas regras do cupom de sempre — ativo, validade,
-- limite de usos, um por cliente (pelo WhatsApp) — e nunca sobre a taxa de
-- entrega.
--
--   · pedidos ganha `cupom_codigo` e `desconto`; total = subtotal − desconto
--     + entrega; o mínimo do pedido conta ANTES do desconto;
--   · o uso fica em `cupom_usos` com o pedido; pedido CANCELADO devolve o uso
--     (não conta no limite nem no "um por cliente");
--   · a venda (65) leva o desconto para a comanda — caixa e relatórios batem;
--   · no PediHub todo cupom vale para pedido: o gatilho marca vale_produtos.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

alter table public.pedidos add column if not exists cupom_codigo text;
alter table public.pedidos add column if not exists desconto numeric(10,2) not null default 0
  check (desconto >= 0);
alter table public.cupom_usos add column if not exists pedido_id uuid
  references public.pedidos(id) on delete cascade;

/* No PediHub o cupom é de pedido. Quem cria pelo painel nem vê a escolha. */
create or replace function public.cupom_vale_pedido()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.vale_produtos := true;
  return new;
end $$;
drop trigger if exists cupom_vale_pedido on public.cupons;
create trigger cupom_vale_pedido before insert or update on public.cupons
  for each row execute function public.cupom_vale_pedido();
update public.cupons set vale_produtos = true where not vale_produtos;

-- ---------------------------------------------------------------------------
-- 1) A CONTA DO CUPOM NO PEDIDO
--    p_tel nulo = prévia (não pergunta "esse número já usou?", que seria uma
--    porta para descobrir quem é cliente de quem).
-- ---------------------------------------------------------------------------
create or replace function public.cupom_do_pedido(
  p_salao uuid, p_codigo text, p_subtotal numeric, p_tel text, p_travar boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c      public.cupons%rowtype;
  v_cod  text := upper(regexp_replace(coalesce(p_codigo, ''), '\s', '', 'g'));
  v_tel  text := nullif(public.telefone_nacional(p_tel), '');
  v_hoje date;
  v_usos int;
  v_desc numeric(10,2);
begin
  if not coalesce(public.recurso_bool(p_salao, 'cupons'), false) then
    return jsonb_build_object('motivo', 'Este restaurante não está aceitando cupons agora.');
  end if;
  if v_cod = '' then
    return jsonb_build_object('motivo', 'Digite o código do cupom.');
  end if;
  select * into c from public.cupons x where x.salao_id = p_salao and x.codigo = v_cod and x.ativo;
  if not found then
    return jsonb_build_object('motivo', 'Cupom não encontrado. Confira as letras e os números.');
  end if;
  if p_travar then perform 1 from public.cupons x where x.id = c.id for update; end if;

  select (now() at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date into v_hoje
    from public.saloes s where s.id = p_salao;
  if c.inicio is not null and v_hoje < c.inicio then
    return jsonb_build_object('motivo', 'Este cupom começa a valer em ' || to_char(c.inicio, 'DD/MM/YYYY') || '.');
  end if;
  if c.fim is not null and v_hoje > c.fim then
    return jsonb_build_object('motivo', 'Este cupom venceu em ' || to_char(c.fim, 'DD/MM/YYYY') || '.');
  end if;

  -- Os usos que contam: os de pedido não cancelado (e os antigos, sem pedido).
  if c.limite_total is not null then
    select count(*) into v_usos from public.cupom_usos u
      left join public.pedidos pe on pe.id = u.pedido_id
     where u.cupom_id = c.id and (u.pedido_id is null or pe.status <> 'cancelado');
    if v_usos >= c.limite_total then
      return jsonb_build_object('motivo', 'Este cupom já foi usado o máximo de vezes.');
    end if;
  end if;
  if c.um_por_cliente and v_tel is not null and exists (
       select 1 from public.cupom_usos u left join public.pedidos pe on pe.id = u.pedido_id
        where u.cupom_id = c.id and u.telefone = v_tel
          and (u.pedido_id is null or pe.status <> 'cancelado')) then
    return jsonb_build_object('motivo', 'Você já usou este cupom.');
  end if;

  if coalesce(p_subtotal, 0) <= 0 then
    return jsonb_build_object('motivo', 'Escolha os itens antes de usar o cupom.');
  end if;
  v_desc := case when c.tipo = 'pct' then round(p_subtotal * c.valor / 100, 2)
                 else least(c.valor, p_subtotal) end;
  return jsonb_build_object('cupom_id', c.id, 'codigo', c.codigo, 'desconto', v_desc,
    'rotulo', case when c.tipo = 'pct'
                then replace(trim(trailing '.' from trim(trailing '0' from c.valor::text)), '.', ',') || '%'
                else 'R$ ' || replace(to_char(c.valor, 'FM999999990.00'), '.', ',') end,
    'motivo', null);
end $$;

-- A prévia, para o link: pelo apelido, sem telefone, e sem o id do cupom.
create or replace function public.cupom_do_pedido_previa(p_slug text, p_codigo text, p_subtotal numeric)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_salao uuid; r jsonb;
begin
  select id into v_salao from public.saloes where slug = p_slug and status = 'ativo';
  if v_salao is null then return jsonb_build_object('motivo', 'Estabelecimento não encontrado.'); end if;
  r := public.cupom_do_pedido(v_salao, p_codigo, p_subtotal, null, false);
  return r - 'cupom_id';
end $$;

/* O link pergunta se vale mostrar o campo "Tem cupom?". */
create or replace function public.casa_tem_cupom(p_slug text)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(public.recurso_bool(s.id, 'cupons'), false) and exists (
           select 1 from public.cupons c
            where c.salao_id = s.id and c.ativo
              and (c.fim is null or c.fim >= (now() at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date))
    from public.saloes s where s.slug = p_slug and s.status = 'ativo'
$$;

-- ---------------------------------------------------------------------------
-- 2) A VENDA LEVA O DESCONTO (a função do 65, com a linha do desconto)
-- ---------------------------------------------------------------------------
create or replace function public.pedido_vira_venda(p_pedido uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  p       public.pedidos%rowtype;
  v_cli   uuid;
  v_com   uuid;
  v_total numeric;
begin
  select * into p from public.pedidos where id = p_pedido for update;
  if p.id is null or p.status <> 'entregue' or p.comanda_id is not null then
    return p.comanda_id;
  end if;

  -- A comanda pede uma ficha. A do pedido, ou a que der para achar/criar agora.
  v_cli := p.cliente_id;
  if v_cli is null then
    begin
      v_cli := public.ficha_do_cliente(p.salao_id, p.nome, p.telefone);
    exception when others then
      v_cli := null;
    end;
  end if;
  if v_cli is null then
    update public.pedidos
       set venda_erro = 'Não deu para criar a ficha do cliente; a venda não entrou no caixa.'
     where id = p.id;
    return null;
  end if;

  insert into public.comandas (salao_id, cliente_id, status, acrescimo, desconto, desconto_motivo)
       values (p.salao_id, v_cli, 'aberta', coalesce(p.taxa_entrega, 0), coalesce(p.desconto, 0),
               case when coalesce(p.desconto, 0) > 0 then 'Cupom ' || coalesce(p.cupom_codigo, '') end)
    returning id into v_com;

  insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit)
  select v_com, 'produto', i.produto_id, i.nome, i.quantidade, i.preco
    from public.pedido_itens i
   where i.pedido_id = p.id
   order by i.ordem;

  select t.total into v_total from public.comandas_totais t where t.id = v_com;
  if coalesce(v_total, 0) > 0 then
    insert into public.pagamentos (comanda_id, forma, valor)
         values (v_com, case p.pagamento when 'cartao' then 'credito' else p.pagamento end,
                 round(v_total, 2));
  end if;
  update public.comandas set status = 'fechada', fechada_em = coalesce(p.entregue_em, now())
   where id = v_com;

  update public.pedidos
     set comanda_id = v_com, venda_erro = null,
         cliente_id = coalesce(cliente_id, v_cli)
   where id = p.id;
  return v_com;
end $$;

-- ---------------------------------------------------------------------------
-- 3) FAZER O PEDIDO — o do 37, com as opções de cada item (67) e o cupom
-- ---------------------------------------------------------------------------
create or replace function public.fazer_pedido(p_slug text, p_pedido jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s          public.saloes;
  c          jsonb;
  v_nome     text;
  v_tel      text;
  v_modo     text;
  v_end      jsonb;
  v_bairro   text;
  v_taxa     numeric(10,2) := 0;
  v_pag      text;
  v_troco    numeric(10,2);
  v_obs      text;
  v_subtotal numeric(10,2) := 0;
  v_total    numeric(10,2);
  v_cliente  uuid;
  v_pedido   uuid;
  v_numero   bigint;
  v_token    uuid;
  v_ordem    smallint := 0;
  v_qtd      int;
  v_item     jsonb;
  v_calc     jsonb;
  v_linhas   jsonb := '[]'::jsonb;
  v_cod      text;
  v_cupom    jsonb;
  v_desc     numeric(10,2) := 0;
  pr         record;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
  if s.id is null then
    raise exception 'Estabelecimento não encontrado.' using errcode = 'no_data_found';
  end if;
  if s.tipo <> 'restaurante' then
    raise exception 'Este estabelecimento não recebe pedidos pelo link.'
      using errcode = 'check_violation';
  end if;
  if not coalesce(public.recurso_bool(s.id, 'loja'), false) then
    raise exception 'Os pedidos pelo link não estão disponíveis para este estabelecimento agora.'
      using errcode = 'check_violation';
  end if;
  c := public.cfg_pedidos(s.id);
  if not (c->>'aceitando')::boolean then
    raise exception 'O % não está recebendo pedidos agora.', s.nome
      using errcode = 'check_violation';
  end if;
  if not public.aberto_agora(s.id) then
    raise exception 'O % está fechado agora. Os pedidos voltam quando abrir.', s.nome
      using errcode = 'check_violation';
  end if;

  v_nome := nullif(left(btrim(coalesce(p_pedido->>'nome', '')), 80), '');
  v_tel  := public.so_digitos(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  if v_tel is null or length(v_tel) < 10 or length(v_tel) > 13 then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;

  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
  if not (c->>v_modo)::boolean then
    raise exception '%', case v_modo when 'entrega' then 'Este estabelecimento não faz entrega — só retirada.'
                                     else 'Este estabelecimento não faz retirada — só entrega.' end
      using errcode = 'check_violation';
  end if;

  if v_modo = 'entrega' then
    v_end := case when jsonb_typeof(p_pedido->'endereco') = 'object' then p_pedido->'endereco' else '{}'::jsonb end;
    v_end := jsonb_build_object(
      'rua',         nullif(left(btrim(coalesce(v_end->>'rua', '')), 120), ''),
      'numero',      nullif(left(btrim(coalesce(v_end->>'numero', '')), 20), ''),
      'complemento', nullif(left(btrim(coalesce(v_end->>'complemento', '')), 80), ''),
      'bairro',      nullif(left(btrim(coalesce(v_end->>'bairro', '')), 80), ''),
      'referencia',  nullif(left(btrim(coalesce(v_end->>'referencia', '')), 120), ''));
    if v_end->>'rua' is null or v_end->>'numero' is null or v_end->>'bairro' is null then
      raise exception 'Para entregar, preencha a rua, o número e o bairro.'
        using errcode = 'check_violation';
    end if;
    v_bairro := v_end->>'bairro';
    if jsonb_array_length(c->'taxas') > 0 then
      select (t->>'taxa')::numeric, t->>'bairro' into v_taxa, v_bairro
        from jsonb_array_elements(c->'taxas') t
       where public.virar_slug(t->>'bairro') = public.virar_slug(v_end->>'bairro')
       limit 1;
      if not found then
        raise exception 'O % não entrega no bairro %.', s.nome, v_end->>'bairro'
          using errcode = 'check_violation';
      end if;
      v_end := v_end || jsonb_build_object('bairro', v_bairro);
    else
      v_taxa := (c->>'taxaPadrao')::numeric;
    end if;
  end if;

  v_pag := p_pedido->>'pagamento';
  if v_pag is null or not (c->'pagamentos') ? v_pag then
    raise exception 'Escolha como vai pagar.' using errcode = 'check_violation';
  end if;
  v_obs := nullif(left(btrim(coalesce(p_pedido->>'observacao', '')), 300), '');

  if jsonb_typeof(p_pedido->'itens') <> 'array' or jsonb_array_length(p_pedido->'itens') = 0 then
    raise exception 'O pedido está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_pedido->'itens') > 50 then
    raise exception 'Itens demais num pedido só.' using errcode = 'check_violation';
  end if;

  if (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.telefone = v_tel and p.status = 'recebido') >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;

  -- O preço de cada item sai do cadastro — agora com as opções (67).
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    select pr2.id, pr2.nome, pr2.preco, pr2.preco_visivel into pr
      from public.produtos pr2
     where pr2.id::text = coalesce(v_item->>'produto', '') and pr2.salao_id = s.id
       and pr2.ativo and pr2.venda_online;
    if pr.id is null then
      raise exception 'Um dos itens saiu do cardápio. Confira o pedido.'
        using errcode = 'check_violation';
    end if;
    if not pr.preco_visivel then
      raise exception 'O item % está sem preço no cardápio e não pode ser pedido pelo link.', pr.nome
        using errcode = 'check_violation';
    end if;
    begin
      v_calc := public.preco_com_opcoes(pr.id, pr.preco, v_item->'opcoes');
    exception when check_violation then
      raise exception '%: %', pr.nome, sqlerrm using errcode = 'check_violation';
    end;
    v_subtotal := v_subtotal + (v_calc->>'preco')::numeric * v_qtd;
    v_linhas := v_linhas || jsonb_build_object(
      'produto', pr.id,
      'nome', left(pr.nome || coalesce(' — ' || nullif(v_calc->>'texto', ''), ''), 400),
      'preco', (v_calc->>'preco')::numeric, 'quantidade', v_qtd,
      'opcoes', case when jsonb_array_length(v_calc->'opcoes') > 0 then v_calc->'opcoes' end,
      'observacao', nullif(left(btrim(coalesce(v_item->>'observacao', '')), 160), ''));
  end loop;

  if v_subtotal < (c->>'minimo')::numeric then
    raise exception 'O pedido mínimo é de %.', public.reais((c->>'minimo')::numeric)
      using errcode = 'check_violation';
  end if;
  /* O cupom (68): sobre o subtotal dos itens, nunca sobre a entrega. O
     mínimo do pedido é conferido ANTES do desconto, como em todo delivery. */
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
  v_total := v_subtotal - v_desc + v_taxa;

  if v_pag = 'dinheiro' and coalesce(p_pedido->>'troco', '') <> '' then
    if not (p_pedido->>'troco') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
      raise exception 'Confira o valor do troco.' using errcode = 'check_violation';
    end if;
    v_troco := replace(p_pedido->>'troco', ',', '.')::numeric;
    if v_troco < v_total then
      raise exception 'O troco precisa ser para um valor maior que o total (%).', public.reais(v_total)
        using errcode = 'check_violation';
    end if;
  end if;

  begin
    v_cliente := public.ficha_do_cliente(s.id, v_nome, v_tel);
  exception when others then
    v_cliente := null;
  end;

  v_numero := public.proximo_numero(s.id, 'pedido');
  insert into public.pedidos
    (salao_id, numero, cliente_id, nome, telefone, tipo_entrega, endereco, bairro,
     subtotal, taxa_entrega, total, pagamento, troco_para, observacao, cupom_codigo, desconto)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' end, v_desc)
  returning id, token into v_pedido, v_token;

  if v_cupom is not null then
    insert into public.cupom_usos (cupom_id, salao_id, origem, telefone, desconto, pedido_id)
         values ((v_cupom->>'cupom_id')::uuid, s.id, 'produtos',
                 nullif(public.telefone_nacional(v_tel), ''), v_desc, v_pedido);
  end if;

  for v_item in select value from jsonb_array_elements(v_linhas) loop
    v_ordem := v_ordem + 1;
    insert into public.pedido_itens (pedido_id, produto_id, nome, preco, quantidade, observacao, ordem, opcoes)
    values (v_pedido, (v_item->>'produto')::uuid, v_item->>'nome', (v_item->>'preco')::numeric,
            (v_item->>'quantidade')::int, v_item->>'observacao', v_ordem,
            case when jsonb_typeof(v_item->'opcoes') = 'array' then v_item->'opcoes' end);
  end loop;

  if (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;

  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'status', 'recebido');
end $$;


-- ---------------------------------------------------------------------------
-- 4) O PAINEL VÊ O CUPOM (a lista do 37, com o desconto)
-- ---------------------------------------------------------------------------
create or replace function public.pedidos_da_loja(p_salao uuid, p_horas int default 24)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', p.id, 'numero', p.numero, 'status', p.status,
             'nome', p.nome, 'telefone', p.telefone, 'entrega', p.tipo_entrega,
             'endereco', p.endereco, 'bairro', p.bairro,
             'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
             'desconto', p.desconto, 'cupom', p.cupom_codigo, 'vendaErro', p.venda_erro,
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;

revoke all on function public.cupom_do_pedido(uuid, text, numeric, text, boolean) from public, anon, authenticated;
revoke all on function public.cupom_do_pedido_previa(text, text, numeric) from public;
grant execute on function public.cupom_do_pedido_previa(text, text, numeric) to anon, authenticated;
revoke all on function public.casa_tem_cupom(text) from public;
grant execute on function public.casa_tem_cupom(text) to anon, authenticated;
revoke all on function public.pedido_vira_venda(uuid) from public, anon, authenticated;
revoke all on function public.fazer_pedido(text, jsonb) from public;
grant execute on function public.fazer_pedido(text, jsonb) to anon, authenticated;
revoke all on function public.pedidos_da_loja(uuid, int) from public, anon;
grant execute on function public.pedidos_da_loja(uuid, int) to authenticated;

-- ###########################################################################
-- ## 69_esgotado.sql
-- ###########################################################################

-- ===========================================================================
-- 69_esgotado.sql — marcar "esgotado" com um toque, por qualquer um da equipe
--
-- Editar o cardápio é da gestão (02_rls, prod_gerir). Mas quem vê a massa
-- acabar é a cozinha e o balcão, no meio do movimento — e não dá para
-- esperar o dono. Esta função muda UMA coisa, a disponibilidade do item
-- (`produtos.ativo`), e deixa toda a equipe fazê-lo. Preço, nome e o resto
-- continuam só da gestão.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================
create or replace function public.marcar_esgotado(p_produto uuid, p_esgotado boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_salao uuid;
begin
  select salao_id into v_salao from public.produtos where id = p_produto;
  if v_salao is null or not public.e_equipe(v_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  update public.produtos set ativo = not coalesce(p_esgotado, false) where id = p_produto;
  return jsonb_build_object('ok', true, 'ativo', not coalesce(p_esgotado, false));
end $$;
revoke all on function public.marcar_esgotado(uuid, boolean) from public, anon;
grant execute on function public.marcar_esgotado(uuid, boolean) to authenticated;

-- ###########################################################################
-- ## 70_pedido_balcao.sql
-- ###########################################################################

-- ===========================================================================
-- 70_pedido_balcao.sql — o pedido lançado pela equipe (telefone e balcão)
--
-- Muito pedido não chega pelo link: o cliente liga, ou pede no caixa. Sem
-- isto, esse pedido não entra na tela de Pedidos, não sai na impressão da
-- cozinha e não vira venda (65). Agora a mesma conta serve às duas portas:
--
--   registrar_pedido()  o núcleo: itens com complementos (67), cupom (68),
--                       entrega com taxa, troco, a ficha do cliente;
--   fazer_pedido()      a porta do LINK, aberta a qualquer um: confere se
--                       está aberto e recebendo, o mínimo, as formas de
--                       pagamento da casa e os limites contra pedido falso;
--   lancar_pedido()     a porta da EQUIPE: sem essas travas (quem lança
--                       sabe o que está fazendo), telefone opcional, taxa
--                       combinada na hora, item fora do link vale, e o
--                       pedido já nasce "em preparo".
--
-- `pedidos.origem` diz por onde veio: link, telefone, balcão (ou mesa).
-- Pode rodar mais de uma vez.
-- ===========================================================================

alter table public.pedidos add column if not exists origem text not null default 'link';
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'pedidos_origem_check') then
    alter table public.pedidos add constraint pedidos_origem_check
      check (origem in ('link', 'telefone', 'balcao', 'mesa'));
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 1) O NÚCLEO — o pedido do 37 com opções (67) e cupom (68), para as duas portas
-- ---------------------------------------------------------------------------
create or replace function public.registrar_pedido(p_salao uuid, p_pedido jsonb, p_origem text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s          public.saloes;
  c          jsonb;
  v_nome     text;
  v_tel      text;
  v_modo     text;
  v_end      jsonb;
  v_bairro   text;
  v_taxa     numeric(10,2) := 0;
  v_pag      text;
  v_troco    numeric(10,2);
  v_obs      text;
  v_subtotal numeric(10,2) := 0;
  v_total    numeric(10,2);
  v_cliente  uuid;
  v_pedido   uuid;
  v_numero   bigint;
  v_token    uuid;
  v_ordem    smallint := 0;
  v_qtd      int;
  v_item     jsonb;
  v_calc     jsonb;
  v_linhas   jsonb := '[]'::jsonb;
  v_cod      text;
  v_cupom    jsonb;
  v_desc     numeric(10,2) := 0;
  pr         record;
  v_link     boolean := coalesce(p_origem, 'link') = 'link';
begin
  select * into s from public.saloes where id = p_salao and status = 'ativo';
  if s.id is null then
    raise exception 'Estabelecimento não encontrado.' using errcode = 'no_data_found';
  end if;
  if s.tipo <> 'restaurante' then
    raise exception 'Este estabelecimento não recebe pedidos pelo link.'
      using errcode = 'check_violation';
  end if;
  if not coalesce(public.recurso_bool(s.id, 'loja'), false) then
    raise exception 'Os pedidos pelo link não estão disponíveis para este estabelecimento agora.'
      using errcode = 'check_violation';
  end if;
  c := public.cfg_pedidos(s.id);
  if v_link and not (c->>'aceitando')::boolean then
    raise exception 'O % não está recebendo pedidos agora.', s.nome
      using errcode = 'check_violation';
  end if;
  if v_link and not public.aberto_agora(s.id) then
    raise exception 'O % está fechado agora. Os pedidos voltam quando abrir.', s.nome
      using errcode = 'check_violation';
  end if;

  v_nome := nullif(left(btrim(coalesce(p_pedido->>'nome', '')), 80), '');
  v_tel  := public.so_digitos(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  -- No balcão o telefone é opcional (quem pede no caixa não precisa dar).
  if (v_link or v_tel is not null) and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');

  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
  if v_link and not (c->>v_modo)::boolean then
    raise exception '%', case v_modo when 'entrega' then 'Este estabelecimento não faz entrega — só retirada.'
                                     else 'Este estabelecimento não faz retirada — só entrega.' end
      using errcode = 'check_violation';
  end if;

  if v_modo = 'entrega' then
    v_end := case when jsonb_typeof(p_pedido->'endereco') = 'object' then p_pedido->'endereco' else '{}'::jsonb end;
    v_end := jsonb_build_object(
      'rua',         nullif(left(btrim(coalesce(v_end->>'rua', '')), 120), ''),
      'numero',      nullif(left(btrim(coalesce(v_end->>'numero', '')), 20), ''),
      'complemento', nullif(left(btrim(coalesce(v_end->>'complemento', '')), 80), ''),
      'bairro',      nullif(left(btrim(coalesce(v_end->>'bairro', '')), 80), ''),
      'referencia',  nullif(left(btrim(coalesce(v_end->>'referencia', '')), 120), ''));
    if v_end->>'rua' is null or v_end->>'numero' is null or v_end->>'bairro' is null then
      raise exception 'Para entregar, preencha a rua, o número e o bairro.'
        using errcode = 'check_violation';
    end if;
    v_bairro := v_end->>'bairro';
    if jsonb_array_length(c->'taxas') > 0 then
      select (t->>'taxa')::numeric, t->>'bairro' into v_taxa, v_bairro
        from jsonb_array_elements(c->'taxas') t
       where public.virar_slug(t->>'bairro') = public.virar_slug(v_end->>'bairro')
       limit 1;
      if not found then
        if v_link then
          raise exception 'O % não entrega no bairro %.', s.nome, v_end->>'bairro'
            using errcode = 'check_violation';
        end if;
        v_taxa := 0;
        v_bairro := v_end->>'bairro';
      end if;
      v_end := v_end || jsonb_build_object('bairro', v_bairro);
    else
      v_taxa := (c->>'taxaPadrao')::numeric;
    end if;
    -- No balcão a taxa pode ser combinada na hora, e vale a digitada.
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;

  v_pag := p_pedido->>'pagamento';
  if v_pag is null or (v_link and not (c->'pagamentos') ? v_pag)
     or v_pag not in ('pix', 'dinheiro', 'cartao') then
    raise exception 'Escolha como vai pagar.' using errcode = 'check_violation';
  end if;
  v_obs := nullif(left(btrim(coalesce(p_pedido->>'observacao', '')), 300), '');

  if jsonb_typeof(p_pedido->'itens') <> 'array' or jsonb_array_length(p_pedido->'itens') = 0 then
    raise exception 'O pedido está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_pedido->'itens') > 50 then
    raise exception 'Itens demais num pedido só.' using errcode = 'check_violation';
  end if;

  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.telefone = v_tel and p.status = 'recebido') >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;

  -- O preço de cada item sai do cadastro — agora com as opções (67).
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    select pr2.id, pr2.nome, pr2.preco, pr2.preco_visivel into pr
      from public.produtos pr2
     where pr2.id::text = coalesce(v_item->>'produto', '') and pr2.salao_id = s.id
       and pr2.ativo and (pr2.venda_online or not v_link);
    if pr.id is null then
      raise exception 'Um dos itens saiu do cardápio. Confira o pedido.'
        using errcode = 'check_violation';
    end if;
    if v_link and not pr.preco_visivel then
      raise exception 'O item % está sem preço no cardápio e não pode ser pedido pelo link.', pr.nome
        using errcode = 'check_violation';
    end if;
    begin
      v_calc := public.preco_com_opcoes(pr.id, pr.preco, v_item->'opcoes');
    exception when check_violation then
      raise exception '%: %', pr.nome, sqlerrm using errcode = 'check_violation';
    end;
    v_subtotal := v_subtotal + (v_calc->>'preco')::numeric * v_qtd;
    v_linhas := v_linhas || jsonb_build_object(
      'produto', pr.id,
      'nome', left(pr.nome || coalesce(' — ' || nullif(v_calc->>'texto', ''), ''), 400),
      'preco', (v_calc->>'preco')::numeric, 'quantidade', v_qtd,
      'opcoes', case when jsonb_array_length(v_calc->'opcoes') > 0 then v_calc->'opcoes' end,
      'observacao', nullif(left(btrim(coalesce(v_item->>'observacao', '')), 160), ''));
  end loop;

  if v_link and v_subtotal < (c->>'minimo')::numeric then
    raise exception 'O pedido mínimo é de %.', public.reais((c->>'minimo')::numeric)
      using errcode = 'check_violation';
  end if;
  /* O cupom (68): sobre o subtotal dos itens, nunca sobre a entrega. O
     mínimo do pedido é conferido ANTES do desconto, como em todo delivery. */
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
  v_total := v_subtotal - v_desc + v_taxa;

  if v_pag = 'dinheiro' and coalesce(p_pedido->>'troco', '') <> '' then
    if not (p_pedido->>'troco') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
      raise exception 'Confira o valor do troco.' using errcode = 'check_violation';
    end if;
    v_troco := replace(p_pedido->>'troco', ',', '.')::numeric;
    if v_troco < v_total then
      raise exception 'O troco precisa ser para um valor maior que o total (%).', public.reais(v_total)
        using errcode = 'check_violation';
    end if;
  end if;

  if v_tel <> '' then
    begin
      v_cliente := public.ficha_do_cliente(s.id, v_nome, v_tel);
    exception when others then
      v_cliente := null;
    end;
  end if;

  v_numero := public.proximo_numero(s.id, 'pedido');
  insert into public.pedidos
    (salao_id, numero, cliente_id, nome, telefone, tipo_entrega, endereco, bairro,
     subtotal, taxa_entrega, total, pagamento, troco_para, observacao, cupom_codigo, desconto,
     origem, status, aceito_em)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' end, v_desc,
          coalesce(p_origem, 'link'),
          case when v_link then 'recebido' else 'em_preparo' end,
          case when v_link then null else now() end)
  returning id, token into v_pedido, v_token;

  if v_cupom is not null then
    insert into public.cupom_usos (cupom_id, salao_id, origem, telefone, desconto, pedido_id)
         values ((v_cupom->>'cupom_id')::uuid, s.id, 'produtos',
                 nullif(public.telefone_nacional(nullif(v_tel, '')), ''), v_desc, v_pedido);
  end if;

  for v_item in select value from jsonb_array_elements(v_linhas) loop
    v_ordem := v_ordem + 1;
    insert into public.pedido_itens (pedido_id, produto_id, nome, preco, quantidade, observacao, ordem, opcoes)
    values (v_pedido, (v_item->>'produto')::uuid, v_item->>'nome', (v_item->>'preco')::numeric,
            (v_item->>'quantidade')::int, v_item->>'observacao', v_ordem,
            case when jsonb_typeof(v_item->'opcoes') = 'array' then v_item->'opcoes' end);
  end loop;

  if v_link and (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;

  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'status', case when v_link then 'recebido' else 'em_preparo' end);
end $$;



-- ---------------------------------------------------------------------------
-- 2) AS DUAS PORTAS
-- ---------------------------------------------------------------------------
create or replace function public.fazer_pedido(p_slug text, p_pedido jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_salao uuid;
begin
  select id into v_salao from public.saloes where slug = p_slug and status = 'ativo';
  if v_salao is null then
    raise exception 'Estabelecimento não encontrado.' using errcode = 'no_data_found';
  end if;
  return public.registrar_pedido(v_salao, p_pedido, 'link');
end $$;

create or replace function public.lancar_pedido(p_salao uuid, p_pedido jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_origem text := coalesce(nullif(p_pedido->>'origem', ''), 'balcao');
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  if v_origem not in ('telefone', 'balcao') then
    raise exception 'Origem de pedido desconhecida.' using errcode = 'check_violation';
  end if;
  return public.registrar_pedido(p_salao, p_pedido, v_origem);
end $$;

-- ---------------------------------------------------------------------------
-- 3) A LISTA DO PAINEL leva a origem (a do 68, com uma chave a mais)
-- ---------------------------------------------------------------------------
create or replace function public.pedidos_da_loja(p_salao uuid, p_horas int default 24)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', p.id, 'numero', p.numero, 'status', p.status,
             'nome', p.nome, 'telefone', p.telefone, 'entrega', p.tipo_entrega,
             'endereco', p.endereco, 'bairro', p.bairro,
             'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
             'desconto', p.desconto, 'cupom', p.cupom_codigo, 'vendaErro', p.venda_erro,
             'origem', p.origem,
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;


-- ---------------------------------------------------------------------------
-- 4) A VENDA DO PEDIDO SEM TELEFONE (a do 68, com a ficha do balcão)
-- ---------------------------------------------------------------------------
create or replace function public.ficha_do_balcao(p_salao uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  select id into v from public.clientes
   where salao_id = p_salao and nome = 'Cliente do balcão' and telefone is null
   order by criado_em limit 1;
  if v is null then
    insert into public.clientes (salao_id, nome) values (p_salao, 'Cliente do balcão')
    returning id into v;
  end if;
  return v;
end $$;
revoke all on function public.ficha_do_balcao(uuid) from public, anon, authenticated;

create or replace function public.pedido_vira_venda(p_pedido uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  p       public.pedidos%rowtype;
  v_cli   uuid;
  v_com   uuid;
  v_total numeric;
begin
  select * into p from public.pedidos where id = p_pedido for update;
  if p.id is null or p.status <> 'entregue' or p.comanda_id is not null then
    return p.comanda_id;
  end if;

  -- A comanda pede uma ficha. A do pedido, ou a que der para achar/criar agora.
  v_cli := p.cliente_id;
  if v_cli is null then
    begin
      v_cli := public.ficha_do_cliente(p.salao_id, p.nome, p.telefone);
    exception when others then
      v_cli := null;
    end;
  end if;
  -- Pedido de balcão sem telefone: a ficha "Cliente do balcão" da casa.
  if v_cli is null and coalesce(p.telefone, '') = '' then
    v_cli := public.ficha_do_balcao(p.salao_id);
  end if;
  if v_cli is null then
    update public.pedidos
       set venda_erro = 'Não deu para criar a ficha do cliente; a venda não entrou no caixa.'
     where id = p.id;
    return null;
  end if;

  insert into public.comandas (salao_id, cliente_id, status, acrescimo, desconto, desconto_motivo)
       values (p.salao_id, v_cli, 'aberta', coalesce(p.taxa_entrega, 0), coalesce(p.desconto, 0),
               case when coalesce(p.desconto, 0) > 0 then 'Cupom ' || coalesce(p.cupom_codigo, '') end)
    returning id into v_com;

  insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit)
  select v_com, 'produto', i.produto_id, i.nome, i.quantidade, i.preco
    from public.pedido_itens i
   where i.pedido_id = p.id
   order by i.ordem;

  select t.total into v_total from public.comandas_totais t where t.id = v_com;
  if coalesce(v_total, 0) > 0 then
    insert into public.pagamentos (comanda_id, forma, valor)
         values (v_com, case p.pagamento when 'cartao' then 'credito' else p.pagamento end,
                 round(v_total, 2));
  end if;
  update public.comandas set status = 'fechada', fechada_em = coalesce(p.entregue_em, now())
   where id = v_com;

  update public.pedidos
     set comanda_id = v_com, venda_erro = null,
         cliente_id = coalesce(cliente_id, v_cli)
   where id = p.id;
  return v_com;
end $$;

revoke all on function public.pedido_vira_venda(uuid) from public, anon, authenticated;

revoke all on function public.registrar_pedido(uuid, jsonb, text) from public, anon, authenticated;
revoke all on function public.fazer_pedido(text, jsonb) from public;
grant execute on function public.fazer_pedido(text, jsonb) to anon, authenticated;
revoke all on function public.lancar_pedido(uuid, jsonb) from public, anon;
grant execute on function public.lancar_pedido(uuid, jsonb) to authenticated;
revoke all on function public.pedidos_da_loja(uuid, int) from public, anon;
grant execute on function public.pedidos_da_loja(uuid, int) to authenticated;

-- ###########################################################################
-- ## 71_mesas_entregadores_fidelidade.sql
-- ###########################################################################

-- ===========================================================================
-- 71_mesas_entregadores_fidelidade.sql — o salão de verdade do restaurante
--
--   MESAS        o QR de cada mesa abre o cardápio já em "Mesa 5": sem
--                endereço, sem taxa, telefone opcional, e o pagamento pode
--                ficar "na mesa, no fim" (`na_mesa`). Ao entregar, a equipe
--                diz como foi pago (`pagamento_da_mesa`); se ninguém disser,
--                a venda entra como "não informado".
--   ENTREGADORES a lista de nomes fica na configuração dos pedidos; ao sair
--                para entrega, a equipe diz quem levou (`definir_entregador`),
--                e o acerto do período soma entregas e taxas de cada um.
--   FIDELIDADE   a cada N pedidos entregues para o mesmo WhatsApp, o próximo
--                sai com X% de desconto, sozinho. Não soma com cupom.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

alter table public.pedidos add column if not exists mesa text;
alter table public.pedidos add column if not exists entregador text;

-- tipo_entrega ganha 'mesa' e pagamento ganha 'na_mesa': troca as travas.
do $$
declare r record;
begin
  for r in select conname, pg_get_constraintdef(oid) as d from pg_constraint
            where conrelid = 'public.pedidos'::regclass and contype = 'c' loop
    if r.d like '%tipo_entrega%' or (r.d like '%pagamento%' and r.d like '%cartao%') then
      execute format('alter table public.pedidos drop constraint %I', r.conname);
    end if;
  end loop;
end $$;
alter table public.pedidos add constraint pedidos_tipo_entrega_check
  check (tipo_entrega in ('entrega', 'retirada', 'mesa'));
-- Já com débito e crédito (72): colado de novo num banco que JÁ TEM pedido
-- no débito, uma lista sem eles é recusada pelo banco ("violated by some
-- row") e derruba a colagem inteira do 98_modulos.sql.
alter table public.pedidos add constraint pedidos_pagamento_check
  check (pagamento in ('pix', 'dinheiro', 'debito', 'credito', 'cartao', 'na_mesa'));

-- ---------------------------------------------------------------------------
-- 1) A CONFIGURAÇÃO (a do 37, com mesas, entregadores e fidelidade)
-- ---------------------------------------------------------------------------
create or replace function public.cfg_pedidos(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'aceitando', coalesce((p->>'aceitando')::boolean, true),
    'entrega',   coalesce((p->>'entrega')::boolean, true),
    'retirada',  coalesce((p->>'retirada')::boolean, true),
    'taxaPadrao', greatest(coalesce(case when p->>'taxaPadrao' ~ '^[0-9]+([.][0-9]+)?$'
                                         then (p->>'taxaPadrao')::numeric end, 0), 0),
    'taxas', coalesce((select jsonb_agg(jsonb_build_object(
                         'bairro', btrim(t->>'bairro'),
                         'taxa', greatest(coalesce(case when t->>'taxa' ~ '^[0-9]+([.][0-9]+)?$'
                                                        then (t->>'taxa')::numeric end, 0), 0)))
                         from jsonb_array_elements(case when jsonb_typeof(p->'taxas') = 'array'
                                                        then p->'taxas' else '[]'::jsonb end) t
                        where coalesce(btrim(t->>'bairro'), '') <> ''), '[]'::jsonb),
    'minimo', greatest(coalesce(case when p->>'minimo' ~ '^[0-9]+([.][0-9]+)?$'
                                     then (p->>'minimo')::numeric end, 0), 0),
    'tempo', nullif(left(btrim(coalesce(p->>'tempo', '')), 40), ''),
    'pagamentos', coalesce((select jsonb_agg(x) from jsonb_array_elements_text(
                              case when jsonb_typeof(p->'pagamentos') = 'array'
                                   then p->'pagamentos' else '[]'::jsonb end) x
                             where x in ('pix','dinheiro','cartao')),
                           '["pix","dinheiro","cartao"]'::jsonb),
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    -- 71: quantas mesas recebem pedido pelo QR (0 = nenhuma).
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    -- 71: os entregadores da casa (só os nomes, para escolher ao sair).
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
    -- 71: a cada `pedidos` entregues, `desconto` % no próximo.
    'fidelidade', jsonb_build_object(
       'ligado',   coalesce((p->'fidelidade'->>'ligado')::boolean, false),
       'pedidos',  least(greatest(coalesce(case when p->'fidelidade'->>'pedidos' ~ '^[0-9]{1,2}$'
                                                then (p->'fidelidade'->>'pedidos')::int end, 10), 2), 50),
       'desconto', least(greatest(coalesce(case when p->'fidelidade'->>'desconto' ~ '^[0-9]{1,2}([.][0-9]+)?$'
                                                then (p->'fidelidade'->>'desconto')::numeric end, 10), 1), 50)))
  from (select case when jsonb_typeof(s.cfg->'pedidos') = 'object'
                    then s.cfg->'pedidos' else '{}'::jsonb end as p
          from public.saloes s where s.id = p_salao) x
$$;

-- ---------------------------------------------------------------------------
-- 2) O NÚCLEO DO PEDIDO (o do 70, com mesa e fidelidade)
-- ---------------------------------------------------------------------------
create or replace function public.registrar_pedido(p_salao uuid, p_pedido jsonb, p_origem text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s          public.saloes;
  c          jsonb;
  v_nome     text;
  v_tel      text;
  v_modo     text;
  v_end      jsonb;
  v_bairro   text;
  v_taxa     numeric(10,2) := 0;
  v_pag      text;
  v_troco    numeric(10,2);
  v_obs      text;
  v_subtotal numeric(10,2) := 0;
  v_total    numeric(10,2);
  v_cliente  uuid;
  v_pedido   uuid;
  v_numero   bigint;
  v_token    uuid;
  v_ordem    smallint := 0;
  v_qtd      int;
  v_item     jsonb;
  v_calc     jsonb;
  v_linhas   jsonb := '[]'::jsonb;
  v_cod      text;
  v_cupom    jsonb;
  v_desc     numeric(10,2) := 0;
  pr         record;
  v_link     boolean := coalesce(p_origem, 'link') = 'link';
  v_mesa     text;
  v_fid      boolean := false;
  v_fcfg     jsonb;
  v_entreg   int;
  v_resg     int;
begin
  select * into s from public.saloes where id = p_salao and status = 'ativo';
  if s.id is null then
    raise exception 'Estabelecimento não encontrado.' using errcode = 'no_data_found';
  end if;
  if s.tipo <> 'restaurante' then
    raise exception 'Este estabelecimento não recebe pedidos pelo link.'
      using errcode = 'check_violation';
  end if;
  if not coalesce(public.recurso_bool(s.id, 'loja'), false) then
    raise exception 'Os pedidos pelo link não estão disponíveis para este estabelecimento agora.'
      using errcode = 'check_violation';
  end if;
  c := public.cfg_pedidos(s.id);
  if v_link and not (c->>'aceitando')::boolean then
    raise exception 'O % não está recebendo pedidos agora.', s.nome
      using errcode = 'check_violation';
  end if;
  if v_link and not public.aberto_agora(s.id) then
    raise exception 'O % está fechado agora. Os pedidos voltam quando abrir.', s.nome
      using errcode = 'check_violation';
  end if;

  v_nome := nullif(left(btrim(coalesce(p_pedido->>'nome', '')), 80), '');
  v_tel  := public.so_digitos(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  -- No balcão o telefone é opcional (quem pede no caixa não precisa dar).
  -- Na mesa (71) o telefone é opcional: quem pede está ali, sentado.
  if ((v_link and coalesce(p_pedido->>'entrega', '') <> 'mesa') or v_tel is not null)
     and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');

  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada', 'mesa') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
  -- A mesa (71): o número vem do QR da mesa; no link, tem de existir.
  if v_modo = 'mesa' then
    v_mesa := nullif(left(btrim(coalesce(p_pedido->>'mesa', '')), 10), '');
    if v_link and (coalesce((c->>'mesas')::int, 0) = 0
                   or v_mesa !~ '^[0-9]{1,3}$' or v_mesa::int < 1 or v_mesa::int > (c->>'mesas')::int) then
      raise exception 'Esta mesa não recebe pedido pelo link. Chame o garçom.' using errcode = 'check_violation';
    end if;
    if v_mesa is null then
      raise exception 'Diga o número da mesa.' using errcode = 'check_violation';
    end if;
  end if;
  if v_link and v_modo <> 'mesa' and not (c->>v_modo)::boolean then
    raise exception '%', case v_modo when 'entrega' then 'Este estabelecimento não faz entrega — só retirada.'
                                     else 'Este estabelecimento não faz retirada — só entrega.' end
      using errcode = 'check_violation';
  end if;

  if v_modo = 'entrega' then
    v_end := case when jsonb_typeof(p_pedido->'endereco') = 'object' then p_pedido->'endereco' else '{}'::jsonb end;
    v_end := jsonb_build_object(
      'rua',         nullif(left(btrim(coalesce(v_end->>'rua', '')), 120), ''),
      'numero',      nullif(left(btrim(coalesce(v_end->>'numero', '')), 20), ''),
      'complemento', nullif(left(btrim(coalesce(v_end->>'complemento', '')), 80), ''),
      'bairro',      nullif(left(btrim(coalesce(v_end->>'bairro', '')), 80), ''),
      'referencia',  nullif(left(btrim(coalesce(v_end->>'referencia', '')), 120), ''));
    if v_end->>'rua' is null or v_end->>'numero' is null or v_end->>'bairro' is null then
      raise exception 'Para entregar, preencha a rua, o número e o bairro.'
        using errcode = 'check_violation';
    end if;
    v_bairro := v_end->>'bairro';
    if jsonb_array_length(c->'taxas') > 0 then
      select (t->>'taxa')::numeric, t->>'bairro' into v_taxa, v_bairro
        from jsonb_array_elements(c->'taxas') t
       where public.virar_slug(t->>'bairro') = public.virar_slug(v_end->>'bairro')
       limit 1;
      if not found then
        if v_link then
          raise exception 'O % não entrega no bairro %.', s.nome, v_end->>'bairro'
            using errcode = 'check_violation';
        end if;
        v_taxa := 0;
        v_bairro := v_end->>'bairro';
      end if;
      v_end := v_end || jsonb_build_object('bairro', v_bairro);
    else
      v_taxa := (c->>'taxaPadrao')::numeric;
    end if;
    -- No balcão a taxa pode ser combinada na hora, e vale a digitada.
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;

  v_pag := p_pedido->>'pagamento';
  if v_pag is null or v_pag not in ('pix', 'dinheiro', 'cartao', 'na_mesa')
     or (v_pag = 'na_mesa' and v_modo <> 'mesa')
     or (v_link and v_pag <> 'na_mesa' and not (c->'pagamentos') ? v_pag) then
    raise exception 'Escolha como vai pagar.' using errcode = 'check_violation';
  end if;
  v_obs := nullif(left(btrim(coalesce(p_pedido->>'observacao', '')), 300), '');

  if jsonb_typeof(p_pedido->'itens') <> 'array' or jsonb_array_length(p_pedido->'itens') = 0 then
    raise exception 'O pedido está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_pedido->'itens') > 50 then
    raise exception 'Itens demais num pedido só.' using errcode = 'check_violation';
  end if;

  if v_link and v_tel <> '' and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.telefone = v_tel and p.status = 'recebido') >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;

  -- O preço de cada item sai do cadastro — agora com as opções (67).
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    select pr2.id, pr2.nome, pr2.preco, pr2.preco_visivel into pr
      from public.produtos pr2
     where pr2.id::text = coalesce(v_item->>'produto', '') and pr2.salao_id = s.id
       and pr2.ativo and (pr2.venda_online or not v_link);
    if pr.id is null then
      raise exception 'Um dos itens saiu do cardápio. Confira o pedido.'
        using errcode = 'check_violation';
    end if;
    if v_link and not pr.preco_visivel then
      raise exception 'O item % está sem preço no cardápio e não pode ser pedido pelo link.', pr.nome
        using errcode = 'check_violation';
    end if;
    begin
      v_calc := public.preco_com_opcoes(pr.id, pr.preco, v_item->'opcoes');
    exception when check_violation then
      raise exception '%: %', pr.nome, sqlerrm using errcode = 'check_violation';
    end;
    v_subtotal := v_subtotal + (v_calc->>'preco')::numeric * v_qtd;
    v_linhas := v_linhas || jsonb_build_object(
      'produto', pr.id,
      'nome', left(pr.nome || coalesce(' — ' || nullif(v_calc->>'texto', ''), ''), 400),
      'preco', (v_calc->>'preco')::numeric, 'quantidade', v_qtd,
      'opcoes', case when jsonb_array_length(v_calc->'opcoes') > 0 then v_calc->'opcoes' end,
      'observacao', nullif(left(btrim(coalesce(v_item->>'observacao', '')), 160), ''));
  end loop;

  if v_link and v_modo <> 'mesa' and v_subtotal < (c->>'minimo')::numeric then
    raise exception 'O pedido mínimo é de %.', public.reais((c->>'minimo')::numeric)
      using errcode = 'check_violation';
  end if;
  /* O cupom (68): sobre o subtotal dos itens, nunca sobre a entrega. O
     mínimo do pedido é conferido ANTES do desconto, como em todo delivery. */
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
  /* A FIDELIDADE (71): a cada N pedidos entregues para o mesmo WhatsApp, o
     próximo sai com o desconto — sozinho, sem código. Não soma com cupom:
     quem digitou um cupom fica com ele, e a fidelidade espera o próximo. */
  v_fcfg := c->'fidelidade';
  if v_cupom is null and v_tel <> '' and coalesce((v_fcfg->>'ligado')::boolean, false) then
    select count(*) filter (where p.status = 'entregue'),
           count(*) filter (where p.cupom_codigo = 'FIDELIDADE' and p.status <> 'cancelado')
      into v_entreg, v_resg
      from public.pedidos p where p.salao_id = s.id and p.telefone = v_tel;
    if v_entreg / greatest((v_fcfg->>'pedidos')::int, 1) > v_resg then
      v_desc := round(v_subtotal * (v_fcfg->>'desconto')::numeric / 100, 2);
      v_fid := true;
    end if;
  end if;
  v_total := v_subtotal - v_desc + v_taxa;

  if v_pag = 'dinheiro' and coalesce(p_pedido->>'troco', '') <> '' then
    if not (p_pedido->>'troco') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
      raise exception 'Confira o valor do troco.' using errcode = 'check_violation';
    end if;
    v_troco := replace(p_pedido->>'troco', ',', '.')::numeric;
    if v_troco < v_total then
      raise exception 'O troco precisa ser para um valor maior que o total (%).', public.reais(v_total)
        using errcode = 'check_violation';
    end if;
  end if;

  if v_tel <> '' then
    begin
      v_cliente := public.ficha_do_cliente(s.id, v_nome, v_tel);
    exception when others then
      v_cliente := null;
    end;
  end if;

  v_numero := public.proximo_numero(s.id, 'pedido');
  insert into public.pedidos
    (salao_id, numero, cliente_id, nome, telefone, tipo_entrega, endereco, bairro,
     subtotal, taxa_entrega, total, pagamento, troco_para, observacao, cupom_codigo, desconto,
     origem, status, aceito_em, mesa)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' when v_fid then 'FIDELIDADE' end, v_desc,
          coalesce(p_origem, 'link'),
          case when v_link then 'recebido' else 'em_preparo' end,
          case when v_link then null else now() end,
          case when v_modo = 'mesa' then v_mesa end)
  returning id, token into v_pedido, v_token;

  if v_cupom is not null then
    insert into public.cupom_usos (cupom_id, salao_id, origem, telefone, desconto, pedido_id)
         values ((v_cupom->>'cupom_id')::uuid, s.id, 'produtos',
                 nullif(public.telefone_nacional(nullif(v_tel, '')), ''), v_desc, v_pedido);
  end if;

  for v_item in select value from jsonb_array_elements(v_linhas) loop
    v_ordem := v_ordem + 1;
    insert into public.pedido_itens (pedido_id, produto_id, nome, preco, quantidade, observacao, ordem, opcoes)
    values (v_pedido, (v_item->>'produto')::uuid, v_item->>'nome', (v_item->>'preco')::numeric,
            (v_item->>'quantidade')::int, v_item->>'observacao', v_ordem,
            case when jsonb_typeof(v_item->'opcoes') = 'array' then v_item->'opcoes' end);
  end loop;

  if v_link and (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;

  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'fidelidade', v_fid,
                            'status', case when v_link then 'recebido' else 'em_preparo' end);
end $$;



create or replace function public.pedido_vira_venda(p_pedido uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  p       public.pedidos%rowtype;
  v_cli   uuid;
  v_com   uuid;
  v_total numeric;
begin
  select * into p from public.pedidos where id = p_pedido for update;
  if p.id is null or p.status <> 'entregue' or p.comanda_id is not null then
    return p.comanda_id;
  end if;

  -- A comanda pede uma ficha. A do pedido, ou a que der para achar/criar agora.
  v_cli := p.cliente_id;
  if v_cli is null then
    begin
      v_cli := public.ficha_do_cliente(p.salao_id, p.nome, p.telefone);
    exception when others then
      v_cli := null;
    end;
  end if;
  -- Pedido de balcão sem telefone: a ficha "Cliente do balcão" da casa.
  if v_cli is null and coalesce(p.telefone, '') = '' then
    v_cli := public.ficha_do_balcao(p.salao_id);
  end if;
  if v_cli is null then
    update public.pedidos
       set venda_erro = 'Não deu para criar a ficha do cliente; a venda não entrou no caixa.'
     where id = p.id;
    return null;
  end if;

  insert into public.comandas (salao_id, cliente_id, status, acrescimo, desconto, desconto_motivo)
       values (p.salao_id, v_cli, 'aberta', coalesce(p.taxa_entrega, 0), coalesce(p.desconto, 0),
               case when coalesce(p.desconto, 0) > 0 then 'Cupom ' || coalesce(p.cupom_codigo, '') end)
    returning id into v_com;

  insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit)
  select v_com, 'produto', i.produto_id, i.nome, i.quantidade, i.preco
    from public.pedido_itens i
   where i.pedido_id = p.id
   order by i.ordem;

  select t.total into v_total from public.comandas_totais t where t.id = v_com;
  if coalesce(v_total, 0) > 0 then
    insert into public.pagamentos (comanda_id, forma, valor)
         values (v_com, case p.pagamento when 'cartao' then 'credito' when 'na_mesa' then 'nao_informado'
                                 else p.pagamento end,
                 round(v_total, 2));
  end if;
  update public.comandas set status = 'fechada', fechada_em = coalesce(p.entregue_em, now())
   where id = v_com;

  update public.pedidos
     set comanda_id = v_com, venda_erro = null,
         cliente_id = coalesce(cliente_id, v_cli)
   where id = p.id;
  return v_com;
end $$;


-- ---------------------------------------------------------------------------
-- 3) O QUE A EQUIPE FAZ: QUEM LEVOU, E COMO A MESA PAGOU
-- ---------------------------------------------------------------------------
create or replace function public.definir_entregador(p_pedido uuid, p_nome text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  if v.tipo_entrega <> 'entrega' then
    raise exception 'Só pedido de entrega tem entregador.' using errcode = 'check_violation';
  end if;
  update public.pedidos set entregador = nullif(left(btrim(coalesce(p_nome, '')), 40), '') where id = v.id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.pagamento_da_mesa(p_pedido uuid, p_forma text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  if v.pagamento <> 'na_mesa' or v.status in ('entregue', 'cancelado') then
    raise exception 'Este pedido já tem a forma de pagamento.' using errcode = 'check_violation';
  end if;
  if p_forma not in ('pix', 'dinheiro', 'cartao') then
    raise exception 'Escolha Pix, dinheiro ou cartão.' using errcode = 'check_violation';
  end if;
  update public.pedidos set pagamento = p_forma where id = v.id;
  return jsonb_build_object('ok', true);
end $$;

/* O acerto dos entregadores: quantas entregas e quanto de taxa, por pessoa,
   no período (pela data da entrega, no horário do restaurante). */
create or replace function public.acerto_entregadores(p_salao uuid, p_de date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_fuso text;
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão veem o acerto.' using errcode = 'insufficient_privilege';
  end if;
  select coalesce(fuso, 'America/Sao_Paulo') into v_fuso from public.saloes where id = p_salao;
  return coalesce((
    select jsonb_agg(jsonb_build_object('entregador', x.quem, 'entregas', x.n, 'taxas', x.taxas,
                                        'total', x.total) order by x.n desc, x.quem)
      from (select coalesce(p.entregador, 'Sem entregador') as quem, count(*) as n,
                   coalesce(sum(p.taxa_entrega), 0) as taxas, coalesce(sum(p.total), 0) as total
              from public.pedidos p
             where p.salao_id = p_salao and p.status = 'entregue' and p.tipo_entrega = 'entrega'
               and (p.entregue_em at time zone v_fuso)::date between p_de and p_ate
             group by 1) x), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------------
-- 4) O QUE A CLIENTE E O PAINEL LEEM
-- ---------------------------------------------------------------------------
create or replace function public.pecas_pedido(p_pedido uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'nome',    split_part(btrim(p.nome), ' ', 1),
    'empresa', s.nome,
    'numero',  p.numero::text,
    'total',   public.reais(p.total),
    'tempo',   coalesce(public.cfg_pedidos(p.salao_id)->>'tempo', 'em breve'),
    'modo',    case when p.tipo_entrega = 'entrega'
                    then 'entrega' || coalesce(' no bairro ' || nullif(btrim(p.bairro), ''), '')
                    when p.tipo_entrega = 'mesa' then 'na mesa ' || coalesce(p.mesa, '')
                    else 'retirada no balcão' end,
    'motivo',  coalesce(nullif(btrim(p.motivo), ''), 'não informado'),
    'itens',   (select count(*) from public.pedido_itens i where i.pedido_id = p.id))
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.id = p_pedido
$$;

create or replace function public.meu_pedido(p_token uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'numero', p.numero, 'status', p.status, 'criado_em', p.criado_em,
    'entrega', p.tipo_entrega, 'bairro', p.bairro,
    'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
    'desconto', p.desconto, 'cupom', p.cupom_codigo, 'mesa', p.mesa,
    'fidelidade', case when coalesce((public.cfg_pedidos(s.id)->'fidelidade'->>'ligado')::boolean, false)
                        and coalesce(p.telefone, '') <> '' then (
      select jsonb_build_object(
               'pedidos', (f->>'pedidos')::int, 'desconto', (f->>'desconto')::numeric,
               'faltam', (f->>'pedidos')::int - (x.entregues % (f->>'pedidos')::int),
               'temDesconto', x.entregues / (f->>'pedidos')::int > x.resgates)
        from (select public.cfg_pedidos(s.id)->'fidelidade' as f) ff,
             lateral (select count(*) filter (where q.status = 'entregue') as entregues,
                             count(*) filter (where q.cupom_codigo = 'FIDELIDADE' and q.status <> 'cancelado') as resgates
                        from public.pedidos q where q.salao_id = s.id and q.telefone = p.telefone) x) end,
    'pagamento', p.pagamento, 'troco', p.troco_para, 'motivo', p.motivo,
    'cancelado_por', p.cancelado_por,
    'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                from public.pedido_itens i where i.pedido_id = p.id),
    'casa', s.nome, 'slug', s.slug, 'whatsapp', coalesce(s.whatsapp, s.telefone),
    'tempo', public.cfg_pedidos(s.id)->>'tempo')
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.token = p_token
$$;

create or replace function public.pedidos_da_casa(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.saloes; c jsonb;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
  if s.id is null then return jsonb_build_object('ligado', false); end if;
  c := public.cfg_pedidos(s.id);
  -- 71: os nomes dos entregadores não saem para a página pública.
  return (c - 'entregadores') || jsonb_build_object(
    'ligado', s.tipo = 'restaurante' and coalesce(public.recurso_bool(s.id, 'loja'), false),
    'aberto', (c->>'aceitando')::boolean and public.aberto_agora(s.id),
    -- No restaurante a agenda só aparece se o dono LIGOU os serviços à mão
    -- (uma reserva de mesa, um rodízio com hora marcada).
    'servicosTambem', coalesce(s.cfg->>'usaServicos', '') = 'true');
end $$;

create or replace function public.pedidos_da_loja(p_salao uuid, p_horas int default 24)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', p.id, 'numero', p.numero, 'status', p.status,
             'nome', p.nome, 'telefone', p.telefone, 'entrega', p.tipo_entrega,
             'endereco', p.endereco, 'bairro', p.bairro,
             'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
             'desconto', p.desconto, 'cupom', p.cupom_codigo, 'vendaErro', p.venda_erro,
             'origem', p.origem, 'mesa', p.mesa, 'entregador', p.entregador,
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;



revoke all on function public.cfg_pedidos(uuid) from public, anon, authenticated;
revoke all on function public.registrar_pedido(uuid, jsonb, text) from public, anon, authenticated;
revoke all on function public.pedido_vira_venda(uuid) from public, anon, authenticated;
revoke all on function public.pecas_pedido(uuid) from public, anon, authenticated;
revoke all on function public.meu_pedido(uuid) from public;
grant execute on function public.meu_pedido(uuid) to anon, authenticated;
revoke all on function public.pedidos_da_loja(uuid, int) from public, anon;
grant execute on function public.pedidos_da_loja(uuid, int) to authenticated;
revoke all on function public.definir_entregador(uuid, text) from public, anon;
grant execute on function public.definir_entregador(uuid, text) to authenticated;
revoke all on function public.pagamento_da_mesa(uuid, text) from public, anon;
grant execute on function public.pagamento_da_mesa(uuid, text) to authenticated;
revoke all on function public.acerto_entregadores(uuid, date, date) from public, anon;
grant execute on function public.acerto_entregadores(uuid, date, date) to authenticated;
revoke all on function public.pedidos_da_casa(text) from public;
grant execute on function public.pedidos_da_casa(text) to anon, authenticated;

-- ###########################################################################
-- ## 72_debito_credito.sql
-- ###########################################################################

-- ===========================================================================
-- 72_debito_credito.sql — cartão de débito ou de crédito, separados
--
-- O pedido dizia só "cartão". A maquininha cobra taxa diferente em cada um,
-- e o caixa precisa saber qual foi. Agora o cliente escolhe débito ou
-- crédito, a venda entra com a forma certa, e a casa marca quais aceita.
-- O 'cartao' antigo continua valendo para os pedidos que já existiam
-- (entra como crédito, como antes).
-- Pode rodar mais de uma vez.
-- ===========================================================================
do $$
declare r record;
begin
  for r in select conname from pg_constraint
            where conrelid = 'public.pedidos'::regclass and contype = 'c'
              and pg_get_constraintdef(oid) like '%pagamento%' and pg_get_constraintdef(oid) like '%cartao%' loop
    execute format('alter table public.pedidos drop constraint %I', r.conname);
  end loop;
end $$;
alter table public.pedidos add constraint pedidos_pagamento_check
  check (pagamento in ('pix', 'dinheiro', 'debito', 'credito', 'cartao', 'na_mesa'));

-- A casa que já aceitava "cartão" passa a aceitar débito e crédito.
update public.saloes set cfg = jsonb_set(cfg, '{pedidos,pagamentos}',
  (select jsonb_agg(distinct y) from jsonb_array_elements_text(cfg->'pedidos'->'pagamentos') x,
          lateral unnest(case when x = 'cartao' then array['debito','credito'] else array[x] end) y))
 where jsonb_typeof(cfg->'pedidos'->'pagamentos') = 'array'
   and cfg->'pedidos'->'pagamentos' ? 'cartao';

create or replace function public.cfg_pedidos(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'aceitando', coalesce((p->>'aceitando')::boolean, true),
    'entrega',   coalesce((p->>'entrega')::boolean, true),
    'retirada',  coalesce((p->>'retirada')::boolean, true),
    'taxaPadrao', greatest(coalesce(case when p->>'taxaPadrao' ~ '^[0-9]+([.][0-9]+)?$'
                                         then (p->>'taxaPadrao')::numeric end, 0), 0),
    'taxas', coalesce((select jsonb_agg(jsonb_build_object(
                         'bairro', btrim(t->>'bairro'),
                         'taxa', greatest(coalesce(case when t->>'taxa' ~ '^[0-9]+([.][0-9]+)?$'
                                                        then (t->>'taxa')::numeric end, 0), 0)))
                         from jsonb_array_elements(case when jsonb_typeof(p->'taxas') = 'array'
                                                        then p->'taxas' else '[]'::jsonb end) t
                        where coalesce(btrim(t->>'bairro'), '') <> ''), '[]'::jsonb),
    'minimo', greatest(coalesce(case when p->>'minimo' ~ '^[0-9]+([.][0-9]+)?$'
                                     then (p->>'minimo')::numeric end, 0), 0),
    'tempo', nullif(left(btrim(coalesce(p->>'tempo', '')), 40), ''),
    'pagamentos', coalesce((select jsonb_agg(x) from jsonb_array_elements_text(
                              case when jsonb_typeof(p->'pagamentos') = 'array'
                                   then p->'pagamentos' else '[]'::jsonb end) x
                             where x in ('pix','dinheiro','debito','credito','cartao')),
                           '["pix","dinheiro","debito","credito"]'::jsonb),
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    -- 71: quantas mesas recebem pedido pelo QR (0 = nenhuma).
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    -- 71: os entregadores da casa (só os nomes, para escolher ao sair).
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
    -- 71: a cada `pedidos` entregues, `desconto` % no próximo.
    'fidelidade', jsonb_build_object(
       'ligado',   coalesce((p->'fidelidade'->>'ligado')::boolean, false),
       'pedidos',  least(greatest(coalesce(case when p->'fidelidade'->>'pedidos' ~ '^[0-9]{1,2}$'
                                                then (p->'fidelidade'->>'pedidos')::int end, 10), 2), 50),
       'desconto', least(greatest(coalesce(case when p->'fidelidade'->>'desconto' ~ '^[0-9]{1,2}([.][0-9]+)?$'
                                                then (p->'fidelidade'->>'desconto')::numeric end, 10), 1), 50)))
  from (select case when jsonb_typeof(s.cfg->'pedidos') = 'object'
                    then s.cfg->'pedidos' else '{}'::jsonb end as p
          from public.saloes s where s.id = p_salao) x
$$;

create or replace function public.registrar_pedido(p_salao uuid, p_pedido jsonb, p_origem text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s          public.saloes;
  c          jsonb;
  v_nome     text;
  v_tel      text;
  v_modo     text;
  v_end      jsonb;
  v_bairro   text;
  v_taxa     numeric(10,2) := 0;
  v_pag      text;
  v_troco    numeric(10,2);
  v_obs      text;
  v_subtotal numeric(10,2) := 0;
  v_total    numeric(10,2);
  v_cliente  uuid;
  v_pedido   uuid;
  v_numero   bigint;
  v_token    uuid;
  v_ordem    smallint := 0;
  v_qtd      int;
  v_item     jsonb;
  v_calc     jsonb;
  v_linhas   jsonb := '[]'::jsonb;
  v_cod      text;
  v_cupom    jsonb;
  v_desc     numeric(10,2) := 0;
  pr         record;
  v_link     boolean := coalesce(p_origem, 'link') = 'link';
  v_mesa     text;
  v_fid      boolean := false;
  v_fcfg     jsonb;
  v_entreg   int;
  v_resg     int;
begin
  select * into s from public.saloes where id = p_salao and status = 'ativo';
  if s.id is null then
    raise exception 'Estabelecimento não encontrado.' using errcode = 'no_data_found';
  end if;
  if s.tipo <> 'restaurante' then
    raise exception 'Este estabelecimento não recebe pedidos pelo link.'
      using errcode = 'check_violation';
  end if;
  if not coalesce(public.recurso_bool(s.id, 'loja'), false) then
    raise exception 'Os pedidos pelo link não estão disponíveis para este estabelecimento agora.'
      using errcode = 'check_violation';
  end if;
  c := public.cfg_pedidos(s.id);
  if v_link and not (c->>'aceitando')::boolean then
    raise exception 'O % não está recebendo pedidos agora.', s.nome
      using errcode = 'check_violation';
  end if;
  if v_link and not public.aberto_agora(s.id) then
    raise exception 'O % está fechado agora. Os pedidos voltam quando abrir.', s.nome
      using errcode = 'check_violation';
  end if;

  v_nome := nullif(left(btrim(coalesce(p_pedido->>'nome', '')), 80), '');
  v_tel  := public.so_digitos(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  -- No balcão o telefone é opcional (quem pede no caixa não precisa dar).
  -- Na mesa (71) o telefone é opcional: quem pede está ali, sentado.
  if ((v_link and coalesce(p_pedido->>'entrega', '') <> 'mesa') or v_tel is not null)
     and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');

  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada', 'mesa') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
  -- A mesa (71): o número vem do QR da mesa; no link, tem de existir.
  if v_modo = 'mesa' then
    v_mesa := nullif(left(btrim(coalesce(p_pedido->>'mesa', '')), 10), '');
    if v_link and (coalesce((c->>'mesas')::int, 0) = 0
                   or v_mesa !~ '^[0-9]{1,3}$' or v_mesa::int < 1 or v_mesa::int > (c->>'mesas')::int) then
      raise exception 'Esta mesa não recebe pedido pelo link. Chame o garçom.' using errcode = 'check_violation';
    end if;
    if v_mesa is null then
      raise exception 'Diga o número da mesa.' using errcode = 'check_violation';
    end if;
  end if;
  if v_link and v_modo <> 'mesa' and not (c->>v_modo)::boolean then
    raise exception '%', case v_modo when 'entrega' then 'Este estabelecimento não faz entrega — só retirada.'
                                     else 'Este estabelecimento não faz retirada — só entrega.' end
      using errcode = 'check_violation';
  end if;

  if v_modo = 'entrega' then
    v_end := case when jsonb_typeof(p_pedido->'endereco') = 'object' then p_pedido->'endereco' else '{}'::jsonb end;
    v_end := jsonb_build_object(
      'rua',         nullif(left(btrim(coalesce(v_end->>'rua', '')), 120), ''),
      'numero',      nullif(left(btrim(coalesce(v_end->>'numero', '')), 20), ''),
      'complemento', nullif(left(btrim(coalesce(v_end->>'complemento', '')), 80), ''),
      'bairro',      nullif(left(btrim(coalesce(v_end->>'bairro', '')), 80), ''),
      'referencia',  nullif(left(btrim(coalesce(v_end->>'referencia', '')), 120), ''));
    if v_end->>'rua' is null or v_end->>'numero' is null or v_end->>'bairro' is null then
      raise exception 'Para entregar, preencha a rua, o número e o bairro.'
        using errcode = 'check_violation';
    end if;
    v_bairro := v_end->>'bairro';
    if jsonb_array_length(c->'taxas') > 0 then
      select (t->>'taxa')::numeric, t->>'bairro' into v_taxa, v_bairro
        from jsonb_array_elements(c->'taxas') t
       where public.virar_slug(t->>'bairro') = public.virar_slug(v_end->>'bairro')
       limit 1;
      if not found then
        if v_link then
          raise exception 'O % não entrega no bairro %.', s.nome, v_end->>'bairro'
            using errcode = 'check_violation';
        end if;
        v_taxa := 0;
        v_bairro := v_end->>'bairro';
      end if;
      v_end := v_end || jsonb_build_object('bairro', v_bairro);
    else
      v_taxa := (c->>'taxaPadrao')::numeric;
    end if;
    -- No balcão a taxa pode ser combinada na hora, e vale a digitada.
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;

  v_pag := p_pedido->>'pagamento';
  if v_pag is null or v_pag not in ('pix', 'dinheiro', 'debito', 'credito', 'cartao', 'na_mesa')
     or (v_pag = 'na_mesa' and v_modo <> 'mesa')
     or (v_link and v_pag <> 'na_mesa' and not (c->'pagamentos') ? v_pag) then
    raise exception 'Escolha como vai pagar.' using errcode = 'check_violation';
  end if;
  v_obs := nullif(left(btrim(coalesce(p_pedido->>'observacao', '')), 300), '');

  if jsonb_typeof(p_pedido->'itens') <> 'array' or jsonb_array_length(p_pedido->'itens') = 0 then
    raise exception 'O pedido está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_pedido->'itens') > 50 then
    raise exception 'Itens demais num pedido só.' using errcode = 'check_violation';
  end if;

  if v_link and v_tel <> '' and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.telefone = v_tel and p.status = 'recebido') >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;

  -- O preço de cada item sai do cadastro — agora com as opções (67).
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    select pr2.id, pr2.nome, pr2.preco, pr2.preco_visivel into pr
      from public.produtos pr2
     where pr2.id::text = coalesce(v_item->>'produto', '') and pr2.salao_id = s.id
       and pr2.ativo and (pr2.venda_online or not v_link);
    if pr.id is null then
      raise exception 'Um dos itens saiu do cardápio. Confira o pedido.'
        using errcode = 'check_violation';
    end if;
    if v_link and not pr.preco_visivel then
      raise exception 'O item % está sem preço no cardápio e não pode ser pedido pelo link.', pr.nome
        using errcode = 'check_violation';
    end if;
    begin
      v_calc := public.preco_com_opcoes(pr.id, pr.preco, v_item->'opcoes');
    exception when check_violation then
      raise exception '%: %', pr.nome, sqlerrm using errcode = 'check_violation';
    end;
    v_subtotal := v_subtotal + (v_calc->>'preco')::numeric * v_qtd;
    v_linhas := v_linhas || jsonb_build_object(
      'produto', pr.id,
      'nome', left(pr.nome || coalesce(' — ' || nullif(v_calc->>'texto', ''), ''), 400),
      'preco', (v_calc->>'preco')::numeric, 'quantidade', v_qtd,
      'opcoes', case when jsonb_array_length(v_calc->'opcoes') > 0 then v_calc->'opcoes' end,
      'observacao', nullif(left(btrim(coalesce(v_item->>'observacao', '')), 160), ''));
  end loop;

  if v_link and v_modo <> 'mesa' and v_subtotal < (c->>'minimo')::numeric then
    raise exception 'O pedido mínimo é de %.', public.reais((c->>'minimo')::numeric)
      using errcode = 'check_violation';
  end if;
  /* O cupom (68): sobre o subtotal dos itens, nunca sobre a entrega. O
     mínimo do pedido é conferido ANTES do desconto, como em todo delivery. */
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
  /* A FIDELIDADE (71): a cada N pedidos entregues para o mesmo WhatsApp, o
     próximo sai com o desconto — sozinho, sem código. Não soma com cupom:
     quem digitou um cupom fica com ele, e a fidelidade espera o próximo. */
  v_fcfg := c->'fidelidade';
  if v_cupom is null and v_tel <> '' and coalesce((v_fcfg->>'ligado')::boolean, false) then
    select count(*) filter (where p.status = 'entregue'),
           count(*) filter (where p.cupom_codigo = 'FIDELIDADE' and p.status <> 'cancelado')
      into v_entreg, v_resg
      from public.pedidos p where p.salao_id = s.id and p.telefone = v_tel;
    if v_entreg / greatest((v_fcfg->>'pedidos')::int, 1) > v_resg then
      v_desc := round(v_subtotal * (v_fcfg->>'desconto')::numeric / 100, 2);
      v_fid := true;
    end if;
  end if;
  v_total := v_subtotal - v_desc + v_taxa;

  if v_pag = 'dinheiro' and coalesce(p_pedido->>'troco', '') <> '' then
    if not (p_pedido->>'troco') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
      raise exception 'Confira o valor do troco.' using errcode = 'check_violation';
    end if;
    v_troco := replace(p_pedido->>'troco', ',', '.')::numeric;
    if v_troco < v_total then
      raise exception 'O troco precisa ser para um valor maior que o total (%).', public.reais(v_total)
        using errcode = 'check_violation';
    end if;
  end if;

  if v_tel <> '' then
    begin
      v_cliente := public.ficha_do_cliente(s.id, v_nome, v_tel);
    exception when others then
      v_cliente := null;
    end;
  end if;

  v_numero := public.proximo_numero(s.id, 'pedido');
  insert into public.pedidos
    (salao_id, numero, cliente_id, nome, telefone, tipo_entrega, endereco, bairro,
     subtotal, taxa_entrega, total, pagamento, troco_para, observacao, cupom_codigo, desconto,
     origem, status, aceito_em, mesa)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' when v_fid then 'FIDELIDADE' end, v_desc,
          coalesce(p_origem, 'link'),
          case when v_link then 'recebido' else 'em_preparo' end,
          case when v_link then null else now() end,
          case when v_modo = 'mesa' then v_mesa end)
  returning id, token into v_pedido, v_token;

  if v_cupom is not null then
    insert into public.cupom_usos (cupom_id, salao_id, origem, telefone, desconto, pedido_id)
         values ((v_cupom->>'cupom_id')::uuid, s.id, 'produtos',
                 nullif(public.telefone_nacional(nullif(v_tel, '')), ''), v_desc, v_pedido);
  end if;

  for v_item in select value from jsonb_array_elements(v_linhas) loop
    v_ordem := v_ordem + 1;
    insert into public.pedido_itens (pedido_id, produto_id, nome, preco, quantidade, observacao, ordem, opcoes)
    values (v_pedido, (v_item->>'produto')::uuid, v_item->>'nome', (v_item->>'preco')::numeric,
            (v_item->>'quantidade')::int, v_item->>'observacao', v_ordem,
            case when jsonb_typeof(v_item->'opcoes') = 'array' then v_item->'opcoes' end);
  end loop;

  if v_link and (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;

  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'fidelidade', v_fid,
                            'status', case when v_link then 'recebido' else 'em_preparo' end);
end $$;



create or replace function public.pedido_vira_venda(p_pedido uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  p       public.pedidos%rowtype;
  v_cli   uuid;
  v_com   uuid;
  v_total numeric;
begin
  select * into p from public.pedidos where id = p_pedido for update;
  if p.id is null or p.status <> 'entregue' or p.comanda_id is not null then
    return p.comanda_id;
  end if;

  -- A comanda pede uma ficha. A do pedido, ou a que der para achar/criar agora.
  v_cli := p.cliente_id;
  if v_cli is null then
    begin
      v_cli := public.ficha_do_cliente(p.salao_id, p.nome, p.telefone);
    exception when others then
      v_cli := null;
    end;
  end if;
  -- Pedido de balcão sem telefone: a ficha "Cliente do balcão" da casa.
  if v_cli is null and coalesce(p.telefone, '') = '' then
    v_cli := public.ficha_do_balcao(p.salao_id);
  end if;
  if v_cli is null then
    update public.pedidos
       set venda_erro = 'Não deu para criar a ficha do cliente; a venda não entrou no caixa.'
     where id = p.id;
    return null;
  end if;

  insert into public.comandas (salao_id, cliente_id, status, acrescimo, desconto, desconto_motivo)
       values (p.salao_id, v_cli, 'aberta', coalesce(p.taxa_entrega, 0), coalesce(p.desconto, 0),
               case when coalesce(p.desconto, 0) > 0 then 'Cupom ' || coalesce(p.cupom_codigo, '') end)
    returning id into v_com;

  insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit)
  select v_com, 'produto', i.produto_id, i.nome, i.quantidade, i.preco
    from public.pedido_itens i
   where i.pedido_id = p.id
   order by i.ordem;

  select t.total into v_total from public.comandas_totais t where t.id = v_com;
  if coalesce(v_total, 0) > 0 then
    insert into public.pagamentos (comanda_id, forma, valor)
         values (v_com, case p.pagamento when 'cartao' then 'credito' when 'debito' then 'debito' when 'na_mesa' then 'nao_informado'
                                 else p.pagamento end,
                 round(v_total, 2));
  end if;
  update public.comandas set status = 'fechada', fechada_em = coalesce(p.entregue_em, now())
   where id = v_com;

  update public.pedidos
     set comanda_id = v_com, venda_erro = null,
         cliente_id = coalesce(cliente_id, v_cli)
   where id = p.id;
  return v_com;
end $$;


create or replace function public.pagamento_da_mesa(p_pedido uuid, p_forma text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  if v.pagamento <> 'na_mesa' or v.status in ('entregue', 'cancelado') then
    raise exception 'Este pedido já tem a forma de pagamento.' using errcode = 'check_violation';
  end if;
  if p_forma not in ('pix', 'dinheiro', 'debito', 'credito', 'cartao') then
    raise exception 'Escolha Pix, dinheiro, débito ou crédito.' using errcode = 'check_violation';
  end if;
  update public.pedidos set pagamento = p_forma where id = v.id;
  return jsonb_build_object('ok', true);
end $$;


revoke all on function public.cfg_pedidos(uuid) from public, anon, authenticated;
revoke all on function public.registrar_pedido(uuid, jsonb, text) from public, anon, authenticated;
revoke all on function public.pedido_vira_venda(uuid) from public, anon, authenticated;
revoke all on function public.pagamento_da_mesa(uuid, text) from public, anon;
grant execute on function public.pagamento_da_mesa(uuid, text) to authenticated;

-- ###########################################################################
-- ## 73_conta_da_mesa_garcom.sql
-- ###########################################################################

-- ===========================================================================
-- 73_conta_da_mesa_garcom.sql — a conta da mesa e o garçom de cada item
--
-- O salão de verdade: a mesa abre uma CONTA, e tudo o que se pede nela vai
-- somando — o prato que o garçom lançou, o vinho que outro garçom lançou
-- depois, o pedido que o próprio cliente fez pelo QR. No fim, fecha-se a
-- conta: com ou sem os 10% de serviço, numa forma de pagamento, e tudo
-- entra no caixa.
--
-- E cada item diz QUEM lançou — pelo login de quem estava com o celular.
-- O responsável não é da mesa nem da praça: é do item. Se o Wilson lançou
-- o prato e o freelancer lançou o vinho, cada um sai com o seu nome.
--
--   mesa_contas            a conta aberta de cada mesa (uma por vez)
--   pedidos.conta_id       o pedido pertence à conta da mesa
--   pedidos.garcom_*       quem lançou o pedido (auth.uid(), e o nome)
--   pedido_itens.garcom_nome   o nome, item a item (a fotografia)
--   lancar_pedido()        a equipe também lança pela MESA
--   conta_da_mesa()        o que a mesa já pediu, item a item, com o garçom
--   mesas_abertas()        o mapa: quais mesas estão com conta, quanto e há quanto
--   fechar_conta_mesa()    fecha: serviço, forma de pagamento — e vira venda
--
-- O pedido da conta só vira venda quando a CONTA fecha (antes, a forma de
-- pagamento não existe). As praças (Praça 1 = mesas 1 a 5...) são só
-- organização da tela e ficam na configuração (`cfg.pedidos.pracas`).
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

create table if not exists public.mesa_contas (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  mesa          text not null,
  aberta_em     timestamptz not null default now(),
  fechada_em    timestamptz,
  fechada_por   uuid references auth.users(id) on delete set null,
  pagamento     text,
  taxa_servico  numeric(10,2) not null default 0 check (taxa_servico >= 0),
  pessoas       int check (pessoas is null or pessoas between 1 and 50),
  total         numeric(10,2)
);
create unique index if not exists ux_conta_aberta on public.mesa_contas(salao_id, mesa) where fechada_em is null;
create index if not exists ix_conta_salao on public.mesa_contas(salao_id, aberta_em desc);
alter table public.mesa_contas enable row level security;
alter table public.mesa_contas force row level security;
revoke all on public.mesa_contas from public, anon, authenticated;

alter table public.pedidos add column if not exists conta_id uuid references public.mesa_contas(id) on delete set null;
alter table public.pedidos add column if not exists garcom_id uuid references auth.users(id) on delete set null;
alter table public.pedidos add column if not exists garcom_nome text;
alter table public.pedido_itens add column if not exists garcom_nome text;

/* Ao nascer o pedido: na mesa, entra na conta aberta (ou abre uma); e se
   quem lançou foi alguém da equipe (logado), o nome dele vai junto. */
create or replace function public.pedido_na_conta()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.tipo_entrega = 'mesa' and new.conta_id is null and coalesce(new.mesa, '') <> '' then
    select id into new.conta_id from public.mesa_contas
     where salao_id = new.salao_id and mesa = new.mesa and fechada_em is null;
    if new.conta_id is null then
      insert into public.mesa_contas (salao_id, mesa) values (new.salao_id, new.mesa)
      returning id into new.conta_id;
    end if;
  end if;
  if coalesce(new.origem, 'link') <> 'link' and auth.uid() is not null and new.garcom_id is null then
    new.garcom_id := auth.uid();
    new.garcom_nome := coalesce((select nullif(btrim(split_part(pf.nome, ' ', 1)), '') from public.perfis pf where pf.id = auth.uid()),
                                'Equipe');
  end if;
  return new;
end $$;
drop trigger if exists pedido_na_conta on public.pedidos;
create trigger pedido_na_conta before insert on public.pedidos
  for each row execute function public.pedido_na_conta();

create or replace function public.item_com_garcom()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.garcom_nome is null then
    select garcom_nome into new.garcom_nome from public.pedidos where id = new.pedido_id;
  end if;
  return new;
end $$;
drop trigger if exists item_com_garcom on public.pedido_itens;
create trigger item_com_garcom before insert on public.pedido_itens
  for each row execute function public.item_com_garcom();

/* A venda (65) espera a conta: pedido de conta ABERTA, servido, ainda não é
   venda — a forma de pagamento só existe quando a conta fecha. */
create or replace function public.pedido_entregue_vira_venda()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.conta_id is not null and exists (select 1 from public.mesa_contas c
                                          where c.id = new.conta_id and c.fechada_em is null) then
    return null;
  end if;
  begin
    perform public.pedido_vira_venda(new.id);
  exception when others then
    update public.pedidos set venda_erro = left('A venda não entrou no caixa: ' || sqlerrm, 300)
     where id = new.id;
  end;
  return null;
end $$;

-- ---------------------------------------------------------------------------
-- 1) A EQUIPE LANÇA TAMBÉM PELA MESA
-- ---------------------------------------------------------------------------
create or replace function public.lancar_pedido(p_salao uuid, p_pedido jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_origem text := coalesce(nullif(p_pedido->>'origem', ''), 'balcao');
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  if v_origem not in ('telefone', 'balcao', 'mesa') then
    raise exception 'Origem de pedido desconhecida.' using errcode = 'check_violation';
  end if;
  return public.registrar_pedido(p_salao, p_pedido, v_origem);
end $$;

-- ---------------------------------------------------------------------------
-- 2) O QUE A MESA JÁ PEDIU, E O MAPA DAS MESAS
-- ---------------------------------------------------------------------------
create or replace function public.conta_da_mesa(p_salao uuid, p_mesa text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c public.mesa_contas;
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  select * into c from public.mesa_contas where salao_id = p_salao and mesa = p_mesa and fechada_em is null;
  if c.id is null then return jsonb_build_object('aberta', false, 'mesa', p_mesa); end if;
  return jsonb_build_object(
    'aberta', true, 'id', c.id, 'mesa', c.mesa, 'abertaEm', c.aberta_em,
    'total', coalesce((select sum(p.total) from public.pedidos p where p.conta_id = c.id and p.status <> 'cancelado'), 0),
    'esperando', (select count(*) from public.pedidos p where p.conta_id = c.id and p.status = 'recebido'),
    'itens', coalesce((select jsonb_agg(jsonb_build_object(
        'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco, 'observacao', i.observacao,
        'garcom', coalesce(i.garcom_nome, case when p.origem = 'link' then 'Cliente (QR)' end),
        'status', p.status, 'pedido', p.numero, 'em', p.criado_em)
        order by p.criado_em, i.ordem)
      from public.pedidos p join public.pedido_itens i on i.pedido_id = p.id
     where p.conta_id = c.id and p.status <> 'cancelado'), '[]'::jsonb));
end $$;

create or replace function public.mesas_abertas(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'mesa', c.mesa, 'abertaEm', c.aberta_em,
      'total', coalesce((select sum(p.total) from public.pedidos p where p.conta_id = c.id and p.status <> 'cancelado'), 0),
      'itens', coalesce((select sum(i.quantidade) from public.pedidos p join public.pedido_itens i on i.pedido_id = p.id
                          where p.conta_id = c.id and p.status <> 'cancelado'), 0),
      'esperando', (select count(*) from public.pedidos p where p.conta_id = c.id and p.status = 'recebido'),
      'prontos', (select count(*) from public.pedidos p where p.conta_id = c.id and p.status = 'pronto')))
    from public.mesa_contas c where c.salao_id = p_salao and c.fechada_em is null), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------------
-- 3) FECHAR A CONTA
--    p_servico_pct: 0 ou os 10% (até 20); vale sobre o que a mesa consumiu.
--    Tudo o que está na conta vira servido e, com a conta fechada, venda —
--    na forma escolhida. O serviço entra no caixa como uma venda à parte.
-- ---------------------------------------------------------------------------
create or replace function public.fechar_conta_mesa(p_salao uuid, p_mesa text, p_forma text,
                                                    p_servico_pct numeric default 0, p_pessoas int default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c        public.mesa_contas;
  v_sub    numeric(10,2);
  v_serv   numeric(10,2);
  v_com    uuid;
  v_cli    uuid;
  p        record;
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  if p_forma not in ('pix', 'dinheiro', 'debito', 'credito') then
    raise exception 'Escolha Pix, dinheiro, débito ou crédito.' using errcode = 'check_violation';
  end if;
  if coalesce(p_servico_pct, 0) < 0 or coalesce(p_servico_pct, 0) > 20 then
    raise exception 'A taxa de serviço vai de 0 a 20%%.' using errcode = 'check_violation';
  end if;
  select * into c from public.mesa_contas
   where salao_id = p_salao and mesa = p_mesa and fechada_em is null for update;
  if c.id is null then
    raise exception 'A mesa % não tem conta aberta.', p_mesa using errcode = 'check_violation';
  end if;
  if exists (select 1 from public.pedidos where conta_id = c.id and status = 'recebido') then
    raise exception 'Há pedido desta mesa esperando "Aceitar". Aceite ou cancele antes de fechar.'
      using errcode = 'check_violation';
  end if;
  select coalesce(sum(total), 0) into v_sub from public.pedidos where conta_id = c.id and status <> 'cancelado';
  v_serv := round(v_sub * coalesce(p_servico_pct, 0) / 100, 2);

  update public.mesa_contas set fechada_em = now(), fechada_por = auth.uid(), pagamento = p_forma,
         taxa_servico = v_serv, pessoas = p_pessoas, total = v_sub + v_serv
   where id = c.id;

  -- A forma de pagamento vale para todos os pedidos da conta; os que ainda
  -- não estavam servidos passam a estar (o gatilho faz a venda).
  update public.pedidos set pagamento = p_forma where conta_id = c.id and status <> 'cancelado';
  for p in select id, status from public.pedidos where conta_id = c.id and status <> 'cancelado' loop
    if p.status = 'entregue' then
      begin
        perform public.pedido_vira_venda(p.id);
      exception when others then
        update public.pedidos set venda_erro = left('A venda não entrou no caixa: ' || sqlerrm, 300) where id = p.id;
      end;
    else
      update public.pedidos set status = 'entregue', entregue_em = now() where id = p.id;
    end if;
  end loop;

  -- Os 10%: uma venda à parte, na mesma forma.
  if v_serv > 0 then
    v_cli := public.ficha_do_balcao(p_salao);
    insert into public.comandas (salao_id, cliente_id, status) values (p_salao, v_cli, 'aberta') returning id into v_com;
    insert into public.comanda_itens (comanda_id, tipo, descricao, qtd, preco_unit)
         values (v_com, 'produto', 'Taxa de serviço (' || trim(to_char(p_servico_pct, 'FM990.##')) || '%) — Mesa ' || p_mesa, 1, v_serv);
    insert into public.pagamentos (comanda_id, forma, valor) values (v_com, p_forma, v_serv);
    update public.comandas set status = 'fechada', fechada_em = now() where id = v_com;
  end if;

  return jsonb_build_object('ok', true, 'subtotal', v_sub, 'servico', v_serv, 'total', v_sub + v_serv,
                            'porPessoa', case when coalesce(p_pessoas, 0) > 0
                                              then round((v_sub + v_serv) / p_pessoas, 2) end);
end $$;

-- ---------------------------------------------------------------------------
-- 4) A LISTA DO PAINEL leva o garçom e a conta (a do 71, com chaves a mais)
-- ---------------------------------------------------------------------------
create or replace function public.pedidos_da_loja(p_salao uuid, p_horas int default 24)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', p.id, 'numero', p.numero, 'status', p.status,
             'nome', p.nome, 'telefone', p.telefone, 'entrega', p.tipo_entrega,
             'endereco', p.endereco, 'bairro', p.bairro,
             'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
             'desconto', p.desconto, 'cupom', p.cupom_codigo, 'vendaErro', p.venda_erro,
             'origem', p.origem, 'mesa', p.mesa, 'entregador', p.entregador,
             'garcom', p.garcom_nome, 'conta', p.conta_id,
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco, 'garcom', i.garcom_nome,
                         'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;




revoke all on function public.pedido_na_conta() from public, anon, authenticated;
revoke all on function public.item_com_garcom() from public, anon, authenticated;
revoke all on function public.lancar_pedido(uuid, jsonb) from public, anon;
grant execute on function public.lancar_pedido(uuid, jsonb) to authenticated;
revoke all on function public.conta_da_mesa(uuid, text) from public, anon;
grant execute on function public.conta_da_mesa(uuid, text) to authenticated;
revoke all on function public.mesas_abertas(uuid) from public, anon;
grant execute on function public.mesas_abertas(uuid) to authenticated;
revoke all on function public.fechar_conta_mesa(uuid, text, text, numeric, int) from public, anon;
grant execute on function public.fechar_conta_mesa(uuid, text, text, numeric, int) to authenticated;
revoke all on function public.pedidos_da_loja(uuid, int) from public, anon;
grant execute on function public.pedidos_da_loja(uuid, int) to authenticated;

-- ###########################################################################
-- ## 74_tempo_de_preparo.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — tempo de preparo de cada prato, e o aviso de ATRASADO (74)
--
-- A ideia veio do salão: "esse prato demora 30 minutos; a entrada, 15. Passou
-- dos 15 e a entrada não saiu? O sistema acusa, em vermelho, e o garçom sabe
-- o que cobrar na cozinha."
--
--   * produtos.tempo_preparo   minutos que o prato leva (em branco = não conta);
--   * pedido_itens.tempo_preparo   COPIADO na hora do pedido, como o nome e o
--     preço: mudar o cardápio depois não muda o que já está na cozinha;
--   * pedido_itens.pronto_em   a cozinha marca item a item: a entrada fica
--     pronta antes do prato do mesmo pedido, e não pode continuar "atrasada";
--   * o relógio começa quando o pedido entra em preparo (`aceito_em`): o que
--     o garçom lança já nasce em preparo; o do QR, quando alguém aceita.
--
-- ATRASADO = pedido em preparo, item não marcado pronto, com tempo definido,
-- e já passou do tempo. Quem calcula é o banco (o relógio do celular do
-- garçom pode estar errado); as telas releem a cada 20 segundos.
-- ===========================================================================

alter table public.produtos add column if not exists tempo_preparo smallint;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'produtos_tempo_preparo_faixa') then
    alter table public.produtos add constraint produtos_tempo_preparo_faixa
      check (tempo_preparo is null or tempo_preparo between 1 and 600);
  end if;
end $$;

alter table public.pedido_itens add column if not exists tempo_preparo smallint;
alter table public.pedido_itens add column if not exists pronto_em timestamptz;

-- O item leva o tempo do prato na hora em que é pedido.
create or replace function public.item_com_tempo()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.produto_id is not null then
    select p.tempo_preparo into new.tempo_preparo from public.produtos p where p.id = new.produto_id;
  else
    new.tempo_preparo := null;
  end if;
  new.pronto_em := null;
  return new;
end $$;
drop trigger if exists item_com_tempo on public.pedido_itens;
create trigger item_com_tempo before insert on public.pedido_itens
  for each row execute function public.item_com_tempo();

-- Os minutos na cozinha e o "atrasado", num lugar só (as três listas usam).
create or replace function public.minutos_na_cozinha(p_status text, p_aceito timestamptz)
returns int language sql stable set search_path = public as $$
  select case when p_status = 'em_preparo' and p_aceito is not null
              then greatest(0, floor(extract(epoch from now() - p_aceito) / 60))::int end
$$;
create or replace function public.item_atrasado(p_status text, p_aceito timestamptz, p_tempo int, p_pronto timestamptz)
returns boolean language sql stable set search_path = public as $$
  select coalesce(p_status = 'em_preparo' and p_pronto is null and p_tempo is not null
                  and p_aceito is not null and now() - p_aceito > make_interval(mins => p_tempo), false)
$$;

-- ---------------------------------------------------------------------------
-- 1) A COZINHA MARCA O ITEM PRONTO (ou desmarca, se tocou errado)
-- ---------------------------------------------------------------------------
create or replace function public.marcar_item_pronto(p_item uuid, p_pronto boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_salao uuid; v_status text;
begin
  select p.salao_id, p.status into v_salao, v_status
    from public.pedido_itens i join public.pedidos p on p.id = i.pedido_id where i.id = p_item;
  if v_salao is null or not public.e_equipe(v_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  if v_status not in ('recebido', 'em_preparo') then
    raise exception 'Este pedido já saiu da cozinha.';
  end if;
  update public.pedido_itens
     set pronto_em = case when coalesce(p_pronto, true) then coalesce(pronto_em, now()) end
   where id = p_item;
  return jsonb_build_object('id', p_item, 'pronto', coalesce(p_pronto, true));
end $$;

-- ---------------------------------------------------------------------------
-- 2) A CONTA DA MESA: cada item com o tempo, os minutos e o atrasado
-- ---------------------------------------------------------------------------
create or replace function public.conta_da_mesa(p_salao uuid, p_mesa text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c public.mesa_contas;
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  select * into c from public.mesa_contas where salao_id = p_salao and mesa = p_mesa and fechada_em is null;
  if c.id is null then return jsonb_build_object('aberta', false, 'mesa', p_mesa); end if;
  return jsonb_build_object(
    'aberta', true, 'id', c.id, 'mesa', c.mesa, 'abertaEm', c.aberta_em,
    'total', coalesce((select sum(p.total) from public.pedidos p where p.conta_id = c.id and p.status <> 'cancelado'), 0),
    'esperando', (select count(*) from public.pedidos p where p.conta_id = c.id and p.status = 'recebido'),
    'atrasados', (select count(*) from public.pedidos p join public.pedido_itens i on i.pedido_id = p.id
                   where p.conta_id = c.id and public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em)),
    'itens', coalesce((select jsonb_agg(jsonb_build_object(
        'id', i.id, 'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco, 'observacao', i.observacao,
        'garcom', coalesce(i.garcom_nome, case when p.origem = 'link' then 'Cliente (QR)' end),
        'status', p.status, 'pedido', p.numero, 'em', p.criado_em,
        'tempo', i.tempo_preparo, 'pronto', i.pronto_em is not null,
        'minutos', case when i.pronto_em is null then public.minutos_na_cozinha(p.status, p.aceito_em) end,
        'atrasado', public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))
        order by p.criado_em, i.ordem)
      from public.pedidos p join public.pedido_itens i on i.pedido_id = p.id
     where p.conta_id = c.id and p.status <> 'cancelado'), '[]'::jsonb));
end $$;

create or replace function public.mesas_abertas(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'mesa', c.mesa, 'abertaEm', c.aberta_em,
      'total', coalesce((select sum(p.total) from public.pedidos p where p.conta_id = c.id and p.status <> 'cancelado'), 0),
      'itens', coalesce((select sum(i.quantidade) from public.pedidos p join public.pedido_itens i on i.pedido_id = p.id
                          where p.conta_id = c.id and p.status <> 'cancelado'), 0),
      'esperando', (select count(*) from public.pedidos p where p.conta_id = c.id and p.status = 'recebido'),
      'prontos', (select count(*) from public.pedidos p where p.conta_id = c.id and p.status = 'pronto'),
      'atrasados', (select count(*) from public.pedidos p join public.pedido_itens i on i.pedido_id = p.id
                     where p.conta_id = c.id and public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))))
    from public.mesa_contas c where c.salao_id = p_salao and c.fechada_em is null), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------------
-- 3) A LISTA DO PAINEL (a do 73, com o tempo de cada item)
-- ---------------------------------------------------------------------------
create or replace function public.pedidos_da_loja(p_salao uuid, p_horas int default 24)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', p.id, 'numero', p.numero, 'status', p.status,
             'nome', p.nome, 'telefone', p.telefone, 'entrega', p.tipo_entrega,
             'endereco', p.endereco, 'bairro', p.bairro,
             'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
             'desconto', p.desconto, 'cupom', p.cupom_codigo, 'vendaErro', p.venda_erro,
             'origem', p.origem, 'mesa', p.mesa, 'entregador', p.entregador,
             'garcom', p.garcom_nome, 'conta', p.conta_id,
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'minutos', public.minutos_na_cozinha(p.status, p.aceito_em),
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'id', i.id, 'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'garcom', i.garcom_nome, 'observacao', i.observacao,
                         'tempo', i.tempo_preparo, 'pronto', i.pronto_em is not null,
                         'atrasado', public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))
                         order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;

revoke all on function public.item_com_tempo() from public, anon, authenticated;
revoke all on function public.minutos_na_cozinha(text, timestamptz) from public, anon;
grant execute on function public.minutos_na_cozinha(text, timestamptz) to authenticated;
revoke all on function public.item_atrasado(text, timestamptz, int, timestamptz) from public, anon;
grant execute on function public.item_atrasado(text, timestamptz, int, timestamptz) to authenticated;
revoke all on function public.marcar_item_pronto(uuid, boolean) from public, anon;
grant execute on function public.marcar_item_pronto(uuid, boolean) to authenticated;
revoke all on function public.conta_da_mesa(uuid, text) from public, anon;
grant execute on function public.conta_da_mesa(uuid, text) to authenticated;
revoke all on function public.mesas_abertas(uuid) from public, anon;
grant execute on function public.mesas_abertas(uuid) to authenticated;
revoke all on function public.pedidos_da_loja(uuid, int) from public, anon;
grant execute on function public.pedidos_da_loja(uuid, int) to authenticated;

-- ###########################################################################
-- ## 75_entregadores.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — entregadores: o acerto do dinheiro, quanto o motoboy ganha e o
-- link do entregador no celular (75)
--
--   1. QUANTO ELE GANHA (cfg.pedidos.motoboy):
--        modo 'taxa'  — o que os clientes pagaram de entrega (como era);
--        modo 'fixo'  — `valor` por entrega, seja qual for a taxa cobrada;
--        `diaria`     — somada por dia em que ele fez entrega (0 = não usa).
--   2. O ACERTO: por entregador, no período — entregas, o dinheiro que ele
--      recebeu na porta (pedido pago em dinheiro), quanto ganha e o saldo:
--      positivo, ele DEVOLVE ao caixa; negativo, a casa PAGA a ele.
--   3. O LINK DO ENTREGADOR: um endereço secreto por pessoa (token), sem
--      login — motoboy é muitas vezes freelancer. Ele vê só as entregas que
--      estão com ele ("saiu para entrega"), com endereço, telefone, o que
--      cobrar e o troco, e marca "Entregue". Tirar o nome da lista ou gerar
--      outro link corta o antigo na hora.
--
-- O que é da casa (quanto o motoboy ganha, os nomes) NÃO sai na página
-- pública do cardápio.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 0) A CONFIGURAÇÃO ganha `motoboy` (a do 72, com a chave a mais)
-- ---------------------------------------------------------------------------
create or replace function public.cfg_pedidos(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'aceitando', coalesce((p->>'aceitando')::boolean, true),
    'entrega',   coalesce((p->>'entrega')::boolean, true),
    'retirada',  coalesce((p->>'retirada')::boolean, true),
    'taxaPadrao', greatest(coalesce(case when p->>'taxaPadrao' ~ '^[0-9]+([.][0-9]+)?$'
                                         then (p->>'taxaPadrao')::numeric end, 0), 0),
    'taxas', coalesce((select jsonb_agg(jsonb_build_object(
                         'bairro', btrim(t->>'bairro'),
                         'taxa', greatest(coalesce(case when t->>'taxa' ~ '^[0-9]+([.][0-9]+)?$'
                                                        then (t->>'taxa')::numeric end, 0), 0)))
                         from jsonb_array_elements(case when jsonb_typeof(p->'taxas') = 'array'
                                                        then p->'taxas' else '[]'::jsonb end) t
                        where coalesce(btrim(t->>'bairro'), '') <> ''), '[]'::jsonb),
    'minimo', greatest(coalesce(case when p->>'minimo' ~ '^[0-9]+([.][0-9]+)?$'
                                     then (p->>'minimo')::numeric end, 0), 0),
    'tempo', nullif(left(btrim(coalesce(p->>'tempo', '')), 40), ''),
    'pagamentos', coalesce((select jsonb_agg(x) from jsonb_array_elements_text(
                              case when jsonb_typeof(p->'pagamentos') = 'array'
                                   then p->'pagamentos' else '[]'::jsonb end) x
                             where x in ('pix','dinheiro','debito','credito','cartao')),
                           '["pix","dinheiro","debito","credito"]'::jsonb),
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
    -- 75: quanto o motoboy ganha.
    'motoboy', jsonb_build_object(
       'modo',   case when p->'motoboy'->>'modo' = 'fixo' then 'fixo' else 'taxa' end,
       'valor',  least(greatest(coalesce(case when p->'motoboy'->>'valor' ~ '^[0-9]{1,4}([.][0-9]+)?$'
                                              then (p->'motoboy'->>'valor')::numeric end, 0), 0), 1000),
       'diaria', least(greatest(coalesce(case when p->'motoboy'->>'diaria' ~ '^[0-9]{1,4}([.][0-9]+)?$'
                                              then (p->'motoboy'->>'diaria')::numeric end, 0), 0), 5000)),
    'fidelidade', jsonb_build_object(
       'ligado',   coalesce((p->'fidelidade'->>'ligado')::boolean, false),
       'pedidos',  least(greatest(coalesce(case when p->'fidelidade'->>'pedidos' ~ '^[0-9]{1,2}$'
                                                then (p->'fidelidade'->>'pedidos')::int end, 10), 2), 50),
       'desconto', least(greatest(coalesce(case when p->'fidelidade'->>'desconto' ~ '^[0-9]{1,2}([.][0-9]+)?$'
                                                then (p->'fidelidade'->>'desconto')::numeric end, 10), 1), 50)))
  from (select case when jsonb_typeof(s.cfg->'pedidos') = 'object'
                    then s.cfg->'pedidos' else '{}'::jsonb end as p
          from public.saloes s where s.id = p_salao) x
$$;

-- A página pública não leva nem os nomes nem quanto o motoboy ganha.
create or replace function public.pedidos_da_casa(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.saloes; c jsonb;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
  if s.id is null then return jsonb_build_object('ligado', false); end if;
  c := public.cfg_pedidos(s.id);
  return (c - 'entregadores' - 'motoboy') || jsonb_build_object(
    'ligado', s.tipo = 'restaurante' and coalesce(public.recurso_bool(s.id, 'loja'), false),
    'aberto', (c->>'aceitando')::boolean and public.aberto_agora(s.id),
    'servicosTambem', coalesce(s.cfg->>'usaServicos', '') = 'true');
end $$;

-- ---------------------------------------------------------------------------
-- 1) A CONTA DE CADA ENTREGADOR no período (uso interno: quem chama confere
--    a permissão). `p_nome` nulo = todos.
-- ---------------------------------------------------------------------------
create or replace function public.contas_dos_entregadores(p_salao uuid, p_de date, p_ate date, p_nome text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_fuso text; m jsonb;
begin
  select coalesce(fuso, 'America/Sao_Paulo') into v_fuso from public.saloes where id = p_salao;
  m := public.cfg_pedidos(p_salao)->'motoboy';
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'entregador', x.quem, 'entregas', x.n, 'dias', x.dias,
             'taxas', x.taxas, 'total', x.total, 'dinheiro', x.dinheiro, 'troco', x.troco,
             'ganha', x.ganha, 'saldo', x.dinheiro - x.ganha)
           order by x.n desc, x.quem)
      from (select y.*,
                   case when y.quem = 'Sem entregador' then 0
                        else (case when m->>'modo' = 'fixo' then y.n * (m->>'valor')::numeric else y.taxas end)
                             + y.dias * (m->>'diaria')::numeric end as ganha
              from (select coalesce(p.entregador, 'Sem entregador') as quem, count(*) as n,
                           count(distinct (p.entregue_em at time zone v_fuso)::date) as dias,
                           coalesce(sum(p.taxa_entrega), 0) as taxas, coalesce(sum(p.total), 0) as total,
                           coalesce(sum(p.total) filter (where p.pagamento = 'dinheiro'), 0) as dinheiro,
                           coalesce(sum(p.troco_para - p.total) filter (where p.pagamento = 'dinheiro'
                                       and p.troco_para > p.total), 0) as troco
                      from public.pedidos p
                     where p.salao_id = p_salao and p.status = 'entregue' and p.tipo_entrega = 'entrega'
                       and (p.entregue_em at time zone v_fuso)::date between p_de and p_ate
                       and (p_nome is null or p.entregador = p_nome)
                     group by 1) y) x), '[]'::jsonb);
end $$;

-- O acerto da tela (o do 71, agora com o dinheiro e quanto cada um ganha).
create or replace function public.acerto_entregadores(p_salao uuid, p_de date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão veem o acerto.' using errcode = 'insufficient_privilege';
  end if;
  return public.contas_dos_entregadores(p_salao, p_de, p_ate, null);
end $$;

-- ---------------------------------------------------------------------------
-- 2) O LINK DE CADA ENTREGADOR
-- ---------------------------------------------------------------------------
create table if not exists public.entregador_links (
  salao_id  uuid not null references public.saloes(id) on delete cascade,
  nome      text not null,
  token     uuid not null default gen_random_uuid() unique,
  criado_em timestamptz not null default now(),
  primary key (salao_id, nome)
);
alter table public.entregador_links enable row level security;
alter table public.entregador_links force row level security;
revoke all on public.entregador_links from anon, authenticated;

-- A gestão pega (ou troca, com p_novo) o link de quem está na lista.
create or replace function public.link_do_entregador(p_salao uuid, p_nome text, p_novo boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := left(btrim(coalesce(p_nome, '')), 40); v_token uuid;
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão mandam o link do entregador.' using errcode = 'insufficient_privilege';
  end if;
  if not (public.cfg_pedidos(p_salao)->'entregadores') ? v_nome then
    raise exception 'Ponha o entregador na lista (Entrega e pagamento) antes.' using errcode = 'check_violation';
  end if;
  insert into public.entregador_links (salao_id, nome) values (p_salao, v_nome)
  on conflict (salao_id, nome) do update
     set token = case when coalesce(p_novo, false) then gen_random_uuid() else entregador_links.token end,
         criado_em = case when coalesce(p_novo, false) then now() else entregador_links.criado_em end
  returning token into v_token;
  return jsonb_build_object('nome', v_nome, 'token', v_token);
end $$;

-- Quem é o dono do link — e só vale se o nome ainda estiver na lista da casa.
create or replace function public.entregador_do_link(p_token uuid)
returns public.entregador_links language sql stable security definer set search_path = public as $$
  select l.* from public.entregador_links l join public.saloes s on s.id = l.salao_id
   where l.token = p_token and s.status = 'ativo'
     and (public.cfg_pedidos(l.salao_id)->'entregadores') ? l.nome
$$;

-- O que o entregador vê: as entregas com ele e o resumo do dia.
create or replace function public.entregas_do_entregador(p_token uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l public.entregador_links; s public.saloes; v_hoje date;
begin
  l := public.entregador_do_link(p_token);
  if l.salao_id is null then return jsonb_build_object('ok', false); end if;
  select * into s from public.saloes where id = l.salao_id;
  v_hoje := (now() at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date;
  return jsonb_build_object(
    'ok', true, 'entregador', l.nome, 'casa', s.nome,
    'telefoneCasa', coalesce(s.whatsapp, s.telefone),
    'cidade', concat_ws(' - ', nullif(btrim(s.endereco->>'cidade'), ''), nullif(btrim(s.endereco->>'uf'), '')),
    'caminho', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'numero', p.numero, 'nome', p.nome, 'telefone', p.telefone,
        'endereco', p.endereco, 'bairro', p.bairro, 'total', p.total, 'pagamento', p.pagamento,
        'troco', p.troco_para, 'observacao', p.observacao, 'saiuEm', p.saiu_em,
        'itens', (select coalesce(jsonb_agg(jsonb_build_object('nome', i.nome, 'quantidade', i.quantidade)
                    order by i.ordem), '[]'::jsonb) from public.pedido_itens i where i.pedido_id = p.id))
        order by p.saiu_em, p.numero)
      from public.pedidos p
     where p.salao_id = l.salao_id and p.status = 'saiu' and p.tipo_entrega = 'entrega' and p.entregador = l.nome), '[]'::jsonb),
    'hoje', coalesce(public.contas_dos_entregadores(l.salao_id, v_hoje, v_hoje, l.nome)->0, jsonb_build_object(
        'entregador', l.nome, 'entregas', 0, 'dinheiro', 0, 'ganha', 0, 'saldo', 0)),
    'entregues', coalesce((select jsonb_agg(jsonb_build_object('numero', p.numero, 'bairro', p.bairro,
        'total', p.total, 'pagamento', p.pagamento, 'entregueEm', p.entregue_em) order by p.entregue_em desc)
      from public.pedidos p
     where p.salao_id = l.salao_id and p.status = 'entregue' and p.tipo_entrega = 'entrega' and p.entregador = l.nome
       and (p.entregue_em at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date = v_hoje), '[]'::jsonb));
end $$;

-- O entregador marca "Entregue" — só pedido que está com ele, a caminho.
create or replace function public.entregador_entregou(p_token uuid, p_pedido uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare l public.entregador_links; v public.pedidos;
begin
  l := public.entregador_do_link(p_token);
  if l.salao_id is null then
    raise exception 'Este link de entregador não vale mais. Peça outro ao restaurante.' using errcode = 'insufficient_privilege';
  end if;
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or v.salao_id <> l.salao_id or v.entregador is distinct from l.nome then
    raise exception 'Este pedido não está com você.' using errcode = 'insufficient_privilege';
  end if;
  if v.status <> 'saiu' then
    raise exception 'Este pedido não está mais a caminho.' using errcode = 'check_violation';
  end if;
  update public.pedidos set status = 'entregue', entregue_em = now() where id = v.id;
  update public.notificacoes set status = 'cancelado', motivo = 'o pedido mudou de etapa'
   where pedido_id = v.id and status = 'pendente';
  return jsonb_build_object('ok', true, 'numero', v.numero);
end $$;

revoke all on function public.contas_dos_entregadores(uuid, date, date, text) from public, anon, authenticated;
revoke all on function public.entregador_do_link(uuid) from public, anon, authenticated;
revoke all on function public.acerto_entregadores(uuid, date, date) from public, anon;
grant execute on function public.acerto_entregadores(uuid, date, date) to authenticated;
revoke all on function public.link_do_entregador(uuid, text, boolean) from public, anon;
grant execute on function public.link_do_entregador(uuid, text, boolean) to authenticated;
revoke all on function public.entregas_do_entregador(uuid) from public;
grant execute on function public.entregas_do_entregador(uuid) to anon, authenticated;
revoke all on function public.entregador_entregou(uuid, uuid) from public;
grant execute on function public.entregador_entregou(uuid, uuid) to anon, authenticated;
revoke all on function public.cfg_pedidos(uuid) from public, anon, authenticated;
revoke all on function public.pedidos_da_casa(text) from public;
grant execute on function public.pedidos_da_casa(text) to anon, authenticated;

-- ###########################################################################
-- ## 76_plano_a_venda.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — plano desativado não se vende (76)
--
-- O PediHub desligou os planos que vieram do AgendaPro (Básico, Dupla,
-- Equipe, Restaurante). A tela só oferece Grátis, Essencial e Profissional,
-- mas o banco aceitava abrir a cobrança de QUALQUER plano que existisse: uma
-- chamada montada à mão comprava o Básico (R$ 49,90, com loja e caixa) por
-- menos que o Essencial (R$ 69,90).
--
-- Agora abrir a cobrança (Pix) e preparar o cartão recusam plano desativado
-- — a não ser para quem JÁ está nele (renovar não é comprar de novo).
--
-- E a recusa de módulo (`exigir_recurso`) deixa de mandar o dono para o
-- "plano Básico", que não existe mais: diz Essencial, e o plano mínimo de um
-- módulo adicional sai só dos planos à venda.
-- ===========================================================================

create or replace function public.exigir_plano_a_venda(p_salao uuid, p_plano text)
returns void language plpgsql stable security definer set search_path = public as $$
begin
  if exists (select 1 from public.planos where codigo = p_plano and not ativo)
     and not exists (select 1 from public.assinaturas where salao_id = p_salao and plano = p_plano)
     and not public.is_super() then
    raise exception 'Este plano não está mais à venda. Escolha um dos planos da tela.'
      using errcode = 'check_violation';
  end if;
end $$;
revoke all on function public.exigir_plano_a_venda(uuid, text) from public, anon, authenticated;
grant execute on function public.exigir_plano_a_venda(uuid, text) to service_role;

-- O Pix (a do 13, com a conferência a mais).
create or replace function public.abrir_cobranca(
  p_salao uuid, p_plano text, p_metodo text, p_quem uuid)
returns public.cobrancas
language plpgsql security definer set search_path = public as $$
declare
  v_preco numeric(10,2);
  v_itens jsonb;
  v_dias  int;
  v_ja    public.cobrancas;
  v_nova  public.cobrancas;
begin
  if p_quem is null then
    raise exception 'Cobrança sem responsável.' using errcode = 'check_violation';
  end if;
  if not exists (
        select 1 from public.vinculos v
         where v.perfil_id = p_quem and v.salao_id = p_salao
           and v.status = 'ativo' and v.papel in ('dono','admin'))
     and not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  /* ⚠ BOLETO SAIU DA VENDA — mas a coluna e o histórico ficam.

     A tarifa do boleto é FIXA por emissão. Num plano de entrada de R$ 57 ela
     pesava mais de 6% da mensalidade: cinco vezes o que pesa num plano de
     R$ 297. Somado à compensação de até três dias úteis, com o restaurante sem plano
     enquanto espera, ele não se pagava.

     A recusa mora AQUI, e não só no botão da tela: esconder botão não é
     validação, e quem chamar a função na mão tem que levar o mesmo não.

     `'boleto'` continua valendo no `check` da tabela e no histórico. Cobrança
     de boleto já emitida precisa continuar sendo lida, paga e conciliada — o
     que acabou foi emitir nova. Apagar o valor do domínio quebraria a
     renovação de quem está com um boleto em aberto agora. */
  if p_metodo = 'boleto' then
    raise exception 'O boleto foi descontinuado. Use o Pix.'
      using errcode = 'check_violation';
  end if;
  if p_metodo <> 'pix' then
    raise exception 'Forma de pagamento desconhecida.' using errcode = 'check_violation';
  end if;

  -- O preço do plano PARA ESTE RESTAURANTE (1b): o normal, ou o especial dele —
  -- mais os módulos adicionais que ele contratou (46_adicionais).
  if not exists (select 1 from public.planos where codigo = p_plano) then
    raise exception 'Plano não encontrado.' using errcode = 'check_violation';
  end if;
  -- 76: plano desativado não se vende mais (só renova quem já está nele).
  perform public.exigir_plano_a_venda(p_salao, p_plano);
  v_itens := public.itens_da_mensalidade(p_salao, p_plano);
  v_preco := public.soma_dos_itens(v_itens);
  if v_preco is null then
    raise exception 'Plano não encontrado.' using errcode = 'check_violation';
  end if;
  -- Plano sem preço não se compra: é o Grátis ou o teste, e cobrar R$ 0,00
  -- só serviria para o Mercado Pago recusar com uma mensagem ilegível.
  if v_preco <= 0 then
    raise exception 'Este plano não é pago.' using errcode = 'check_violation';
  end if;

  /* Já existe uma pendente? Devolve ELA, em vez de abrir outra.
     E só se for do mesmo plano e da mesma forma — quem estava no Pix e
     resolveu ir de boleto, ou subiu de plano, precisa de uma cobrança nova.
     A antiga é cancelada aqui mesmo, para o índice parcial não brigar.

     ⚠ E "pendente" aqui significa pendente QUE O DONO PODE PAGAR NA MÃO.
     A tentativa recusada do cartão também fica `pendente`, e sem o filtro ela
     entrava nesta consulta: o dono que saiu do cartão e clicava em Pix via a
     linha do cartão ser cancelada no lugar — apagando o registro da tentativa
     automática, que é o rastro de por que a renovação falhou.
     Sem contar que várias podem coexistir (o índice parcial passou a ignorá-
     las), e `select into` com muitas linhas pega uma qualquer.
     Mesma regra do `ux_cobranca_aberta`, do `minha_cobranca` e do
     `assinaturas_a_vencer` — são os quatro lugares que precisam dela. */
  select * into v_ja from public.cobrancas
   where salao_id = p_salao and status = 'pendente'
     and metodo <> 'cartao'
   for update;

  if found then
    -- E do mesmo VALOR: contratou um módulo depois de gerar o Pix, o Pix
    -- velho não serve mais (46_adicionais).
    if v_ja.plano = p_plano and v_ja.metodo = p_metodo and v_ja.vence_em > now()
       and v_ja.valor = v_preco then
      return v_ja;
    end if;
    update public.cobrancas set status = 'cancelada' where id = v_ja.id;
  end if;

  -- Pix vence em 24h: tempo de a pessoa pagar sem a cobrança envelhecer no
  -- painel. Boleto precisa de mais, porque compensa em dia útil.
  v_dias := case when p_metodo = 'boleto' then 3 else 1 end;

  insert into public.cobrancas (salao_id, plano, valor, metodo, vence_em, aberta_por, itens)
  values (p_salao, p_plano, v_preco, p_metodo,
          now() + make_interval(days => v_dias), p_quem, v_itens)
  returning * into v_nova;

  return v_nova;
end $$;
revoke all on function public.abrir_cobranca(uuid, text, text, uuid) from public, anon, authenticated;
grant execute on function public.abrir_cobranca(uuid, text, text, uuid) to service_role;

-- O cartão (a do 23, com a conferência a mais).
create or replace function public.preparar_cartao(
  p_salao uuid, p_plano text, p_quem uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_preco numeric(10,2);
  v_nome  text;
  v_pre   text;
  v_pag   jsonb;
begin
  if p_quem is null then
    raise exception 'Assinatura sem responsável.' using errcode = 'check_violation';
  end if;
  if not exists (
        select 1 from public.vinculos v
         where v.perfil_id = p_quem and v.salao_id = p_salao
           and v.status = 'ativo' and v.papel in ('dono','admin'))
     and not public.is_super() then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;

  select preco_mes, nome into v_preco, v_nome
    from public.planos where codigo = p_plano;
  -- 76: plano desativado não se vende mais (só renova quem já está nele).
  if v_preco is not null then perform public.exigir_plano_a_venda(p_salao, p_plano); end if;
  -- Com o preço especial do restaurante, se houver (13_cobranca, 1b), e os módulos
  -- adicionais dele (46_adicionais): a mensalidade do cartão nasce aqui e se
  -- repete todo mês.
  if v_preco is not null then v_preco := public.valor_da_mensalidade(p_salao, p_plano); end if;
  if v_preco is null then
    raise exception 'Plano não encontrado.' using errcode = 'check_violation';
  end if;
  if v_preco <= 0 then
    raise exception 'Este plano não é pago.' using errcode = 'check_violation';
  end if;

  /* ⚠ E SEM LINHA EM `assinaturas` NÃO SE CRIA PRÉ-APROVAÇÃO NENHUMA.

     Esta é a metade que PREVINE; o `returning` do `ligar_cartao` é a metade
     que denuncia. Sem ela, um restaurante sem assinatura passava por aqui, a borda
     criava a pré-aprovação no Mercado Pago, e o cartão do dono começava a ser
     debitado todo mês — sem linha nenhuma para o `registrar_recorrencia`
     encontrar depois. Cobrança de verdade, renovação nenhuma.

     A conferência é pela LINHA, não pela coluna: `mp_preapproval` nulo é o
     estado legítimo de quem ainda não pôs cartão. */
  select mp_preapproval into v_pre
    from public.assinaturas where salao_id = p_salao;
  if not found then
    raise exception 'Este restaurante não tem assinatura para renovar.'
      using errcode = 'check_violation';
  end if;

  v_pag := public.dados_do_pagador(p_salao);

  /* `jaLigado` é o que faz a borda recusar em vez de criar uma segunda
     pré-aprovação. Duas ativas no mesmo restaurante é cobrança dobrada todo mês, e
     o dono só descobre na fatura. Trocar de plano no cartão é cancelar e
     assinar de novo — dois cliques, e nenhum deles cobra em duplicidade. */
  return jsonb_build_object(
    'plano',     p_plano,
    'nomePlano', v_nome,
    'valor',     v_preco,
    'email',     v_pag->>'email',
    'nome',      v_pag->>'nome',
    'jaLigado',  v_pre is not null);
end $$;
revoke all on function public.preparar_cartao(uuid, text, uuid) from public, anon, authenticated;
grant execute on function public.preparar_cartao(uuid, text, uuid) to service_role;

-- A recusa de módulo (a do 46, com os planos do PediHub).
create or replace function public.exigir_recurso(p_salao uuid, p_chave text, p_nome text)
returns void language plpgsql stable set search_path = public as $$
declare v_nome text; v_minimo text;
begin
  if coalesce(public.recurso_bool(p_salao, p_chave), false) then return; end if;
  begin
    select ad.nome,
           (select pl.nome from public.planos pl where pl.codigo = any(ad.planos) and pl.ativo
             order by pl.preco_mes, pl.ordem limit 1)
      into v_nome, v_minimo
      from public.adicionais ad where ad.recurso = p_chave order by ad.ordem limit 1;
  exception when insufficient_privilege then v_nome := null;
  end;
  if v_nome is not null then
    raise exception '% faz parte do módulo adicional %, a partir do plano %. Contrate em Meu plano.',
      p_nome, v_nome, coalesce(v_minimo, 'Essencial')
      using errcode = 'check_violation';
  end if;
  raise exception '% está disponível a partir do plano Essencial.', p_nome
    using errcode = 'check_violation';
end $$;

-- ###########################################################################
-- ## 77_garcom_sem_ficha.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — o garçom entra sem "ficha de agenda"; o aviso no celular é do
-- pedido que chega de fora (77)
--
-- 1. O CONVITE DO GARÇOM. O convite de "Atendente / garçom" exigia escolher
--    a ficha da pessoa na Equipe ("de quem é a agenda") — a coluna dela na
--    agenda do salão. O restaurante não tem agenda, e a aba Equipe dele nem
--    mostra fichas: o dono não tinha como convidar o garçom. O garçom não
--    precisa de ficha: o nome em cada item que ele lança vem do cadastro dele
--    (73). No restaurante, o convite de garçom sem ficha agora vale.
--
-- 2. O AVISO NO CELULAR (59). Tocava o celular da equipe a cada pedido — até
--    o que o próprio garçom lança na mesa, ou o de telefone que o caixa
--    digita. Agora só o que chega de FORA (o link e o QR da mesa); e o de
--    mesa diz a mesa, não "retirada".
-- ===========================================================================

create or replace function public.criar_convite(
  p_salao uuid, p_papel text, p_para_quem text default null,
  p_profissional uuid default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_token uuid;
  pr public.profissionais%rowtype;
  v_restaurante boolean;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Só quem administra o restaurante pode convidar.'
      using errcode = 'insufficient_privilege';
  end if;
  if p_papel not in ('admin','recepcao','profissional') then
    raise exception 'Papel inválido para convite.' using errcode = 'check_violation';
  end if;
  select coalesce(tipo, 'restaurante') = 'restaurante' into v_restaurante from public.saloes where id = p_salao;

  if p_papel = 'profissional' and p_profissional is null and not coalesce(v_restaurante, false) then
    raise exception 'Escolha quem é a pessoa. Cadastre-a em Equipe antes de dar o login.'
      using errcode = 'check_violation';
  end if;
  if p_papel = 'profissional' and p_profissional is not null then
    select * into pr from public.profissionais where id = p_profissional;
    -- Ficha de OUTRO restaurante seria dar acesso ao que é alheio.
    if pr.id is null or pr.salao_id <> p_salao then
      raise exception 'Esta pessoa não é deste restaurante.' using errcode = 'check_violation';
    end if;
    -- E ficha que já tem dono não se entrega duas vezes.
    if pr.perfil_id is not null then
      raise exception '% já tem login.', pr.nome using errcode = 'check_violation';
    end if;
  elsif p_papel <> 'profissional' then
    p_profissional := null;   -- caixa/balcão e admin não têm ficha
  end if;

  insert into public.convites_equipe
         (salao_id, papel, para_quem, profissional_id, criado_por)
       values (p_salao, p_papel,
               nullif(btrim(coalesce(p_para_quem, '')), ''),
               p_profissional, auth.uid())
    returning token into v_token;

  return jsonb_build_object('token', v_token);
end $$;
revoke all on function public.criar_convite(uuid, text, text, uuid) from public;
grant execute on function public.criar_convite(uuid, text, text, uuid) to authenticated;

create or replace function public.tg_push_pedido()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  -- Quem lançou foi a própria equipe (garçom na mesa, telefone, balcão):
  -- não há o que avisar a ela mesma.
  if coalesce(new.origem, 'link') <> 'link' then return null; end if;
  perform public.push_avisar(new.salao_id, public.push_quem_cuida(new.salao_id),
    'Pedido novo',
    coalesce(nullif(btrim(coalesce(new.nome, '')), ''), 'Cliente')
      || ' · R$ ' || replace(to_char(coalesce(new.total, 0), 'FM999990.00'), '.', ',')
      || case new.tipo_entrega when 'entrega' then ' · entrega'
                               when 'mesa' then ' · mesa ' || coalesce(new.mesa, '')
                               else ' · retirada' end,
    './app.html#pedidos',
    'pedido:' || new.id);
  return null;
end $$;
revoke all on function public.tg_push_pedido() from public, anon, authenticated;

-- ###########################################################################
-- ## 78_fidelidade_pelo_celular.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — o cartão fidelidade reconhece a cliente pelo celular (78)
--
-- A fidelidade conta os pedidos ENTREGUES do mesmo celular, naquele
-- restaurante, sem login. Só que o celular era comparado como foi digitado:
-- "(51) 99999-8888" e "+55 51 99999-8888" viravam duas pessoas, e quem pediu
-- uma vez digitando e outra com o preenchimento automático do celular via o
-- cartão recomeçar do zero. O mesmo valia para a trava de "3 pedidos ainda
-- não aceitos" do mesmo número.
--
-- Agora o pedido grava o celular sempre no formato nacional (sem o 55), o
-- mesmo da ficha da cliente (05) e do cupom (68), e os pedidos antigos são
-- acertados uma vez. O WhatsApp e o link do entregador já põem o 55 na hora
-- de chamar (telefone55, enviar-notificacoes).
-- ===========================================================================

-- 0) A conta do formato nacional (a mesma do 09). Repetida aqui porque quem
--    ATUALIZA um banco antigo pelo 98_modulos.sql pode não ter o 09 — e o
--    acerto dos pedidos, lá embaixo, chama esta função na hora.
create or replace function public.telefone_nacional(p_tel text)
returns text language sql immutable set search_path = public as $$
  select case when length(d) >= 12 and left(d, 2) = '55' then substr(d, 3) else d end
    from (select public.so_digitos(p_tel) as d) t
$$;

-- 1) O núcleo do pedido (o do 72), com o celular no formato nacional.
create or replace function public.registrar_pedido(p_salao uuid, p_pedido jsonb, p_origem text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s          public.saloes;
  c          jsonb;
  v_nome     text;
  v_tel      text;
  v_modo     text;
  v_end      jsonb;
  v_bairro   text;
  v_taxa     numeric(10,2) := 0;
  v_pag      text;
  v_troco    numeric(10,2);
  v_obs      text;
  v_subtotal numeric(10,2) := 0;
  v_total    numeric(10,2);
  v_cliente  uuid;
  v_pedido   uuid;
  v_numero   bigint;
  v_token    uuid;
  v_ordem    smallint := 0;
  v_qtd      int;
  v_item     jsonb;
  v_calc     jsonb;
  v_linhas   jsonb := '[]'::jsonb;
  v_cod      text;
  v_cupom    jsonb;
  v_desc     numeric(10,2) := 0;
  pr         record;
  v_link     boolean := coalesce(p_origem, 'link') = 'link';
  v_mesa     text;
  v_fid      boolean := false;
  v_fcfg     jsonb;
  v_entreg   int;
  v_resg     int;
begin
  select * into s from public.saloes where id = p_salao and status = 'ativo';
  if s.id is null then
    raise exception 'Estabelecimento não encontrado.' using errcode = 'no_data_found';
  end if;
  if s.tipo <> 'restaurante' then
    raise exception 'Este estabelecimento não recebe pedidos pelo link.'
      using errcode = 'check_violation';
  end if;
  if not coalesce(public.recurso_bool(s.id, 'loja'), false) then
    raise exception 'Os pedidos pelo link não estão disponíveis para este estabelecimento agora.'
      using errcode = 'check_violation';
  end if;
  c := public.cfg_pedidos(s.id);
  if v_link and not (c->>'aceitando')::boolean then
    raise exception 'O % não está recebendo pedidos agora.', s.nome
      using errcode = 'check_violation';
  end if;
  if v_link and not public.aberto_agora(s.id) then
    raise exception 'O % está fechado agora. Os pedidos voltam quando abrir.', s.nome
      using errcode = 'check_violation';
  end if;

  v_nome := nullif(left(btrim(coalesce(p_pedido->>'nome', '')), 80), '');
  /* (78) O MESMO CELULAR É A MESMA PESSOA. Gravado sempre sem o 55 na frente,
     como a ficha da cliente (05) e o cupom (68). Antes, "(51) 99999-8888" e
     "+55 51 99999-8888" — o celular preenche sozinho no formato internacional
     — contavam como duas clientes: o cartão fidelidade recomeçava do zero. */
  v_tel  := public.telefone_nacional(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  -- No balcão o telefone é opcional (quem pede no caixa não precisa dar).
  -- Na mesa (71) o telefone é opcional: quem pede está ali, sentado.
  if ((v_link and coalesce(p_pedido->>'entrega', '') <> 'mesa') or v_tel is not null)
     and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');

  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada', 'mesa') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
  -- A mesa (71): o número vem do QR da mesa; no link, tem de existir.
  if v_modo = 'mesa' then
    v_mesa := nullif(left(btrim(coalesce(p_pedido->>'mesa', '')), 10), '');
    if v_link and (coalesce((c->>'mesas')::int, 0) = 0
                   or v_mesa !~ '^[0-9]{1,3}$' or v_mesa::int < 1 or v_mesa::int > (c->>'mesas')::int) then
      raise exception 'Esta mesa não recebe pedido pelo link. Chame o garçom.' using errcode = 'check_violation';
    end if;
    if v_mesa is null then
      raise exception 'Diga o número da mesa.' using errcode = 'check_violation';
    end if;
  end if;
  if v_link and v_modo <> 'mesa' and not (c->>v_modo)::boolean then
    raise exception '%', case v_modo when 'entrega' then 'Este estabelecimento não faz entrega — só retirada.'
                                     else 'Este estabelecimento não faz retirada — só entrega.' end
      using errcode = 'check_violation';
  end if;

  if v_modo = 'entrega' then
    v_end := case when jsonb_typeof(p_pedido->'endereco') = 'object' then p_pedido->'endereco' else '{}'::jsonb end;
    v_end := jsonb_build_object(
      'rua',         nullif(left(btrim(coalesce(v_end->>'rua', '')), 120), ''),
      'numero',      nullif(left(btrim(coalesce(v_end->>'numero', '')), 20), ''),
      'complemento', nullif(left(btrim(coalesce(v_end->>'complemento', '')), 80), ''),
      'bairro',      nullif(left(btrim(coalesce(v_end->>'bairro', '')), 80), ''),
      'referencia',  nullif(left(btrim(coalesce(v_end->>'referencia', '')), 120), ''));
    if v_end->>'rua' is null or v_end->>'numero' is null or v_end->>'bairro' is null then
      raise exception 'Para entregar, preencha a rua, o número e o bairro.'
        using errcode = 'check_violation';
    end if;
    v_bairro := v_end->>'bairro';
    if jsonb_array_length(c->'taxas') > 0 then
      select (t->>'taxa')::numeric, t->>'bairro' into v_taxa, v_bairro
        from jsonb_array_elements(c->'taxas') t
       where public.virar_slug(t->>'bairro') = public.virar_slug(v_end->>'bairro')
       limit 1;
      if not found then
        if v_link then
          raise exception 'O % não entrega no bairro %.', s.nome, v_end->>'bairro'
            using errcode = 'check_violation';
        end if;
        v_taxa := 0;
        v_bairro := v_end->>'bairro';
      end if;
      v_end := v_end || jsonb_build_object('bairro', v_bairro);
    else
      v_taxa := (c->>'taxaPadrao')::numeric;
    end if;
    -- No balcão a taxa pode ser combinada na hora, e vale a digitada.
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;

  v_pag := p_pedido->>'pagamento';
  if v_pag is null or v_pag not in ('pix', 'dinheiro', 'debito', 'credito', 'cartao', 'na_mesa')
     or (v_pag = 'na_mesa' and v_modo <> 'mesa')
     or (v_link and v_pag <> 'na_mesa' and not (c->'pagamentos') ? v_pag) then
    raise exception 'Escolha como vai pagar.' using errcode = 'check_violation';
  end if;
  v_obs := nullif(left(btrim(coalesce(p_pedido->>'observacao', '')), 300), '');

  if jsonb_typeof(p_pedido->'itens') <> 'array' or jsonb_array_length(p_pedido->'itens') = 0 then
    raise exception 'O pedido está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_pedido->'itens') > 50 then
    raise exception 'Itens demais num pedido só.' using errcode = 'check_violation';
  end if;

  if v_link and v_tel <> '' and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.telefone = v_tel and p.status = 'recebido') >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;

  -- O preço de cada item sai do cadastro — agora com as opções (67).
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    select pr2.id, pr2.nome, pr2.preco, pr2.preco_visivel into pr
      from public.produtos pr2
     where pr2.id::text = coalesce(v_item->>'produto', '') and pr2.salao_id = s.id
       and pr2.ativo and (pr2.venda_online or not v_link);
    if pr.id is null then
      raise exception 'Um dos itens saiu do cardápio. Confira o pedido.'
        using errcode = 'check_violation';
    end if;
    if v_link and not pr.preco_visivel then
      raise exception 'O item % está sem preço no cardápio e não pode ser pedido pelo link.', pr.nome
        using errcode = 'check_violation';
    end if;
    begin
      v_calc := public.preco_com_opcoes(pr.id, pr.preco, v_item->'opcoes');
    exception when check_violation then
      raise exception '%: %', pr.nome, sqlerrm using errcode = 'check_violation';
    end;
    v_subtotal := v_subtotal + (v_calc->>'preco')::numeric * v_qtd;
    v_linhas := v_linhas || jsonb_build_object(
      'produto', pr.id,
      'nome', left(pr.nome || coalesce(' — ' || nullif(v_calc->>'texto', ''), ''), 400),
      'preco', (v_calc->>'preco')::numeric, 'quantidade', v_qtd,
      'opcoes', case when jsonb_array_length(v_calc->'opcoes') > 0 then v_calc->'opcoes' end,
      'observacao', nullif(left(btrim(coalesce(v_item->>'observacao', '')), 160), ''));
  end loop;

  if v_link and v_modo <> 'mesa' and v_subtotal < (c->>'minimo')::numeric then
    raise exception 'O pedido mínimo é de %.', public.reais((c->>'minimo')::numeric)
      using errcode = 'check_violation';
  end if;
  /* O cupom (68): sobre o subtotal dos itens, nunca sobre a entrega. O
     mínimo do pedido é conferido ANTES do desconto, como em todo delivery. */
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
  /* A FIDELIDADE (71): a cada N pedidos entregues para o mesmo WhatsApp, o
     próximo sai com o desconto — sozinho, sem código. Não soma com cupom:
     quem digitou um cupom fica com ele, e a fidelidade espera o próximo. */
  v_fcfg := c->'fidelidade';
  if v_cupom is null and v_tel <> '' and coalesce((v_fcfg->>'ligado')::boolean, false) then
    select count(*) filter (where p.status = 'entregue'),
           count(*) filter (where p.cupom_codigo = 'FIDELIDADE' and p.status <> 'cancelado')
      into v_entreg, v_resg
      from public.pedidos p where p.salao_id = s.id and p.telefone = v_tel;
    if v_entreg / greatest((v_fcfg->>'pedidos')::int, 1) > v_resg then
      v_desc := round(v_subtotal * (v_fcfg->>'desconto')::numeric / 100, 2);
      v_fid := true;
    end if;
  end if;
  v_total := v_subtotal - v_desc + v_taxa;

  if v_pag = 'dinheiro' and coalesce(p_pedido->>'troco', '') <> '' then
    if not (p_pedido->>'troco') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
      raise exception 'Confira o valor do troco.' using errcode = 'check_violation';
    end if;
    v_troco := replace(p_pedido->>'troco', ',', '.')::numeric;
    if v_troco < v_total then
      raise exception 'O troco precisa ser para um valor maior que o total (%).', public.reais(v_total)
        using errcode = 'check_violation';
    end if;
  end if;

  if v_tel <> '' then
    begin
      v_cliente := public.ficha_do_cliente(s.id, v_nome, v_tel);
    exception when others then
      v_cliente := null;
    end;
  end if;

  v_numero := public.proximo_numero(s.id, 'pedido');
  insert into public.pedidos
    (salao_id, numero, cliente_id, nome, telefone, tipo_entrega, endereco, bairro,
     subtotal, taxa_entrega, total, pagamento, troco_para, observacao, cupom_codigo, desconto,
     origem, status, aceito_em, mesa)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' when v_fid then 'FIDELIDADE' end, v_desc,
          coalesce(p_origem, 'link'),
          case when v_link then 'recebido' else 'em_preparo' end,
          case when v_link then null else now() end,
          case when v_modo = 'mesa' then v_mesa end)
  returning id, token into v_pedido, v_token;

  if v_cupom is not null then
    insert into public.cupom_usos (cupom_id, salao_id, origem, telefone, desconto, pedido_id)
         values ((v_cupom->>'cupom_id')::uuid, s.id, 'produtos',
                 nullif(public.telefone_nacional(nullif(v_tel, '')), ''), v_desc, v_pedido);
  end if;

  for v_item in select value from jsonb_array_elements(v_linhas) loop
    v_ordem := v_ordem + 1;
    insert into public.pedido_itens (pedido_id, produto_id, nome, preco, quantidade, observacao, ordem, opcoes)
    values (v_pedido, (v_item->>'produto')::uuid, v_item->>'nome', (v_item->>'preco')::numeric,
            (v_item->>'quantidade')::int, v_item->>'observacao', v_ordem,
            case when jsonb_typeof(v_item->'opcoes') = 'array' then v_item->'opcoes' end);
  end loop;

  if v_link and (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;

  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'fidelidade', v_fid,
                            'status', case when v_link then 'recebido' else 'em_preparo' end);
end $$;

-- 2) Os pedidos que já existem: o mesmo formato, para a conta casar.
--    (Nenhum gatilho olha a troca do telefone: o 65 só olha o status.)
update public.pedidos
   set telefone = public.telefone_nacional(telefone)
 where telefone ~ '^55[0-9]{10,11}$';

-- ###########################################################################
-- ## 79_promocao.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — promoção nos itens do cardápio (79)
--
-- O dono põe um PREÇO DE PROMOÇÃO no item, e se quiser uma data de fim.
-- Enquanto vale:
--   * o link mostra o selo PROMOÇÃO, o preço cheio riscado e o novo, e uma
--     faixa de promoções logo na entrada (pedidos_da_casa().promocoes);
--   * o pedido — do link, do balcão ou do garçom — é cobrado no preço da
--     promoção. Quem decide é o banco (registrar_pedido), e não a tela.
-- Passou da data (no fuso do restaurante), volta sozinho ao preço normal.
-- Promoção igual ou maior que o preço não vale: o item fica no preço normal.
-- ===========================================================================

alter table public.produtos add column if not exists preco_promo numeric(10,2);
alter table public.produtos add column if not exists promo_ate date;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'produtos_preco_promo_positivo') then
    alter table public.produtos add constraint produtos_preco_promo_positivo
      check (preco_promo is null or preco_promo >= 0);
  end if;
end $$;

-- O preço que vale hoje. Uma conta só, usada pelo pedido e pelo link.
create or replace function public.preco_vigente(p_preco numeric, p_promo numeric, p_ate date, p_fuso text)
returns numeric language sql stable set search_path = public as $$
  select case when p_promo is not null and p_preco is not null and p_promo < p_preco
               and (p_ate is null
                    or p_ate >= (now() at time zone coalesce(nullif(p_fuso, ''), 'America/Sao_Paulo'))::date)
              then p_promo else p_preco end
$$;
revoke all on function public.preco_vigente(numeric, numeric, date, text) from public, anon, authenticated;

-- 1) O núcleo do pedido (o do 78), cobrando o preço da promoção.
create or replace function public.registrar_pedido(p_salao uuid, p_pedido jsonb, p_origem text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s          public.saloes;
  c          jsonb;
  v_nome     text;
  v_tel      text;
  v_modo     text;
  v_end      jsonb;
  v_bairro   text;
  v_taxa     numeric(10,2) := 0;
  v_pag      text;
  v_troco    numeric(10,2);
  v_obs      text;
  v_subtotal numeric(10,2) := 0;
  v_total    numeric(10,2);
  v_cliente  uuid;
  v_pedido   uuid;
  v_numero   bigint;
  v_token    uuid;
  v_ordem    smallint := 0;
  v_qtd      int;
  v_item     jsonb;
  v_calc     jsonb;
  v_linhas   jsonb := '[]'::jsonb;
  v_cod      text;
  v_cupom    jsonb;
  v_desc     numeric(10,2) := 0;
  pr         record;
  v_link     boolean := coalesce(p_origem, 'link') = 'link';
  v_mesa     text;
  v_fid      boolean := false;
  v_fcfg     jsonb;
  v_entreg   int;
  v_resg     int;
begin
  select * into s from public.saloes where id = p_salao and status = 'ativo';
  if s.id is null then
    raise exception 'Estabelecimento não encontrado.' using errcode = 'no_data_found';
  end if;
  if s.tipo <> 'restaurante' then
    raise exception 'Este estabelecimento não recebe pedidos pelo link.'
      using errcode = 'check_violation';
  end if;
  if not coalesce(public.recurso_bool(s.id, 'loja'), false) then
    raise exception 'Os pedidos pelo link não estão disponíveis para este estabelecimento agora.'
      using errcode = 'check_violation';
  end if;
  c := public.cfg_pedidos(s.id);
  if v_link and not (c->>'aceitando')::boolean then
    raise exception 'O % não está recebendo pedidos agora.', s.nome
      using errcode = 'check_violation';
  end if;
  if v_link and not public.aberto_agora(s.id) then
    raise exception 'O % está fechado agora. Os pedidos voltam quando abrir.', s.nome
      using errcode = 'check_violation';
  end if;

  v_nome := nullif(left(btrim(coalesce(p_pedido->>'nome', '')), 80), '');
  /* (78) O MESMO CELULAR É A MESMA PESSOA. Gravado sempre sem o 55 na frente,
     como a ficha da cliente (05) e o cupom (68). Antes, "(51) 99999-8888" e
     "+55 51 99999-8888" — o celular preenche sozinho no formato internacional
     — contavam como duas clientes: o cartão fidelidade recomeçava do zero. */
  v_tel  := public.telefone_nacional(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  -- No balcão o telefone é opcional (quem pede no caixa não precisa dar).
  -- Na mesa (71) o telefone é opcional: quem pede está ali, sentado.
  if ((v_link and coalesce(p_pedido->>'entrega', '') <> 'mesa') or v_tel is not null)
     and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');

  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada', 'mesa') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
  -- A mesa (71): o número vem do QR da mesa; no link, tem de existir.
  if v_modo = 'mesa' then
    v_mesa := nullif(left(btrim(coalesce(p_pedido->>'mesa', '')), 10), '');
    if v_link and (coalesce((c->>'mesas')::int, 0) = 0
                   or v_mesa !~ '^[0-9]{1,3}$' or v_mesa::int < 1 or v_mesa::int > (c->>'mesas')::int) then
      raise exception 'Esta mesa não recebe pedido pelo link. Chame o garçom.' using errcode = 'check_violation';
    end if;
    if v_mesa is null then
      raise exception 'Diga o número da mesa.' using errcode = 'check_violation';
    end if;
  end if;
  if v_link and v_modo <> 'mesa' and not (c->>v_modo)::boolean then
    raise exception '%', case v_modo when 'entrega' then 'Este estabelecimento não faz entrega — só retirada.'
                                     else 'Este estabelecimento não faz retirada — só entrega.' end
      using errcode = 'check_violation';
  end if;

  if v_modo = 'entrega' then
    v_end := case when jsonb_typeof(p_pedido->'endereco') = 'object' then p_pedido->'endereco' else '{}'::jsonb end;
    v_end := jsonb_build_object(
      'rua',         nullif(left(btrim(coalesce(v_end->>'rua', '')), 120), ''),
      'numero',      nullif(left(btrim(coalesce(v_end->>'numero', '')), 20), ''),
      'complemento', nullif(left(btrim(coalesce(v_end->>'complemento', '')), 80), ''),
      'bairro',      nullif(left(btrim(coalesce(v_end->>'bairro', '')), 80), ''),
      'referencia',  nullif(left(btrim(coalesce(v_end->>'referencia', '')), 120), ''));
    if v_end->>'rua' is null or v_end->>'numero' is null or v_end->>'bairro' is null then
      raise exception 'Para entregar, preencha a rua, o número e o bairro.'
        using errcode = 'check_violation';
    end if;
    v_bairro := v_end->>'bairro';
    if jsonb_array_length(c->'taxas') > 0 then
      select (t->>'taxa')::numeric, t->>'bairro' into v_taxa, v_bairro
        from jsonb_array_elements(c->'taxas') t
       where public.virar_slug(t->>'bairro') = public.virar_slug(v_end->>'bairro')
       limit 1;
      if not found then
        if v_link then
          raise exception 'O % não entrega no bairro %.', s.nome, v_end->>'bairro'
            using errcode = 'check_violation';
        end if;
        v_taxa := 0;
        v_bairro := v_end->>'bairro';
      end if;
      v_end := v_end || jsonb_build_object('bairro', v_bairro);
    else
      v_taxa := (c->>'taxaPadrao')::numeric;
    end if;
    -- No balcão a taxa pode ser combinada na hora, e vale a digitada.
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;

  v_pag := p_pedido->>'pagamento';
  if v_pag is null or v_pag not in ('pix', 'dinheiro', 'debito', 'credito', 'cartao', 'na_mesa')
     or (v_pag = 'na_mesa' and v_modo <> 'mesa')
     or (v_link and v_pag <> 'na_mesa' and not (c->'pagamentos') ? v_pag) then
    raise exception 'Escolha como vai pagar.' using errcode = 'check_violation';
  end if;
  v_obs := nullif(left(btrim(coalesce(p_pedido->>'observacao', '')), 300), '');

  if jsonb_typeof(p_pedido->'itens') <> 'array' or jsonb_array_length(p_pedido->'itens') = 0 then
    raise exception 'O pedido está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_pedido->'itens') > 50 then
    raise exception 'Itens demais num pedido só.' using errcode = 'check_violation';
  end if;

  if v_link and v_tel <> '' and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.telefone = v_tel and p.status = 'recebido') >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;

  -- O preço de cada item sai do cadastro — agora com as opções (67).
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    -- (79) O preço que vale HOJE: o da promoção, se houver uma no prazo.
    select pr2.id, pr2.nome,
           public.preco_vigente(pr2.preco, pr2.preco_promo, pr2.promo_ate, s.fuso) as preco,
           pr2.preco_visivel into pr
      from public.produtos pr2
     where pr2.id::text = coalesce(v_item->>'produto', '') and pr2.salao_id = s.id
       and pr2.ativo and (pr2.venda_online or not v_link);
    if pr.id is null then
      raise exception 'Um dos itens saiu do cardápio. Confira o pedido.'
        using errcode = 'check_violation';
    end if;
    if v_link and not pr.preco_visivel then
      raise exception 'O item % está sem preço no cardápio e não pode ser pedido pelo link.', pr.nome
        using errcode = 'check_violation';
    end if;
    begin
      v_calc := public.preco_com_opcoes(pr.id, pr.preco, v_item->'opcoes');
    exception when check_violation then
      raise exception '%: %', pr.nome, sqlerrm using errcode = 'check_violation';
    end;
    v_subtotal := v_subtotal + (v_calc->>'preco')::numeric * v_qtd;
    v_linhas := v_linhas || jsonb_build_object(
      'produto', pr.id,
      'nome', left(pr.nome || coalesce(' — ' || nullif(v_calc->>'texto', ''), ''), 400),
      'preco', (v_calc->>'preco')::numeric, 'quantidade', v_qtd,
      'opcoes', case when jsonb_array_length(v_calc->'opcoes') > 0 then v_calc->'opcoes' end,
      'observacao', nullif(left(btrim(coalesce(v_item->>'observacao', '')), 160), ''));
  end loop;

  if v_link and v_modo <> 'mesa' and v_subtotal < (c->>'minimo')::numeric then
    raise exception 'O pedido mínimo é de %.', public.reais((c->>'minimo')::numeric)
      using errcode = 'check_violation';
  end if;
  /* O cupom (68): sobre o subtotal dos itens, nunca sobre a entrega. O
     mínimo do pedido é conferido ANTES do desconto, como em todo delivery. */
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
  /* A FIDELIDADE (71): a cada N pedidos entregues para o mesmo WhatsApp, o
     próximo sai com o desconto — sozinho, sem código. Não soma com cupom:
     quem digitou um cupom fica com ele, e a fidelidade espera o próximo. */
  v_fcfg := c->'fidelidade';
  if v_cupom is null and v_tel <> '' and coalesce((v_fcfg->>'ligado')::boolean, false) then
    select count(*) filter (where p.status = 'entregue'),
           count(*) filter (where p.cupom_codigo = 'FIDELIDADE' and p.status <> 'cancelado')
      into v_entreg, v_resg
      from public.pedidos p where p.salao_id = s.id and p.telefone = v_tel;
    if v_entreg / greatest((v_fcfg->>'pedidos')::int, 1) > v_resg then
      v_desc := round(v_subtotal * (v_fcfg->>'desconto')::numeric / 100, 2);
      v_fid := true;
    end if;
  end if;
  v_total := v_subtotal - v_desc + v_taxa;

  if v_pag = 'dinheiro' and coalesce(p_pedido->>'troco', '') <> '' then
    if not (p_pedido->>'troco') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
      raise exception 'Confira o valor do troco.' using errcode = 'check_violation';
    end if;
    v_troco := replace(p_pedido->>'troco', ',', '.')::numeric;
    if v_troco < v_total then
      raise exception 'O troco precisa ser para um valor maior que o total (%).', public.reais(v_total)
        using errcode = 'check_violation';
    end if;
  end if;

  if v_tel <> '' then
    begin
      v_cliente := public.ficha_do_cliente(s.id, v_nome, v_tel);
    exception when others then
      v_cliente := null;
    end;
  end if;

  v_numero := public.proximo_numero(s.id, 'pedido');
  insert into public.pedidos
    (salao_id, numero, cliente_id, nome, telefone, tipo_entrega, endereco, bairro,
     subtotal, taxa_entrega, total, pagamento, troco_para, observacao, cupom_codigo, desconto,
     origem, status, aceito_em, mesa)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' when v_fid then 'FIDELIDADE' end, v_desc,
          coalesce(p_origem, 'link'),
          case when v_link then 'recebido' else 'em_preparo' end,
          case when v_link then null else now() end,
          case when v_modo = 'mesa' then v_mesa end)
  returning id, token into v_pedido, v_token;

  if v_cupom is not null then
    insert into public.cupom_usos (cupom_id, salao_id, origem, telefone, desconto, pedido_id)
         values ((v_cupom->>'cupom_id')::uuid, s.id, 'produtos',
                 nullif(public.telefone_nacional(nullif(v_tel, '')), ''), v_desc, v_pedido);
  end if;

  for v_item in select value from jsonb_array_elements(v_linhas) loop
    v_ordem := v_ordem + 1;
    insert into public.pedido_itens (pedido_id, produto_id, nome, preco, quantidade, observacao, ordem, opcoes)
    values (v_pedido, (v_item->>'produto')::uuid, v_item->>'nome', (v_item->>'preco')::numeric,
            (v_item->>'quantidade')::int, v_item->>'observacao', v_ordem,
            case when jsonb_typeof(v_item->'opcoes') = 'array' then v_item->'opcoes' end);
  end loop;

  if v_link and (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;

  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'fidelidade', v_fid,
                            'status', case when v_link then 'recebido' else 'em_preparo' end);
end $$;

-- 2) O que o link pergunta ao abrir (o do 75), com as promoções de hoje.
create or replace function public.pedidos_da_casa(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.saloes; c jsonb;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
  if s.id is null then return jsonb_build_object('ligado', false); end if;
  c := public.cfg_pedidos(s.id);
  return (c - 'entregadores' - 'motoboy') || jsonb_build_object(
    'ligado', s.tipo = 'restaurante' and coalesce(public.recurso_bool(s.id, 'loja'), false),
    'aberto', (c->>'aceitando')::boolean and public.aberto_agora(s.id),
    'servicosTambem', coalesce(s.cfg->>'usaServicos', '') = 'true',
    /* (79) Os itens em promoção HOJE, com o preço cheio para riscar. Só os
       que a cliente vê no cardápio (ativo, no link, com preço à mostra). */
    'promocoes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'preco', v.preco, 'cheio', p.preco, 'ate', p.promo_ate)
             order by p.nome)
        from public.produtos p,
             lateral (select public.preco_vigente(p.preco, p.preco_promo, p.promo_ate, s.fuso) as preco) v
       where p.salao_id = s.id and p.ativo and p.venda_online and p.preco_visivel
         and v.preco < p.preco), '[]'::jsonb));
end $$;
revoke all on function public.pedidos_da_casa(text) from public;
grant execute on function public.pedidos_da_casa(text) to anon, authenticated;

-- ###########################################################################
-- ## 80_avaliacoes.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — avaliação do pedido (80)
--
-- Depois de ENTREGUE, quem pediu dá de 1 a 5 estrelas e, se quiser, um
-- comentário. Só pelo link do próprio pedido (o token que só ela tem), uma
-- avaliação por pedido (pode trocar em até 15 dias), e nunca antes de
-- entregue: avaliar um pedido que ainda não chegou é avaliar a espera.
--
--   avaliar_pedido(token, nota, comentário)   a cliente avalia (anon)
--   avaliacao_do_pedido(token)                o que ela já deu, e se ainda pode
--   avaliacoes_da_casa(slug)                  o que o LINK mostra: a média e os
--                                             comentários bons (4 e 5 estrelas)
--   avaliacoes_do_restaurante(salão)          o painel: tudo, com as ruins
--   ocultar_avaliacao(id, sim/não)            a gestão tira um comentário do link
--
-- A tabela não tem porta direta: RLS ligado e nenhuma policy. Tudo passa
-- pelas funções, que conferem token, status e papel.
-- ===========================================================================

create table if not exists public.avaliacoes (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  pedido_id     uuid not null unique references public.pedidos(id) on delete cascade,
  nota          smallint not null check (nota between 1 and 5),
  comentario    text check (comentario is null or char_length(comentario) <= 500),
  nome          text,
  oculta        boolean not null default false,
  criado_em     timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create index if not exists avaliacoes_do_salao on public.avaliacoes (salao_id, criado_em desc);
alter table public.avaliacoes enable row level security;
revoke all on public.avaliacoes from public, anon, authenticated;

-- ── A cliente avalia ───────────────────────────────────────────────────────
create or replace function public.avaliar_pedido(p_token uuid, p_nota integer, p_comentario text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v public.pedidos; v_txt text;
begin
  select * into v from public.pedidos where token = p_token;
  if v.id is null then
    raise exception 'Não achei este pedido.' using errcode = 'no_data_found';
  end if;
  if v.status <> 'entregue' then
    raise exception 'Dá para avaliar depois que o pedido for entregue.' using errcode = 'check_violation';
  end if;
  if coalesce(v.entregue_em, v.criado_em) < now() - interval '15 days' then
    raise exception 'O prazo para avaliar este pedido já acabou.' using errcode = 'check_violation';
  end if;
  if p_nota is null or p_nota not between 1 and 5 then
    raise exception 'Escolha de 1 a 5 estrelas.' using errcode = 'check_violation';
  end if;
  v_txt := nullif(left(btrim(regexp_replace(coalesce(p_comentario, ''), '\s+', ' ', 'g')), 500), '');
  insert into public.avaliacoes (salao_id, pedido_id, nota, comentario, nome)
  values (v.salao_id, v.id, p_nota, v_txt,
          nullif(left(split_part(btrim(coalesce(v.nome, '')), ' ', 1), 40), ''))
  on conflict (pedido_id) do update
    set nota = excluded.nota, comentario = excluded.comentario, atualizado_em = now();
  return jsonb_build_object('ok', true, 'nota', p_nota, 'comentario', v_txt);
end $$;
revoke all on function public.avaliar_pedido(uuid, integer, text) from public;
grant execute on function public.avaliar_pedido(uuid, integer, text) to anon, authenticated;

-- ── O que ela já deu, e se ainda pode avaliar ──────────────────────────────
create or replace function public.avaliacao_do_pedido(p_token uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
           'pode', p.status = 'entregue'
                   and coalesce(p.entregue_em, p.criado_em) >= now() - interval '15 days',
           'nota', a.nota, 'comentario', a.comentario)
    from public.pedidos p
    left join public.avaliacoes a on a.pedido_id = p.id
   where p.token = p_token
$$;
revoke all on function public.avaliacao_do_pedido(uuid) from public;
grant execute on function public.avaliacao_do_pedido(uuid) to anon, authenticated;

-- ── O que o link mostra ────────────────────────────────────────────────────
-- A média e o total contam TODAS as notas (a tela decide se mostra); os
-- comentários que saem são só os bons (4 e 5), com texto, e que a gestão não
-- escondeu. Nunca sai telefone, número do pedido nem sobrenome.
create or replace function public.avaliacoes_da_casa(p_slug text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'total', (select count(*) from public.avaliacoes a where a.salao_id = s.id),
    'media', (select round(avg(a.nota)::numeric, 1) from public.avaliacoes a where a.salao_id = s.id),
    'recentes', coalesce((
      select jsonb_agg(jsonb_build_object('nome', coalesce(x.nome, 'Cliente'), 'nota', x.nota,
                                          'comentario', x.comentario, 'quando', x.criado_em::date)
                       order by x.criado_em desc)
        from (select a.* from public.avaliacoes a
               where a.salao_id = s.id and a.nota >= 4 and a.comentario is not null and not a.oculta
               order by a.criado_em desc limit 8) x), '[]'::jsonb))
    from public.saloes s
   where s.slug = p_slug and s.status = 'ativo'
$$;
revoke all on function public.avaliacoes_da_casa(text) from public;
grant execute on function public.avaliacoes_da_casa(text) to anon, authenticated;

-- ── O painel: tudo, com as ruins ───────────────────────────────────────────
create or replace function public.avaliacoes_do_restaurante(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Só a gestão do restaurante vê as avaliações.' using errcode = 'insufficient_privilege';
  end if;
  return jsonb_build_object(
    'total', (select count(*) from public.avaliacoes a where a.salao_id = p_salao),
    'media', (select round(avg(a.nota)::numeric, 1) from public.avaliacoes a where a.salao_id = p_salao),
    'estrelas', (select jsonb_object_agg(n::text, (select count(*) from public.avaliacoes a
                                                    where a.salao_id = p_salao and a.nota = n))
                   from generate_series(1, 5) n),
    'lista', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', a.id, 'numero', p.numero, 'nome', coalesce(a.nome, p.nome), 'nota', a.nota,
               'comentario', a.comentario, 'quando', a.criado_em, 'oculta', a.oculta,
               'entrega', p.tipo_entrega, 'mesa', p.mesa,
               'itens', (select string_agg(i.quantidade || '× ' || i.nome, ', ' order by i.nome)
                           from public.pedido_itens i where i.pedido_id = p.id))
             order by a.criado_em desc)
        from (select * from public.avaliacoes where salao_id = p_salao
               order by criado_em desc limit 300) a
        join public.pedidos p on p.id = a.pedido_id), '[]'::jsonb));
end $$;
revoke all on function public.avaliacoes_do_restaurante(uuid) from public, anon;
grant execute on function public.avaliacoes_do_restaurante(uuid) to authenticated;

-- ── A gestão tira (ou devolve) um comentário do link ───────────────────────
create or replace function public.ocultar_avaliacao(p_avaliacao uuid, p_oculta boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_salao uuid;
begin
  select salao_id into v_salao from public.avaliacoes where id = p_avaliacao;
  if v_salao is null or not public.e_gestor(v_salao) then
    raise exception 'Só a gestão do restaurante mexe nas avaliações.' using errcode = 'insufficient_privilege';
  end if;
  update public.avaliacoes set oculta = coalesce(p_oculta, false) where id = p_avaliacao;
end $$;
revoke all on function public.ocultar_avaliacao(uuid, boolean) from public, anon;
grant execute on function public.ocultar_avaliacao(uuid, boolean) to authenticated;

-- ###########################################################################
-- ## 81_pix_online.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — Pix online no link, na conta do restaurante (81)
--
-- O restaurante conecta a conta DELE do Mercado Pago (botão "Conectar", o
-- OAuth do Mercado Pago: login e "Autorizar", sem copiar chave). A cliente
-- escolhe "Pix online", recebe o QR e o copia-e-cola, paga, e o pedido chega
-- na cozinha já PAGO. O dinheiro cai na conta do restaurante, não passa pelo
-- PediHub.
--
--   * o pedido nasce 'aguardando_pagamento': fora da tela de Pedidos, sem
--     sino, sem aviso no celular e sem WhatsApp para o restaurante;
--   * quando o Pix cai, `pix_confirmar` (só o servidor) passa a 'recebido',
--     grava `pago_em`, e AÍ o restaurante é avisado;
--   * 30 minutos sem pagar, o pedido é cancelado ("o Pix não foi pago");
--   * as credenciais do Mercado Pago ficam em `mp_contas`, que ninguém lê
--     além do servidor (RLS ligado, sem policy, sem grant).
--
-- O Pix é gravado como pagamento 'pix' com `pago_online` — o caixa, a venda e
-- os relatórios continuam vendo um Pix, como sempre.
-- ===========================================================================

-- ── As contas do Mercado Pago dos restaurantes ─────────────────────────────
create table if not exists public.mp_contas (
  salao_id      uuid primary key references public.saloes(id) on delete cascade,
  mp_user_id    text not null,
  access_token  text not null,
  refresh_token text,
  public_key    text,
  expira_em     timestamptz,
  conectado_em  timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
alter table public.mp_contas enable row level security;
revoke all on public.mp_contas from public, anon, authenticated;

-- O "state" do OAuth: amarra a volta do Mercado Pago ao restaurante que
-- pediu, e vale 15 minutos.
create table if not exists public.mp_conexoes (
  estado     text primary key,
  salao_id   uuid not null references public.saloes(id) on delete cascade,
  perfil_id  uuid,
  criado_em  timestamptz not null default now()
);
alter table public.mp_conexoes enable row level security;
revoke all on public.mp_conexoes from public, anon, authenticated;

-- ── O pedido pago online ───────────────────────────────────────────────────
alter table public.pedidos add column if not exists pago_online boolean not null default false;
alter table public.pedidos add column if not exists pago_em timestamptz;
alter table public.pedidos add column if not exists mp_pagamento_id text;
alter table public.pedidos add column if not exists pix_copia_cola text;
alter table public.pedidos add column if not exists pix_qr text;   -- a imagem do QR (PNG em base64) que o Mercado Pago devolve
alter table public.pedidos add column if not exists pix_expira_em timestamptz;

-- O status novo. A trava do 37 nasceu inline (nome automático): troca pela
-- mesma lista com 'aguardando_pagamento'.
do $$
declare r record;
begin
  for r in select conname from pg_constraint
            where conrelid = 'public.pedidos'::regclass and contype = 'c'
              and pg_get_constraintdef(oid) like '%em_preparo%' loop
    execute format('alter table public.pedidos drop constraint %I', r.conname);
  end loop;
end $$;
alter table public.pedidos add constraint pedidos_status_check
  check (status in ('aguardando_pagamento', 'recebido', 'em_preparo', 'saiu', 'pronto', 'entregue', 'cancelado'));

-- ── 1) A configuração (a do 75), com a opção de Pix online ─────────────────
create or replace function public.cfg_pedidos(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'aceitando', coalesce((p->>'aceitando')::boolean, true),
    'entrega',   coalesce((p->>'entrega')::boolean, true),
    'retirada',  coalesce((p->>'retirada')::boolean, true),
    'taxaPadrao', greatest(coalesce(case when p->>'taxaPadrao' ~ '^[0-9]+([.][0-9]+)?$'
                                         then (p->>'taxaPadrao')::numeric end, 0), 0),
    'taxas', coalesce((select jsonb_agg(jsonb_build_object(
                         'bairro', btrim(t->>'bairro'),
                         'taxa', greatest(coalesce(case when t->>'taxa' ~ '^[0-9]+([.][0-9]+)?$'
                                                        then (t->>'taxa')::numeric end, 0), 0)))
                         from jsonb_array_elements(case when jsonb_typeof(p->'taxas') = 'array'
                                                        then p->'taxas' else '[]'::jsonb end) t
                        where coalesce(btrim(t->>'bairro'), '') <> ''), '[]'::jsonb),
    'minimo', greatest(coalesce(case when p->>'minimo' ~ '^[0-9]+([.][0-9]+)?$'
                                     then (p->>'minimo')::numeric end, 0), 0),
    'tempo', nullif(left(btrim(coalesce(p->>'tempo', '')), 40), ''),
    'pagamentos', coalesce((select jsonb_agg(x) from jsonb_array_elements_text(
                              case when jsonb_typeof(p->'pagamentos') = 'array'
                                   then p->'pagamentos' else '[]'::jsonb end) x
                             where x in ('pix','dinheiro','debito','credito','cartao')),
                           '["pix","dinheiro","debito","credito"]'::jsonb),
    -- 81: oferecer "Pix online" no link (só vale com o Mercado Pago conectado).
    'pixOnline', coalesce(case when p->>'pixOnline' in ('true','false') then (p->>'pixOnline')::boolean end, false),
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
    -- 75: quanto o motoboy ganha.
    'motoboy', jsonb_build_object(
       'modo',   case when p->'motoboy'->>'modo' = 'fixo' then 'fixo' else 'taxa' end,
       'valor',  least(greatest(coalesce(case when p->'motoboy'->>'valor' ~ '^[0-9]{1,4}([.][0-9]+)?$'
                                              then (p->'motoboy'->>'valor')::numeric end, 0), 0), 1000),
       'diaria', least(greatest(coalesce(case when p->'motoboy'->>'diaria' ~ '^[0-9]{1,4}([.][0-9]+)?$'
                                              then (p->'motoboy'->>'diaria')::numeric end, 0), 0), 5000)),
    'fidelidade', jsonb_build_object(
       'ligado',   coalesce((p->'fidelidade'->>'ligado')::boolean, false),
       'pedidos',  least(greatest(coalesce(case when p->'fidelidade'->>'pedidos' ~ '^[0-9]{1,2}$'
                                                then (p->'fidelidade'->>'pedidos')::int end, 10), 2), 50),
       'desconto', least(greatest(coalesce(case when p->'fidelidade'->>'desconto' ~ '^[0-9]{1,2}([.][0-9]+)?$'
                                                then (p->'fidelidade'->>'desconto')::numeric end, 10), 1), 50)))
  from (select case when jsonb_typeof(s.cfg->'pedidos') = 'object'
                    then s.cfg->'pedidos' else '{}'::jsonb end as p
          from public.saloes s where s.id = p_salao) x
$$;

-- ── 2) O núcleo do pedido (o do 79), com o Pix online ──────────────────────
create or replace function public.registrar_pedido(p_salao uuid, p_pedido jsonb, p_origem text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s          public.saloes;
  c          jsonb;
  v_nome     text;
  v_tel      text;
  v_modo     text;
  v_end      jsonb;
  v_bairro   text;
  v_taxa     numeric(10,2) := 0;
  v_pag      text;
  v_online   boolean := false;   -- 81: Pix online, pago antes de ir para a cozinha
  v_troco    numeric(10,2);
  v_obs      text;
  v_subtotal numeric(10,2) := 0;
  v_total    numeric(10,2);
  v_cliente  uuid;
  v_pedido   uuid;
  v_numero   bigint;
  v_token    uuid;
  v_ordem    smallint := 0;
  v_qtd      int;
  v_item     jsonb;
  v_calc     jsonb;
  v_linhas   jsonb := '[]'::jsonb;
  v_cod      text;
  v_cupom    jsonb;
  v_desc     numeric(10,2) := 0;
  pr         record;
  v_link     boolean := coalesce(p_origem, 'link') = 'link';
  v_mesa     text;
  v_fid      boolean := false;
  v_fcfg     jsonb;
  v_entreg   int;
  v_resg     int;
begin
  select * into s from public.saloes where id = p_salao and status = 'ativo';
  if s.id is null then
    raise exception 'Estabelecimento não encontrado.' using errcode = 'no_data_found';
  end if;
  if s.tipo <> 'restaurante' then
    raise exception 'Este estabelecimento não recebe pedidos pelo link.'
      using errcode = 'check_violation';
  end if;
  if not coalesce(public.recurso_bool(s.id, 'loja'), false) then
    raise exception 'Os pedidos pelo link não estão disponíveis para este estabelecimento agora.'
      using errcode = 'check_violation';
  end if;
  c := public.cfg_pedidos(s.id);
  if v_link and not (c->>'aceitando')::boolean then
    raise exception 'O % não está recebendo pedidos agora.', s.nome
      using errcode = 'check_violation';
  end if;
  if v_link and not public.aberto_agora(s.id) then
    raise exception 'O % está fechado agora. Os pedidos voltam quando abrir.', s.nome
      using errcode = 'check_violation';
  end if;

  v_nome := nullif(left(btrim(coalesce(p_pedido->>'nome', '')), 80), '');
  /* (78) O MESMO CELULAR É A MESMA PESSOA. Gravado sempre sem o 55 na frente,
     como a ficha da cliente (05) e o cupom (68). Antes, "(51) 99999-8888" e
     "+55 51 99999-8888" — o celular preenche sozinho no formato internacional
     — contavam como duas clientes: o cartão fidelidade recomeçava do zero. */
  v_tel  := public.telefone_nacional(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  -- No balcão o telefone é opcional (quem pede no caixa não precisa dar).
  -- Na mesa (71) o telefone é opcional: quem pede está ali, sentado.
  if ((v_link and coalesce(p_pedido->>'entrega', '') <> 'mesa') or v_tel is not null)
     and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');

  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada', 'mesa') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
  -- A mesa (71): o número vem do QR da mesa; no link, tem de existir.
  if v_modo = 'mesa' then
    v_mesa := nullif(left(btrim(coalesce(p_pedido->>'mesa', '')), 10), '');
    if v_link and (coalesce((c->>'mesas')::int, 0) = 0
                   or v_mesa !~ '^[0-9]{1,3}$' or v_mesa::int < 1 or v_mesa::int > (c->>'mesas')::int) then
      raise exception 'Esta mesa não recebe pedido pelo link. Chame o garçom.' using errcode = 'check_violation';
    end if;
    if v_mesa is null then
      raise exception 'Diga o número da mesa.' using errcode = 'check_violation';
    end if;
  end if;
  if v_link and v_modo <> 'mesa' and not (c->>v_modo)::boolean then
    raise exception '%', case v_modo when 'entrega' then 'Este estabelecimento não faz entrega — só retirada.'
                                     else 'Este estabelecimento não faz retirada — só entrega.' end
      using errcode = 'check_violation';
  end if;

  if v_modo = 'entrega' then
    v_end := case when jsonb_typeof(p_pedido->'endereco') = 'object' then p_pedido->'endereco' else '{}'::jsonb end;
    v_end := jsonb_build_object(
      'rua',         nullif(left(btrim(coalesce(v_end->>'rua', '')), 120), ''),
      'numero',      nullif(left(btrim(coalesce(v_end->>'numero', '')), 20), ''),
      'complemento', nullif(left(btrim(coalesce(v_end->>'complemento', '')), 80), ''),
      'bairro',      nullif(left(btrim(coalesce(v_end->>'bairro', '')), 80), ''),
      'referencia',  nullif(left(btrim(coalesce(v_end->>'referencia', '')), 120), ''));
    if v_end->>'rua' is null or v_end->>'numero' is null or v_end->>'bairro' is null then
      raise exception 'Para entregar, preencha a rua, o número e o bairro.'
        using errcode = 'check_violation';
    end if;
    v_bairro := v_end->>'bairro';
    if jsonb_array_length(c->'taxas') > 0 then
      select (t->>'taxa')::numeric, t->>'bairro' into v_taxa, v_bairro
        from jsonb_array_elements(c->'taxas') t
       where public.virar_slug(t->>'bairro') = public.virar_slug(v_end->>'bairro')
       limit 1;
      if not found then
        if v_link then
          raise exception 'O % não entrega no bairro %.', s.nome, v_end->>'bairro'
            using errcode = 'check_violation';
        end if;
        v_taxa := 0;
        v_bairro := v_end->>'bairro';
      end if;
      v_end := v_end || jsonb_build_object('bairro', v_bairro);
    else
      v_taxa := (c->>'taxaPadrao')::numeric;
    end if;
    -- No balcão a taxa pode ser combinada na hora, e vale a digitada.
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;

  v_pag := p_pedido->>'pagamento';
  /* (81) PIX ONLINE: só pelo link, fora da mesa, e só com o Mercado Pago do
     restaurante conectado e a opção ligada. Grava como 'pix' (o caixa e a
     venda já sabem lidar) e marca `pago_online`; o pedido nasce esperando o
     pagamento e só vai para a cozinha quando o Pix cair. */
  if v_pag = 'pix_online' then
    if not v_link or v_modo = 'mesa' then
      raise exception 'O Pix online é só para pedidos pelo link.' using errcode = 'check_violation';
    end if;
    if not coalesce((c->>'pixOnline')::boolean, false)
       or not exists (select 1 from public.mp_contas m where m.salao_id = s.id) then
      raise exception 'Este restaurante não está recebendo Pix online agora. Escolha outra forma de pagamento.'
        using errcode = 'check_violation';
    end if;
    v_pag := 'pix'; v_online := true;
  end if;
  if v_pag is null or v_pag not in ('pix', 'dinheiro', 'debito', 'credito', 'cartao', 'na_mesa')
     or (v_pag = 'na_mesa' and v_modo <> 'mesa')
     or (v_link and not v_online and v_pag <> 'na_mesa' and not (c->'pagamentos') ? v_pag) then
    raise exception 'Escolha como vai pagar.' using errcode = 'check_violation';
  end if;
  v_obs := nullif(left(btrim(coalesce(p_pedido->>'observacao', '')), 300), '');

  if jsonb_typeof(p_pedido->'itens') <> 'array' or jsonb_array_length(p_pedido->'itens') = 0 then
    raise exception 'O pedido está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_pedido->'itens') > 50 then
    raise exception 'Itens demais num pedido só.' using errcode = 'check_violation';
  end if;

  if v_link and v_tel <> '' and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.telefone = v_tel and p.status in ('recebido', 'aguardando_pagamento')) >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;

  -- O preço de cada item sai do cadastro — agora com as opções (67).
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    -- (79) O preço que vale HOJE: o da promoção, se houver uma no prazo.
    select pr2.id, pr2.nome,
           public.preco_vigente(pr2.preco, pr2.preco_promo, pr2.promo_ate, s.fuso) as preco,
           pr2.preco_visivel into pr
      from public.produtos pr2
     where pr2.id::text = coalesce(v_item->>'produto', '') and pr2.salao_id = s.id
       and pr2.ativo and (pr2.venda_online or not v_link);
    if pr.id is null then
      raise exception 'Um dos itens saiu do cardápio. Confira o pedido.'
        using errcode = 'check_violation';
    end if;
    if v_link and not pr.preco_visivel then
      raise exception 'O item % está sem preço no cardápio e não pode ser pedido pelo link.', pr.nome
        using errcode = 'check_violation';
    end if;
    begin
      v_calc := public.preco_com_opcoes(pr.id, pr.preco, v_item->'opcoes');
    exception when check_violation then
      raise exception '%: %', pr.nome, sqlerrm using errcode = 'check_violation';
    end;
    v_subtotal := v_subtotal + (v_calc->>'preco')::numeric * v_qtd;
    v_linhas := v_linhas || jsonb_build_object(
      'produto', pr.id,
      'nome', left(pr.nome || coalesce(' — ' || nullif(v_calc->>'texto', ''), ''), 400),
      'preco', (v_calc->>'preco')::numeric, 'quantidade', v_qtd,
      'opcoes', case when jsonb_array_length(v_calc->'opcoes') > 0 then v_calc->'opcoes' end,
      'observacao', nullif(left(btrim(coalesce(v_item->>'observacao', '')), 160), ''));
  end loop;

  if v_link and v_modo <> 'mesa' and v_subtotal < (c->>'minimo')::numeric then
    raise exception 'O pedido mínimo é de %.', public.reais((c->>'minimo')::numeric)
      using errcode = 'check_violation';
  end if;
  /* O cupom (68): sobre o subtotal dos itens, nunca sobre a entrega. O
     mínimo do pedido é conferido ANTES do desconto, como em todo delivery. */
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
  /* A FIDELIDADE (71): a cada N pedidos entregues para o mesmo WhatsApp, o
     próximo sai com o desconto — sozinho, sem código. Não soma com cupom:
     quem digitou um cupom fica com ele, e a fidelidade espera o próximo. */
  v_fcfg := c->'fidelidade';
  if v_cupom is null and v_tel <> '' and coalesce((v_fcfg->>'ligado')::boolean, false) then
    select count(*) filter (where p.status = 'entregue'),
           count(*) filter (where p.cupom_codigo = 'FIDELIDADE' and p.status <> 'cancelado')
      into v_entreg, v_resg
      from public.pedidos p where p.salao_id = s.id and p.telefone = v_tel;
    if v_entreg / greatest((v_fcfg->>'pedidos')::int, 1) > v_resg then
      v_desc := round(v_subtotal * (v_fcfg->>'desconto')::numeric / 100, 2);
      v_fid := true;
    end if;
  end if;
  v_total := v_subtotal - v_desc + v_taxa;

  if v_pag = 'dinheiro' and coalesce(p_pedido->>'troco', '') <> '' then
    if not (p_pedido->>'troco') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
      raise exception 'Confira o valor do troco.' using errcode = 'check_violation';
    end if;
    v_troco := replace(p_pedido->>'troco', ',', '.')::numeric;
    if v_troco < v_total then
      raise exception 'O troco precisa ser para um valor maior que o total (%).', public.reais(v_total)
        using errcode = 'check_violation';
    end if;
  end if;

  if v_tel <> '' then
    begin
      v_cliente := public.ficha_do_cliente(s.id, v_nome, v_tel);
    exception when others then
      v_cliente := null;
    end;
  end if;

  v_numero := public.proximo_numero(s.id, 'pedido');
  insert into public.pedidos
    (salao_id, numero, cliente_id, nome, telefone, tipo_entrega, endereco, bairro,
     subtotal, taxa_entrega, total, pagamento, troco_para, observacao, cupom_codigo, desconto,
     origem, status, aceito_em, mesa, pago_online, pix_expira_em)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' when v_fid then 'FIDELIDADE' end, v_desc,
          coalesce(p_origem, 'link'),
          case when v_online then 'aguardando_pagamento' when v_link then 'recebido' else 'em_preparo' end,
          case when v_link then null else now() end,
          case when v_modo = 'mesa' then v_mesa end,
          v_online, case when v_online then now() + interval '30 minutes' end)
  returning id, token into v_pedido, v_token;

  if v_cupom is not null then
    insert into public.cupom_usos (cupom_id, salao_id, origem, telefone, desconto, pedido_id)
         values ((v_cupom->>'cupom_id')::uuid, s.id, 'produtos',
                 nullif(public.telefone_nacional(nullif(v_tel, '')), ''), v_desc, v_pedido);
  end if;

  for v_item in select value from jsonb_array_elements(v_linhas) loop
    v_ordem := v_ordem + 1;
    insert into public.pedido_itens (pedido_id, produto_id, nome, preco, quantidade, observacao, ordem, opcoes)
    values (v_pedido, (v_item->>'produto')::uuid, v_item->>'nome', (v_item->>'preco')::numeric,
            (v_item->>'quantidade')::int, v_item->>'observacao', v_ordem,
            case when jsonb_typeof(v_item->'opcoes') = 'array' then v_item->'opcoes' end);
  end loop;

  -- (81) O Pix online só avisa o restaurante quando o pagamento cai (pix_confirmar).
  if v_link and not v_online and (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;

  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'fidelidade', v_fid,
                            'pixOnline', v_online,
                            'status', case when v_online then 'aguardando_pagamento'
                                           when v_link then 'recebido' else 'em_preparo' end);
end $$;

-- ── 3) O que o link pergunta ao abrir (o do 79), com o Pix online ──────────
create or replace function public.pedidos_da_casa(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.saloes; c jsonb;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
  if s.id is null then return jsonb_build_object('ligado', false); end if;
  c := public.cfg_pedidos(s.id);
  return (c - 'entregadores' - 'motoboy') || jsonb_build_object(
    'ligado', s.tipo = 'restaurante' and coalesce(public.recurso_bool(s.id, 'loja'), false),
    'aberto', (c->>'aceitando')::boolean and public.aberto_agora(s.id),
    'servicosTambem', coalesce(s.cfg->>'usaServicos', '') = 'true',
    -- (81) Pix online: a opção ligada E o Mercado Pago conectado.
    'pixOnline', coalesce((c->>'pixOnline')::boolean, false)
                 and exists (select 1 from public.mp_contas m where m.salao_id = s.id),
    /* (79) Os itens em promoção HOJE, com o preço cheio para riscar. Só os
       que a cliente vê no cardápio (ativo, no link, com preço à mostra). */
    'promocoes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'preco', v.preco, 'cheio', p.preco, 'ate', p.promo_ate)
             order by p.nome)
        from public.produtos p,
             lateral (select public.preco_vigente(p.preco, p.preco_promo, p.promo_ate, s.fuso) as preco) v
       where p.salao_id = s.id and p.ativo and p.venda_online and p.preco_visivel
         and v.preco < p.preco), '[]'::jsonb));
end $$;
revoke all on function public.pedidos_da_casa(text) from public;
grant execute on function public.pedidos_da_casa(text) to anon, authenticated;

-- ── 4) A tela de Pedidos (o do 74): o Pix que não caiu fica de fora ────────
create or replace function public.pedidos_da_loja(p_salao uuid, p_horas int default 24)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', p.id, 'numero', p.numero, 'status', p.status,
             'nome', p.nome, 'telefone', p.telefone, 'entrega', p.tipo_entrega,
             'endereco', p.endereco, 'bairro', p.bairro,
             'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
             'desconto', p.desconto, 'cupom', p.cupom_codigo, 'vendaErro', p.venda_erro,
             'origem', p.origem, 'mesa', p.mesa, 'entregador', p.entregador,
             'garcom', p.garcom_nome, 'conta', p.conta_id,
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'pagoOnline', p.pago_online, 'pagoEm', p.pago_em,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'minutos', public.minutos_na_cozinha(p.status, p.aceito_em),
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'id', i.id, 'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'garcom', i.garcom_nome, 'observacao', i.observacao,
                         'tempo', i.tempo_preparo, 'pronto', i.pronto_em is not null,
                         'atrasado', public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))
                         order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       -- (81) O Pix online que ainda não caiu não é pedido para a cozinha.
       and p.status <> 'aguardando_pagamento'
       and not (p.pago_online and p.pago_em is null)
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;

-- ── 5) O acompanhamento da cliente (o do 71), com o Pix ────────────────────
create or replace function public.meu_pedido(p_token uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'numero', p.numero, 'status', p.status, 'criado_em', p.criado_em,
    'entrega', p.tipo_entrega, 'bairro', p.bairro,
    'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
    'desconto', p.desconto, 'cupom', p.cupom_codigo, 'mesa', p.mesa,
    'fidelidade', case when coalesce((public.cfg_pedidos(s.id)->'fidelidade'->>'ligado')::boolean, false)
                        and coalesce(p.telefone, '') <> '' then (
      select jsonb_build_object(
               'pedidos', (f->>'pedidos')::int, 'desconto', (f->>'desconto')::numeric,
               'faltam', (f->>'pedidos')::int - (x.entregues % (f->>'pedidos')::int),
               'temDesconto', x.entregues / (f->>'pedidos')::int > x.resgates)
        from (select public.cfg_pedidos(s.id)->'fidelidade' as f) ff,
             lateral (select count(*) filter (where q.status = 'entregue') as entregues,
                             count(*) filter (where q.cupom_codigo = 'FIDELIDADE' and q.status <> 'cancelado') as resgates
                        from public.pedidos q where q.salao_id = s.id and q.telefone = p.telefone) x) end,
    'pagamento', p.pagamento, 'troco', p.troco_para, 'motivo', p.motivo,
    'pixOnline', p.pago_online, 'pagoEm', p.pago_em, 'pixExpiraEm', p.pix_expira_em,
    'cancelado_por', p.cancelado_por,
    'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                from public.pedido_itens i where i.pedido_id = p.id),
    'casa', s.nome, 'slug', s.slug, 'whatsapp', coalesce(s.whatsapp, s.telefone),
    'tempo', public.cfg_pedidos(s.id)->>'tempo')
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.token = p_token
$$;
revoke all on function public.meu_pedido(uuid) from public;
grant execute on function public.meu_pedido(uuid) to anon, authenticated;

-- ── 6) O aviso no celular (o do 77): toca quando o Pix cai ─────────────────
create or replace function public.tg_push_pedido()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  -- Quem lançou foi a própria equipe (garçom na mesa, telefone, balcão):
  -- não há o que avisar a ela mesma.
  if coalesce(new.origem, 'link') <> 'link' then return null; end if;
  -- (81) O Pix online toca quando o pagamento cai: na troca de
  -- 'aguardando_pagamento' para 'recebido', e não ao nascer.
  if new.status = 'aguardando_pagamento' then return null; end if;
  if tg_op = 'UPDATE' and not (old.status = 'aguardando_pagamento' and new.status = 'recebido') then
    return null;
  end if;
  perform public.push_avisar(new.salao_id, public.push_quem_cuida(new.salao_id),
    'Pedido novo',
    coalesce(nullif(btrim(coalesce(new.nome, '')), ''), 'Cliente')
      || ' · R$ ' || replace(to_char(coalesce(new.total, 0), 'FM999990.00'), '.', ',')
      || case new.tipo_entrega when 'entrega' then ' · entrega'
                               when 'mesa' then ' · mesa ' || coalesce(new.mesa, '')
                               else ' · retirada' end,
    './app.html#pedidos',
    'pedido:' || new.id);
  return null;
end $$;
drop trigger if exists tg_push_pedido_pago on public.pedidos;
create trigger tg_push_pedido_pago
  after update of status on public.pedidos
  for each row when (old.status = 'aguardando_pagamento' and new.status = 'recebido')
  execute function public.tg_push_pedido();

-- ═══════════════════════════════════════════════════════════════════════════
-- AS FUNÇÕES DO PIX ONLINE
-- As de "service_role" só o servidor (as funções de borda) chama; nenhuma
-- delas é alcançável pelo navegador.
-- ═══════════════════════════════════════════════════════════════════════════

-- O painel: está conectado? (sem nenhuma credencial na resposta)
create or replace function public.mp_conta_status(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((select jsonb_build_object('conectado', true, 'desde', m.conectado_em,
                                             'conta', right(m.mp_user_id, 4))
                     from public.mp_contas m where m.salao_id = p_salao),
                  jsonb_build_object('conectado', false));
end $$;
revoke all on function public.mp_conta_status(uuid) from public, anon;
grant execute on function public.mp_conta_status(uuid) to authenticated;

-- O painel: começar a conexão (a borda chama com a sessão do dono).
create or replace function public.mp_conexao_iniciar(p_salao uuid)
returns text language plpgsql security definer set search_path = public as $$
declare v_estado text;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Só a gestão do restaurante conecta o Mercado Pago.' using errcode = 'insufficient_privilege';
  end if;
  delete from public.mp_conexoes where criado_em < now() - interval '1 day';
  v_estado := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
  insert into public.mp_conexoes (estado, salao_id, perfil_id) values (v_estado, p_salao, auth.uid());
  return v_estado;
end $$;
revoke all on function public.mp_conexao_iniciar(uuid) from public, anon;
grant execute on function public.mp_conexao_iniciar(uuid) to authenticated;

-- O servidor: a volta do Mercado Pago, com as credenciais da conta.
create or replace function public.mp_conexao_concluir(p_estado text, p_user_id text, p_access text,
                                                      p_refresh text, p_public_key text, p_expira_em timestamptz)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_salao uuid;
begin
  delete from public.mp_conexoes
   where estado = p_estado and criado_em > now() - interval '15 minutes'
  returning salao_id into v_salao;
  if v_salao is null then
    raise exception 'A conexão expirou. Toque em "Conectar Mercado Pago" de novo.' using errcode = 'check_violation';
  end if;
  if coalesce(p_access, '') = '' or coalesce(p_user_id, '') = '' then
    raise exception 'O Mercado Pago não devolveu a conta.' using errcode = 'check_violation';
  end if;
  insert into public.mp_contas (salao_id, mp_user_id, access_token, refresh_token, public_key, expira_em)
  values (v_salao, p_user_id, p_access, p_refresh, p_public_key, p_expira_em)
  on conflict (salao_id) do update
    set mp_user_id = excluded.mp_user_id, access_token = excluded.access_token,
        refresh_token = excluded.refresh_token, public_key = excluded.public_key,
        expira_em = excluded.expira_em, conectado_em = now(), atualizado_em = now();
  -- Quem conecta quer usar: o Pix online já aparece no link (dá para desligar em Entrega e pagamento).
  update public.saloes
     set cfg = coalesce(cfg, '{}'::jsonb)
             || jsonb_build_object('pedidos', case when jsonb_typeof(cfg->'pedidos') = 'object'
                                                   then cfg->'pedidos' else '{}'::jsonb end
                                              || '{"pixOnline": true}'::jsonb)
   where id = v_salao;
  return v_salao;
end $$;
revoke all on function public.mp_conexao_concluir(text, text, text, text, text, timestamptz) from public, anon, authenticated;
grant execute on function public.mp_conexao_concluir(text, text, text, text, text, timestamptz) to service_role;

-- O servidor: guardar a credencial renovada.
create or replace function public.mp_token_atualizar(p_salao uuid, p_access text, p_refresh text, p_expira_em timestamptz)
returns void language sql security definer set search_path = public as $$
  update public.mp_contas
     set access_token = p_access, refresh_token = coalesce(p_refresh, refresh_token),
         expira_em = p_expira_em, atualizado_em = now()
   where salao_id = p_salao;
$$;
revoke all on function public.mp_token_atualizar(uuid, text, text, timestamptz) from public, anon, authenticated;
grant execute on function public.mp_token_atualizar(uuid, text, text, timestamptz) to service_role;

-- O painel: desconectar. O Pix online some do link na hora.
create or replace function public.mp_desconectar(p_salao uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Só a gestão do restaurante desconecta o Mercado Pago.' using errcode = 'insufficient_privilege';
  end if;
  delete from public.mp_contas where salao_id = p_salao;
end $$;
revoke all on function public.mp_desconectar(uuid) from public, anon;
grant execute on function public.mp_desconectar(uuid) to authenticated;

-- O servidor: tudo o que a borda precisa para cobrar ou conferir um pedido,
-- achado pelo token da cliente (ou pelo id, na volta do aviso do Mercado Pago).
create or replace function public.pix_do_pedido(p_token uuid default null, p_pedido uuid default null)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
           'id', p.id, 'numero', p.numero, 'status', p.status, 'total', p.total,
           'nome', p.nome, 'salao', p.salao_id, 'casa', s.nome,
           'pagoOnline', p.pago_online, 'pagoEm', p.pago_em,
           'mpPagamentoId', p.mp_pagamento_id, 'copiaCola', p.pix_copia_cola, 'qr', p.pix_qr,
           'expiraEm', p.pix_expira_em,
           'conta', case when m.salao_id is not null then jsonb_build_object(
                      'userId', m.mp_user_id, 'access', m.access_token, 'refresh', m.refresh_token,
                      'expiraEm', m.expira_em) end)
    from public.pedidos p
    join public.saloes s on s.id = p.salao_id
    left join public.mp_contas m on m.salao_id = p.salao_id
   where (p_token is not null and p.token = p_token) or (p_pedido is not null and p.id = p_pedido)
   limit 1
$$;
revoke all on function public.pix_do_pedido(uuid, uuid) from public, anon, authenticated;
grant execute on function public.pix_do_pedido(uuid, uuid) to service_role;

-- O servidor: guardar o Pix criado (o mesmo QR volta se a cliente recarregar).
create or replace function public.pix_anotar(p_pedido uuid, p_mp_id text, p_copia_cola text, p_qr text default null)
returns void language sql security definer set search_path = public as $$
  update public.pedidos set mp_pagamento_id = p_mp_id, pix_copia_cola = p_copia_cola,
         pix_qr = case when length(coalesce(p_qr, '')) between 1 and 60000 then p_qr end
   where id = p_pedido and status = 'aguardando_pagamento';
$$;
revoke all on function public.pix_anotar(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.pix_anotar(uuid, text, text, text) to service_role;

-- O servidor: o Pix caiu. Confere o valor, libera para a cozinha e avisa.
create or replace function public.pix_confirmar(p_pedido uuid, p_mp_id text, p_valor numeric)
returns boolean language plpgsql security definer set search_path = public as $$
declare v public.pedidos; c jsonb; s public.saloes;
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not v.pago_online then return false; end if;
  if v.pago_em is not null then return true; end if;            -- aviso repetido
  if p_valor is null or abs(p_valor - v.total) > 0.01 then
    raise exception 'Valor pago (%) diferente do pedido (%).', p_valor, v.total using errcode = 'check_violation';
  end if;
  -- Pagou depois de vencer: o dinheiro caiu, então o pedido volta a valer.
  update public.pedidos
     set status = case when status in ('aguardando_pagamento', 'cancelado') then 'recebido' else status end,
         pago_em = now(), mp_pagamento_id = coalesce(p_mp_id, mp_pagamento_id),
         motivo = case when status = 'cancelado' then null else motivo end,
         cancelado_por = case when status = 'cancelado' then null else cancelado_por end,
         cancelado_em = case when status = 'cancelado' then null else cancelado_em end
   where id = p_pedido;
  select * into s from public.saloes where id = v.salao_id;
  c := public.cfg_pedidos(v.salao_id);
  if (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v.id, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;
  return true;
end $$;
revoke all on function public.pix_confirmar(uuid, text, numeric) from public, anon, authenticated;
grant execute on function public.pix_confirmar(uuid, text, numeric) to service_role;

-- O servidor: venceu sem pagar. Cancela, dizendo o porquê.
create or replace function public.pix_vencer(p_pedido uuid)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  update public.pedidos
     set status = 'cancelado', cancelado_em = now(), cancelado_por = 'casa',
         motivo = 'o Pix não foi pago em 30 minutos'
   where id = p_pedido and status = 'aguardando_pagamento' and pago_em is null
     and pix_expira_em < now();
  return found;
end $$;
revoke all on function public.pix_vencer(uuid) from public, anon, authenticated;
grant execute on function public.pix_vencer(uuid) to service_role;

-- ###########################################################################
-- ## 82_cardapio_lista.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — o cardápio do link em LISTA, e o NÚMERO de cada item (82)
--
-- "Tem lanchonete que tem 50 lanches e não tem foto de tudo." O dono escolhe
-- como o cardápio aparece no link:
--
--   * com FOTOS — o de sempre: cada item com a foto (quem não tem, sem foto);
--   * só a LISTA — como o cardápio impresso: o nome em destaque, o que vem no
--     lanche embaixo e o preço do lado. Nenhum quadrado vazio.
--
-- E, nos dois, pode NUMERAR os itens (01, 02, 03…), como o cardápio de papel:
-- a cliente pede "o 14" no balcão e no telefone. O número é do item
-- (`produtos.numero`), escolhido pelo dono, e também dá a ORDEM da lista.
--
-- E a fileira das categorias (Todos, Lanches, Bebidas…) pode ficar PRESA no
-- alto: a cliente rola o cardápio inteiro e a categoria marcada acompanha o
-- que está na tela; tocar numa leva até ela. Ligada se o dono não disser nada.
--
-- Fica em `cfg.pedidos.cardapio` = { estilo: 'fotos' | 'lista', numerar, fixar }.
-- ===========================================================================

alter table public.produtos add column if not exists numero smallint;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'produtos_numero_faixa') then
    alter table public.produtos add constraint produtos_numero_faixa
      check (numero is null or numero between 1 and 9999);
  end if;
end $$;

-- ── A configuração dos pedidos ganha `cardapio` (a do 81, com a chave a mais)

create or replace function public.cfg_pedidos(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'aceitando', coalesce((p->>'aceitando')::boolean, true),
    'entrega',   coalesce((p->>'entrega')::boolean, true),
    'retirada',  coalesce((p->>'retirada')::boolean, true),
    'taxaPadrao', greatest(coalesce(case when p->>'taxaPadrao' ~ '^[0-9]+([.][0-9]+)?$'
                                         then (p->>'taxaPadrao')::numeric end, 0), 0),
    'taxas', coalesce((select jsonb_agg(jsonb_build_object(
                         'bairro', btrim(t->>'bairro'),
                         'taxa', greatest(coalesce(case when t->>'taxa' ~ '^[0-9]+([.][0-9]+)?$'
                                                        then (t->>'taxa')::numeric end, 0), 0)))
                         from jsonb_array_elements(case when jsonb_typeof(p->'taxas') = 'array'
                                                        then p->'taxas' else '[]'::jsonb end) t
                        where coalesce(btrim(t->>'bairro'), '') <> ''), '[]'::jsonb),
    'minimo', greatest(coalesce(case when p->>'minimo' ~ '^[0-9]+([.][0-9]+)?$'
                                     then (p->>'minimo')::numeric end, 0), 0),
    'tempo', nullif(left(btrim(coalesce(p->>'tempo', '')), 40), ''),
    'pagamentos', coalesce((select jsonb_agg(x) from jsonb_array_elements_text(
                              case when jsonb_typeof(p->'pagamentos') = 'array'
                                   then p->'pagamentos' else '[]'::jsonb end) x
                             where x in ('pix','dinheiro','debito','credito','cartao')),
                           '["pix","dinheiro","debito","credito"]'::jsonb),
    -- 81: oferecer "Pix online" no link (só vale com o Mercado Pago conectado).
    'pixOnline', coalesce(case when p->>'pixOnline' in ('true','false') then (p->>'pixOnline')::boolean end, false),
    /* 82: como o cardápio aparece no link — com as fotos (o de sempre) ou só
       a lista, como o cardápio impresso —, se cada item mostra o número, e se
       a fileira das categorias fica presa no alto enquanto se rola tudo. */
    'cardapio', jsonb_build_object(
       'estilo',  case when p->'cardapio'->>'estilo' = 'lista' then 'lista' else 'fotos' end,
       'numerar', coalesce(case when p->'cardapio'->>'numerar' in ('true','false')
                                then (p->'cardapio'->>'numerar')::boolean end, false),
       -- a fileira das categorias presa no alto, acompanhando a rolagem (ligada se não disser nada)
       'fixar',   coalesce(case when p->'cardapio'->>'fixar' in ('true','false')
                                then (p->'cardapio'->>'fixar')::boolean end, true)),
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
    -- 75: quanto o motoboy ganha.
    'motoboy', jsonb_build_object(
       'modo',   case when p->'motoboy'->>'modo' = 'fixo' then 'fixo' else 'taxa' end,
       'valor',  least(greatest(coalesce(case when p->'motoboy'->>'valor' ~ '^[0-9]{1,4}([.][0-9]+)?$'
                                              then (p->'motoboy'->>'valor')::numeric end, 0), 0), 1000),
       'diaria', least(greatest(coalesce(case when p->'motoboy'->>'diaria' ~ '^[0-9]{1,4}([.][0-9]+)?$'
                                              then (p->'motoboy'->>'diaria')::numeric end, 0), 0), 5000)),
    'fidelidade', jsonb_build_object(
       'ligado',   coalesce((p->'fidelidade'->>'ligado')::boolean, false),
       'pedidos',  least(greatest(coalesce(case when p->'fidelidade'->>'pedidos' ~ '^[0-9]{1,2}$'
                                                then (p->'fidelidade'->>'pedidos')::int end, 10), 2), 50),
       'desconto', least(greatest(coalesce(case when p->'fidelidade'->>'desconto' ~ '^[0-9]{1,2}([.][0-9]+)?$'
                                                then (p->'fidelidade'->>'desconto')::numeric end, 10), 1), 50)))
  from (select case when jsonb_typeof(s.cfg->'pedidos') = 'object'
                    then s.cfg->'pedidos' else '{}'::jsonb end as p
          from public.saloes s where s.id = p_salao) x
$$;

create or replace function public.pedidos_da_casa(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.saloes; c jsonb;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
  if s.id is null then return jsonb_build_object('ligado', false); end if;
  c := public.cfg_pedidos(s.id);
  return (c - 'entregadores' - 'motoboy') || jsonb_build_object(
    'ligado', s.tipo = 'restaurante' and coalesce(public.recurso_bool(s.id, 'loja'), false),
    'aberto', (c->>'aceitando')::boolean and public.aberto_agora(s.id),
    'servicosTambem', coalesce(s.cfg->>'usaServicos', '') = 'true',
    -- (81) Pix online: a opção ligada E o Mercado Pago conectado.
    'pixOnline', coalesce((c->>'pixOnline')::boolean, false)
                 and exists (select 1 from public.mp_contas m where m.salao_id = s.id),
    /* (79) Os itens em promoção HOJE, com o preço cheio para riscar. Só os
       que a cliente vê no cardápio (ativo, no link, com preço à mostra). */
    'promocoes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'preco', v.preco, 'cheio', p.preco, 'ate', p.promo_ate)
             order by p.nome)
        from public.produtos p,
             lateral (select public.preco_vigente(p.preco, p.preco_promo, p.promo_ate, s.fuso) as preco) v
       where p.salao_id = s.id and p.ativo and p.venda_online and p.preco_visivel
         and v.preco < p.preco), '[]'::jsonb),
    /* (82) O número de cada item, para a lista numerada ("quero o 14"). Vai
       à parte, como as promoções: a vitrine() não precisa mudar. */
    'numeros', coalesce((
      select jsonb_agg(jsonb_build_object('id', p.id, 'numero', p.numero) order by p.numero)
        from public.produtos p
       where p.salao_id = s.id and p.ativo and p.venda_online and p.numero is not null), '[]'::jsonb));
end $$;
revoke all on function public.pedidos_da_casa(text) from public;
grant execute on function public.pedidos_da_casa(text) to anon, authenticated;

-- ###########################################################################
-- ## 83_segmento.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — o tipo do estabelecimento que a cliente vê (83)
--
-- "O Paivas não é restaurante, é lanchonete." O sistema continua um só
-- (saloes.tipo = 'restaurante'); isto é o NOME que aparece no link, embaixo do
-- nome da casa, e nas frases do pedido ("a lanchonete passa a chave Pix…").
--
-- Fica em `cfg.pedidos.segmento` e chega ao link pelo pedidos_da_casa() (que
-- devolve a configuração dos pedidos). Valor de fora da lista = restaurante.
-- Pode rodar mais de uma vez.
-- ===========================================================================

create or replace function public.cfg_pedidos(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'aceitando', coalesce((p->>'aceitando')::boolean, true),
    'entrega',   coalesce((p->>'entrega')::boolean, true),
    'retirada',  coalesce((p->>'retirada')::boolean, true),
    'taxaPadrao', greatest(coalesce(case when p->>'taxaPadrao' ~ '^[0-9]+([.][0-9]+)?$'
                                         then (p->>'taxaPadrao')::numeric end, 0), 0),
    'taxas', coalesce((select jsonb_agg(jsonb_build_object(
                         'bairro', btrim(t->>'bairro'),
                         'taxa', greatest(coalesce(case when t->>'taxa' ~ '^[0-9]+([.][0-9]+)?$'
                                                        then (t->>'taxa')::numeric end, 0), 0)))
                         from jsonb_array_elements(case when jsonb_typeof(p->'taxas') = 'array'
                                                        then p->'taxas' else '[]'::jsonb end) t
                        where coalesce(btrim(t->>'bairro'), '') <> ''), '[]'::jsonb),
    'minimo', greatest(coalesce(case when p->>'minimo' ~ '^[0-9]+([.][0-9]+)?$'
                                     then (p->>'minimo')::numeric end, 0), 0),
    'tempo', nullif(left(btrim(coalesce(p->>'tempo', '')), 40), ''),
    'pagamentos', coalesce((select jsonb_agg(x) from jsonb_array_elements_text(
                              case when jsonb_typeof(p->'pagamentos') = 'array'
                                   then p->'pagamentos' else '[]'::jsonb end) x
                             where x in ('pix','dinheiro','debito','credito','cartao')),
                           '["pix","dinheiro","debito","credito"]'::jsonb),
    -- 81: oferecer "Pix online" no link (só vale com o Mercado Pago conectado).
    'pixOnline', coalesce(case when p->>'pixOnline' in ('true','false') then (p->>'pixOnline')::boolean end, false),
    /* 82: como o cardápio aparece no link — com as fotos (o de sempre) ou só
       a lista, como o cardápio impresso —, se cada item mostra o número, e se
       a fileira das categorias fica presa no alto enquanto se rola tudo. */
    'cardapio', jsonb_build_object(
       'estilo',  case when p->'cardapio'->>'estilo' = 'lista' then 'lista' else 'fotos' end,
       'numerar', coalesce(case when p->'cardapio'->>'numerar' in ('true','false')
                                then (p->'cardapio'->>'numerar')::boolean end, false),
       -- a fileira das categorias presa no alto, acompanhando a rolagem (ligada se não disser nada)
       'fixar',   coalesce(case when p->'cardapio'->>'fixar' in ('true','false')
                                then (p->'cardapio'->>'fixar')::boolean end, true)),
    /* 83: o tipo do estabelecimento que a cliente vê (Lanchonete, Pizzaria…).
       Só os da lista; o resto vira restaurante. Ver funcionamento.js. */
    'segmento', case when p->>'segmento' in ('restaurante','lanchonete','hamburgueria','pizzaria',
                        'acaiteria','pastelaria','padaria','cafeteria','doceria','sorveteria',
                        'marmitaria','espetaria','bar','adega','food_truck')
                     then p->>'segmento' else 'restaurante' end,
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
    -- 75: quanto o motoboy ganha.
    'motoboy', jsonb_build_object(
       'modo',   case when p->'motoboy'->>'modo' = 'fixo' then 'fixo' else 'taxa' end,
       'valor',  least(greatest(coalesce(case when p->'motoboy'->>'valor' ~ '^[0-9]{1,4}([.][0-9]+)?$'
                                              then (p->'motoboy'->>'valor')::numeric end, 0), 0), 1000),
       'diaria', least(greatest(coalesce(case when p->'motoboy'->>'diaria' ~ '^[0-9]{1,4}([.][0-9]+)?$'
                                              then (p->'motoboy'->>'diaria')::numeric end, 0), 0), 5000)),
    'fidelidade', jsonb_build_object(
       'ligado',   coalesce((p->'fidelidade'->>'ligado')::boolean, false),
       'pedidos',  least(greatest(coalesce(case when p->'fidelidade'->>'pedidos' ~ '^[0-9]{1,2}$'
                                                then (p->'fidelidade'->>'pedidos')::int end, 10), 2), 50),
       'desconto', least(greatest(coalesce(case when p->'fidelidade'->>'desconto' ~ '^[0-9]{1,2}([.][0-9]+)?$'
                                                then (p->'fidelidade'->>'desconto')::numeric end, 10), 1), 50)))
  from (select case when jsonb_typeof(s.cfg->'pedidos') = 'object'
                    then s.cfg->'pedidos' else '{}'::jsonb end as p
          from public.saloes s where s.id = p_salao) x
$$;

-- ###########################################################################
-- ## 84_cliente_whatsapp.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — o cliente é o WhatsApp dele; e o aniversário no pedido (84)
--
-- "Veja se está funcionando para saber que cliente é… é pelo WhatsApp?"
--
-- É. O link acha a ficha pelo WhatsApp (só os números, com ou sem o 55), e o
-- cliente que entrou com a conta, pela conta. O que estava errado era o pedido
-- lançado pela EQUIPE (balcão, telefone, mesa): ali quem está logado é o dono,
-- e a busca pela conta vinha antes do telefone. A primeira ficha nova nascia
-- presa à conta do dono, e todo cliente novo depois caía nela, trocando o
-- WhatsApp da ficha pelo dele. Este arquivo:
--
--   1. ficha_do_cliente(): para a equipe, a conta logada não conta — só o
--      WhatsApp digitado;
--   2. conserta as fichas que já se misturaram: a ficha volta ao WhatsApp do
--      seu primeiro pedido (o do mesmo nome), solta a conta do dono, e cada
--      pedido de outro número vai para a ficha daquele número (com a venda
--      junto);
--   3. aniversario_do_pedido(): o aniversário que o cliente põe no pedido
--      (opcional) vai para a ficha — só se ela ainda não tiver um;
--   4. cfg_pedidos(): a chave 'aniversario' (perguntar ou não no pedido).
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

-- ── 1. A FICHA PELO WHATSAPP ────────────────────────────────────────────────
create or replace function public.ficha_do_cliente(
  p_salao uuid, p_nome text, p_tel text
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  /* ⚠ (84) QUEM ESTÁ LOGADO SÓ CONTA QUANDO É O PRÓPRIO CLIENTE. No pedido
     que o dono ou a equipe lança (balcão, telefone, mesa), quem está logado
     é o DONO: a primeira ficha nova nascia presa à conta dele, e todo
     cliente novo depois caía nela — pelo login, antes do telefone —, ainda
     trocando o WhatsApp da ficha pelo do último. Ana, Beto e Caio viravam
     uma ficha só, "Ana", com o número do Caio. Para a equipe, o cliente é o
     WhatsApp que ela digitou. */
  v_perfil  uuid := case when public.e_equipe(p_salao) then null else auth.uid() end;
  v_cliente uuid;
begin
  /* ⚠ O TELEFONE SEM O 55 NA FRENTE. Comparado ao pé da letra,
     "(51) 99999-8888" e "+55 51 99999-8888" eram duas pessoas: nascia uma
     segunda ficha, com o limite de horários dela, o histórico partido em
     dois e a marca "precisa de confirmação" ficando para trás. O celular
     preenche o campo sozinho no formato internacional, então não é caso raro.
     (A conta é a mesma do `telefone_nacional()` do 09, escrita aqui porque
     este arquivo vem antes.) */
  p_tel := nullif(public.so_digitos(p_tel), '');
  if length(p_tel) >= 12 and left(p_tel, 2) = '55' then p_tel := substr(p_tel, 3); end if;

  if v_perfil is not null then
    select c.id into v_cliente from public.clientes c
     where c.salao_id = p_salao and c.perfil_id = v_perfil;
  end if;

  if v_cliente is null and p_tel is not null then
    select c.id into v_cliente from public.clientes c
     where c.salao_id = p_salao and c.telefone = p_tel;
    -- Ficha gravada antes desta regra, com o 55: acha do mesmo jeito.
    if v_cliente is null then
      select c.id into v_cliente from public.clientes c
       where c.salao_id = p_salao and c.telefone = '55' || p_tel
       limit 1;
    end if;
  end if;

  if v_cliente is null then
    insert into public.clientes (salao_id, perfil_id, nome, telefone)
         values (p_salao, v_perfil, p_nome, p_tel)
      returning clientes.id into v_cliente;
    return v_cliente;
  end if;

  /* Reencontrou a ficha. Só preenche o que falta: sobrescrever o nome
     apagaria a correção que a recepção fez na ficha.

     O telefone novo entra apenas se ninguém mais o tiver neste restaurante — a
     outra trava, `ux_cli_tel`, derrubaria a marcação inteira, e a pessoa
     está aqui para marcar horário, não para arrumar cadastro. Na dúvida fica
     o que já estava, e o restaurante conserta pelo painel. */
  update public.clientes c
     set perfil_id = case
           when c.perfil_id is not null then c.perfil_id
           when v_perfil is null then null
           /* A ficha foi achada pelo TELEFONE, não pelo login. Sem SMS não
              existe prova de que o número é de quem digitou: pode ser o do
              marido, o da mãe, ou um dígito trocado. Amarrar a conta à ficha
              nesse caso adotaria o histórico de outra pessoa PARA SEMPRE —
              dali em diante toda marcação cairia lá.

              Com o nome batendo, é a mesma pessoa criando conta depois de já
              ter sido cadastrada no balcão — o caso comum, e esse continua
              amarrando. */
           when public.mesmo_primeiro_nome(c.nome, p_nome) then v_perfil
           else null end,
         telefone  = case
           when p_tel is null or p_tel = c.telefone then c.telefone
           when exists (select 1 from public.clientes o
                         where o.salao_id = p_salao
                           and o.telefone = p_tel
                           and o.id <> c.id) then c.telefone
           else p_tel end
   where c.id = v_cliente;

  return v_cliente;
end $$;
revoke all on function public.ficha_do_cliente(uuid, text, text) from public;

-- ── 2. O CONSERTO DAS FICHAS MISTURADAS ─────────────────────────────────────
/* Só as fichas presas à conta de alguém da EQUIPE do próprio restaurante e
   que têm pedido — o rastro exato do defeito. Rodar de novo não acha nada:
   a conta da equipe sai da ficha no primeiro conserto. */
create or replace function public.consertar_fichas_da_equipe()
returns int language plpgsql security definer set search_path = public as $conserto$
declare
  n       int := 0;
  f       record;
  p       record;
  v_certo text;
  v_outra uuid;
begin
  for f in
    select c.id, c.salao_id, c.nome, c.telefone from public.clientes c
     where c.perfil_id is not null
       and exists (select 1 from public.vinculos v
                    where v.salao_id = c.salao_id and v.perfil_id = c.perfil_id
                      and v.papel in ('dono','admin','recepcao','profissional'))
       and exists (select 1 from public.pedidos q where q.cliente_id = c.id)
  loop
    -- a) o WhatsApp de verdade da ficha: o do primeiro pedido com o mesmo nome
    select q.telefone into v_certo from public.pedidos q
     where q.cliente_id = f.id and coalesce(q.telefone, '') <> ''
       and public.mesmo_primeiro_nome(q.nome, f.nome)
     order by q.criado_em limit 1;
    if v_certo is not null and v_certo is distinct from f.telefone
       and not exists (select 1 from public.clientes o
                        where o.salao_id = f.salao_id and o.telefone = v_certo and o.id <> f.id) then
      update public.clientes set telefone = v_certo where id = f.id;
      f.telefone := v_certo;
    end if;
    -- b) a conta do dono sai da ficha
    update public.clientes set perfil_id = null where id = f.id;
    n := n + 1;
    -- c) cada pedido de outro número vai para a ficha daquele número
    for p in
      select q.id, q.nome, q.telefone, q.comanda_id from public.pedidos q
       where q.cliente_id = f.id and coalesce(q.telefone, '') <> ''
         and q.telefone is distinct from f.telefone
       order by q.criado_em
    loop
      v_outra := null;
      select o.id into v_outra from public.clientes o
       where o.salao_id = f.salao_id and o.id <> f.id
         and (o.telefone = p.telefone or o.telefone = '55' || p.telefone)
       limit 1;
      if v_outra is null then
        insert into public.clientes (salao_id, nome, telefone)
             values (f.salao_id, coalesce(nullif(btrim(p.nome), ''), 'Cliente'), p.telefone)
          returning id into v_outra;
      end if;
      update public.pedidos set cliente_id = v_outra where id = p.id;
      if p.comanda_id is not null then
        update public.comandas set cliente_id = v_outra
         where id = p.comanda_id and cliente_id = f.id;
      end if;
    end loop;
  end loop;
  return n;
end
$conserto$;
revoke all on function public.consertar_fichas_da_equipe() from public, anon, authenticated;
-- Roda uma vez agora, calado: quem cola o arquivo não precisa de uma tabela com "0".
do $roda$ begin perform public.consertar_fichas_da_equipe(); end $roda$;

-- ── 3. O ANIVERSÁRIO DO PEDIDO ──────────────────────────────────────────────
/* Chamado pelo link logo depois do fazer_pedido(), com o token que só quem
   pediu tem. Uma chamada à parte de propósito: o aniversário é opcional, e
   não pode derrubar o pedido. Só preenche ficha SEM data — a que o dono
   corrigiu, ou a que o cliente já deu, não muda. Só no dia do pedido. */
create or replace function public.aniversario_do_pedido(p_token uuid, p_nascimento date)
returns boolean language plpgsql security definer set search_path = public as $$
declare
  v_cli uuid;
begin
  if p_token is null or p_nascimento is null then return false; end if;
  if p_nascimento > current_date or p_nascimento < date '1900-01-01' then
    raise exception 'Confira a data do aniversário.' using errcode = 'check_violation';
  end if;
  select q.cliente_id into v_cli from public.pedidos q
   where q.token = p_token and q.criado_em > now() - interval '1 day';
  if v_cli is null then return false; end if;
  update public.clientes set nascimento = p_nascimento
   where id = v_cli and nascimento is null;
  return found;
end $$;
revoke all on function public.aniversario_do_pedido(uuid, date) from public;
grant execute on function public.aniversario_do_pedido(uuid, date) to anon, authenticated;

-- ── 4. PERGUNTAR OU NÃO ─────────────────────────────────────────────────────
create or replace function public.cfg_pedidos(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'aceitando', coalesce((p->>'aceitando')::boolean, true),
    'entrega',   coalesce((p->>'entrega')::boolean, true),
    'retirada',  coalesce((p->>'retirada')::boolean, true),
    'taxaPadrao', greatest(coalesce(case when p->>'taxaPadrao' ~ '^[0-9]+([.][0-9]+)?$'
                                         then (p->>'taxaPadrao')::numeric end, 0), 0),
    'taxas', coalesce((select jsonb_agg(jsonb_build_object(
                         'bairro', btrim(t->>'bairro'),
                         'taxa', greatest(coalesce(case when t->>'taxa' ~ '^[0-9]+([.][0-9]+)?$'
                                                        then (t->>'taxa')::numeric end, 0), 0)))
                         from jsonb_array_elements(case when jsonb_typeof(p->'taxas') = 'array'
                                                        then p->'taxas' else '[]'::jsonb end) t
                        where coalesce(btrim(t->>'bairro'), '') <> ''), '[]'::jsonb),
    'minimo', greatest(coalesce(case when p->>'minimo' ~ '^[0-9]+([.][0-9]+)?$'
                                     then (p->>'minimo')::numeric end, 0), 0),
    'tempo', nullif(left(btrim(coalesce(p->>'tempo', '')), 40), ''),
    'pagamentos', coalesce((select jsonb_agg(x) from jsonb_array_elements_text(
                              case when jsonb_typeof(p->'pagamentos') = 'array'
                                   then p->'pagamentos' else '[]'::jsonb end) x
                             where x in ('pix','dinheiro','debito','credito','cartao')),
                           '["pix","dinheiro","debito","credito"]'::jsonb),
    -- 81: oferecer "Pix online" no link (só vale com o Mercado Pago conectado).
    'pixOnline', coalesce(case when p->>'pixOnline' in ('true','false') then (p->>'pixOnline')::boolean end, false),
    /* 82: como o cardápio aparece no link — com as fotos (o de sempre) ou só
       a lista, como o cardápio impresso —, se cada item mostra o número, e se
       a fileira das categorias fica presa no alto enquanto se rola tudo. */
    'cardapio', jsonb_build_object(
       'estilo',  case when p->'cardapio'->>'estilo' = 'lista' then 'lista' else 'fotos' end,
       'numerar', coalesce(case when p->'cardapio'->>'numerar' in ('true','false')
                                then (p->'cardapio'->>'numerar')::boolean end, false),
       -- a fileira das categorias presa no alto, acompanhando a rolagem (ligada se não disser nada)
       'fixar',   coalesce(case when p->'cardapio'->>'fixar' in ('true','false')
                                then (p->'cardapio'->>'fixar')::boolean end, true)),
    /* 83: o tipo do estabelecimento que a cliente vê (Lanchonete, Pizzaria…).
       Só os da lista; o resto vira restaurante. Ver funcionamento.js. */
    'segmento', case when p->>'segmento' in ('restaurante','lanchonete','hamburgueria','pizzaria',
                        'acaiteria','pastelaria','padaria','cafeteria','doceria','sorveteria',
                        'marmitaria','espetaria','bar','adega','food_truck')
                     then p->>'segmento' else 'restaurante' end,
    /* 84: perguntar o aniversário no pedido do link (o cliente pode pular).
       Ligado se não disser nada. */
    'aniversario', coalesce(case when p->>'aniversario' in ('true','false')
                                 then (p->>'aniversario')::boolean end, true),
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
    -- 75: quanto o motoboy ganha.
    'motoboy', jsonb_build_object(
       'modo',   case when p->'motoboy'->>'modo' = 'fixo' then 'fixo' else 'taxa' end,
       'valor',  least(greatest(coalesce(case when p->'motoboy'->>'valor' ~ '^[0-9]{1,4}([.][0-9]+)?$'
                                              then (p->'motoboy'->>'valor')::numeric end, 0), 0), 1000),
       'diaria', least(greatest(coalesce(case when p->'motoboy'->>'diaria' ~ '^[0-9]{1,4}([.][0-9]+)?$'
                                              then (p->'motoboy'->>'diaria')::numeric end, 0), 0), 5000)),
    'fidelidade', jsonb_build_object(
       'ligado',   coalesce((p->'fidelidade'->>'ligado')::boolean, false),
       'pedidos',  least(greatest(coalesce(case when p->'fidelidade'->>'pedidos' ~ '^[0-9]{1,2}$'
                                                then (p->'fidelidade'->>'pedidos')::int end, 10), 2), 50),
       'desconto', least(greatest(coalesce(case when p->'fidelidade'->>'desconto' ~ '^[0-9]{1,2}([.][0-9]+)?$'
                                                then (p->'fidelidade'->>'desconto')::numeric end, 10), 1), 50)))
  from (select case when jsonb_typeof(s.cfg->'pedidos') = 'object'
                    then s.cfg->'pedidos' else '{}'::jsonb end as p
          from public.saloes s where s.id = p_salao) x
$$;

-- ###########################################################################
-- ## 85_endereco_estilo.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — o destaque do endereço na capa (85)
--
-- "A cor e a moldura usadas no endereço: tudo configurável, organizado para
-- qualquer um entender." O endereço embaixo do nome (rua; bairro e cidade)
-- ganha uma escolha em Aparência → Topo e capa → "Endereço embaixo do nome":
--
--   auto     brilho em volta das letras só quando a foto de fundo aparece
--            forte (o de sempre; quem nunca escolheu fica assim);
--   brilho   sempre o brilho em volta das letras;
--   faixa    uma faixa clara atrás do endereço;
--   nenhum   o texto simples.
--
-- Fica em cfg.enderecoEstilo e chega ao link pela vitrine() — que é reescrita
-- inteira aqui (é uma função só), igual à do 25_loja.sql, com a chave nova.
-- No plano Grátis ela sai junto com as outras de aparência. Pode rodar mais
-- de uma vez.
-- ===========================================================================

create or replace function public.vitrine(p_slug text)
returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'salao', jsonb_build_object(
      'id', s.id, 'slug', s.slug, 'nome', s.nome, 'tipo', s.tipo,
      -- "Feito com PediHub" no rodapé do link simples (Grátis, 22_cotas).
      'selo', not coalesce(public.recurso_bool(s.id, 'aparencia'), false),
      'logo', s.logo, 'capa', s.capa,
      'telefone', s.telefone, 'whatsapp', s.whatsapp,
      'endereco', s.endereco, 'fuso', s.fuso,
      -- A tela precisa saber até quando desenhar o calendário. Sai daqui
      -- pronto, já com o limite aplicado, para a tela não ter que repetir a
      -- regra — e não ter como discordar dela.
      'diasLiberados', public.dias_liberados(s.id),

      /* ── A APARÊNCIA QUE O RESTAURANTE ESCOLHEU ──────────────────────────────
         Só as três chaves visuais, nomeadas uma a uma — nunca o `cfg`
         inteiro. `cfg` é jsonb e vai crescer; devolvê-lo por atacado
         significa publicar para qualquer visitante toda configuração que
         alguém puser lá no futuro, sem ninguém decidir isso. Chave nova só
         aparece aqui se for escrita aqui, de propósito.

         Nulo quer dizer "não escolheu", e a tela usa o padrão dela — assim
         restaurante antigo, criado antes disto existir, continua bonito sem
         precisar de migração. */
      'cor',  c.cfg->>'cor',
      'tema', c.cfg->>'tema',
      /* ── ⚠ AS QUATRO PENEIRAS, E POR QUE NENHUMA USA `::` DIRETO ──────
         `'abacaxi'::boolean` e `'abacaxi'::int` LEVANTAM no Postgres — não
         devolvem nulo. Dentro da `vitrine()` isso não é "o ajuste não pega":
         é a função inteira caindo, e ela é a ÚNICA porta da página da
         cliente. A casa sai do ar por um caractere, com o link que o restaurante
         mandou no WhatsApp.

         Medido, uma chave por vez, num banco de verdade: as quatro derrubavam
         a `vitrine()`. Eram as últimas — o `loja` e o `usaServicos` já tinham
         sido peneirados; estas ficaram para trás porque eu consertei a que
         estava mexendo e não varri o resto.

         ⚠ E O LADO SEGURO NÃO É O MESMO NOS QUATRO.

         `brilho` nasce LIGADO: lixo deixa ligado, que é o visual de hoje.
         `precoNaCapa` nasce DESLIGADO, e a peneira é invertida — só publica
         preço quem escreveu exatamente que quer. Lixo aqui não pode revelar
         valor que o dono não mandou mostrar; é o único dos quatro em que o
         erro custa dinheiro.
         `capaFoco` e `veu` são números sem padrão: lixo vira nulo, e a página
         usa o que ela já usava quando a chave não existia. */
      'precoNaCapa', lower(btrim(coalesce(c.cfg->>'precoNaCapa', 'false')))
                       in ('true', 't', '1', 'yes', 'sim'),
      -- A imagem de fundo da página, que o dono anexa em Identidade visual.
      -- Mora no `cfg` e não numa coluna própria de propósito: `cfg` é jsonb
      -- e já existe, então nenhum restaurante precisa de migração de tabela.
      'fundo', c.cfg->>'fundo',
      -- O brilho do botão principal. Ausente quer dizer LIGADO: é o padrão, e
      -- assim restaurante criado antes disto existir já nasce com ele.
      'brilho', lower(btrim(coalesce(c.cfg->>'brilho', 'true')))
                  not in ('false', 'f', '0', 'no', 'nao', 'não'),
      -- A letra do nome na capa. Nulo = a tela decide pelo tipo do negócio.
      'letra', c.cfg->>'letra',
      /* De onde sai o slide da capa: 'servicos' (as fotos dos serviços) ou
         'galeria' (as mídias que o dono subiu). E a galeria em si — uma
         lista de {url, tipo, legenda}. Vem nomeada, como todo o resto: o
         `cfg` inteiro nunca é devolvido. */
      'slideDe', c.cfg->>'slideDe',
      'galeria', coalesce(c.cfg->'galeria', '[]'::jsonb),
      -- Enquadramento da foto de capa (0 = topo à vista, 100 = pé) e quanto
      -- da imagem de fundo aparece por baixo do véu. Nulo = o padrão da tela.
      'capaFoco', case when c.cfg->>'capaFoco' ~ '^[0-9]+$'
                       then (c.cfg->>'capaFoco')::int end,
      'veu', case when c.cfg->>'veu' ~ '^[0-9]+$'
                  then (c.cfg->>'veu')::int end,
      /* Quanto os cartões fecham sobre a foto de fundo: 'auto', 'vidro' ou
         'fechado'. Nulo = 'auto', que é o que a tela faz sozinha — então
         restaurante criado antes disto não precisa de migração nenhuma.

         ⚠ Precisa ESTAR AQUI para existir. O `cfg` inteiro nunca é
         devolvido, cada chave é nomeada uma a uma, e ajuste que não aparece
         nesta lista fica preso no painel: o dono escolhe, o painel grava, a
         prévia obedece, e a página da cliente nunca fica sabendo. */
      'cartoes', c.cfg->>'cartoes',
      /* 85: o destaque do endereço embaixo do nome: 'auto' (brilho quando a
         foto de fundo aparece forte), 'brilho', 'faixa' ou 'nenhum'. */
      'enderecoEstilo', c.cfg->>'enderecoEstilo',

      /* A FORMA do cartão de serviço: `reta` (o de sempre) ou
         `elegante`. Ausente vale `reta`, então restaurante criado antes
         disto existir não muda de aparência e não há migração.

         ⚠ É outro eixo, e não um valor de `cartoes`. Aquele decide o
         quanto o cartão FECHA sobre a foto de capa; este decide a
         forma. Juntar os dois tornaria impossível pedir moldura
         elegante com fundo de vidro. */
      'moldura', coalesce(c.cfg->>'moldura', 'reta'),

      /* ── ⚠ OS DOIS MÓDULOS DA CASA ────────────────────────────────────
         `usaServicos` e `loja` dizem com o que o estabelecimento trabalha:
         agenda, loja, ou as duas. Os dois nascem LIGADOS — é o que todo restaurante
         já é hoje, e nenhum deles muda de comportamento por causa destas
         linhas.

         `loja` já existia e já peneirava a lista de produtos lá embaixo. Era
         meio interruptor: o banco o respeitava, nenhuma tela o ligava, e a
         página da cliente nem o lia. Agora ele é a outra metade de um par, e
         a capa se monta a partir dos dois. Ausente = ligada, porque os
         PRODUTOS já nascem fechados um a um — exigir dois "sim" faria o dono
         marcar o produto e não entender por que nada apareceu.

         ⚠ E O NOME É `usaServicos`, NÃO `servicos`. A vitrine já devolve uma
         chave `servicos` — é a LISTA. Duas coisas diferentes com o mesmo nome
         no mesmo objeto é o tipo de colisão que compila, roda, e entrega a
         lista onde alguém esperava um sim/não.

         ⚠ E A PENEIRA É DE TEXTO, NÃO `::boolean`. Estava `(...)::boolean`
         aqui — copiado sem pensar quando o `loja` nasceu, e sem consequência
         enquanto NENHUMA TELA escrevia a chave: o `cfg` só continha o que o
         painel punha, e o painel não punha nada. A partir de agora o dono
         liga e desliga isto, e `'abacaxi'::boolean` LEVANTA no Postgres — não
         devolve nulo. Um `cfg` com lixo derrubaria a `vitrine()` inteira, que
         é a única porta da página da cliente: a casa toda sairia do ar por um
         caractere.

         É a mesma armadilha do `antecedenciaMin` com `'abc'::int` no 14, e a
         mesma resposta do `usa_comanda()` no 29 — a terceira vez que ela
         aparece neste projeto. Só desliga quem escreveu exatamente que quer
         desligar; qualquer outra coisa deixa ligado, que é o lado seguro.

         (Inline, e não uma chamada ao `usa_comanda()`: esta é uma função SQL,
         que compila o corpo na hora, e o 29 roda DEPOIS do 25 nos dois
         pacotes. Chamar dali seria a mesma pedra do `v.dias` lá em cima.) */
      'loja', lower(btrim(coalesce(c.cfg->>'loja', 'true')))
                not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'usaServicos', lower(btrim(coalesce(c.cfg->>'usaServicos', 'true')))
                       not in ('false', 'f', '0', 'no', 'nao', 'não'),

      /* ── OS SERVIÇOS QUE APARECEM NA CAPA ─────────────────────────────
         Lista de ids que o dono marcou como destaque. Um restaurante com vinte
         serviços não cabe numa primeira dobra de celular: sem escolha, a
         capa vira um catálogo que ninguém rola até o fim, e o serviço que
         paga a conta fica embaixo do que ninguém pede.

         ⚠ VAZIO NÃO QUER DIZER "NENHUM", quer dizer "não escolhi" — e aí a
         capa decide sozinha (os primeiros, com foto na frente). Tratar vazio
         como "esconda tudo" deixaria sem vitrine todo restaurante que já existe, no
         dia da atualização, sem ninguém ter pedido.

         Fica no `cfg`, e não numa coluna de `servicos`, porque é uma decisão
         da CAPA: qual é a vitrine desta casa. Em `servicos.destaque` ela
         viraria uma propriedade do serviço, e a mesma pergunta voltaria no
         dia em que a capa quisesse ORDEM — que o id numa lista já dá de
         graça, e uma coluna booleana não dá. */
      'destaques', coalesce(c.cfg->'destaques', '[]'::jsonb),

      /* ── DE QUANTO EM QUANTO TEMPO O LINK OFERECE HORÁRIO ─────────────
         15, 30 ou 60 minutos. Ausente vale 15, que é o que a agenda sempre
         fez — restaurante que já usa o sistema não pode acordar com a lista de
         horários diferente sem ter pedido.

         ⚠ ISTO É APARÊNCIA, NÃO DISPONIBILIDADE. A `horarios_livres()`
         continua calculando de 15 em 15, e é ela que decide o que EXISTE.
         Este número só RALEIA a lista que a cliente vê: um encaixe de 08:15
         lançado no balcão continua valendo, e a recepção continua podendo
         marcar em qualquer minuto.

         ⚠ E O CAST PASSA POR UMA PENEIRA DE TEXTO, de propósito.
         `(c.cfg->>'passoHorarios')::int` com lixo dentro — "abc", ou uma
         string vazia gravada por engano — não devolve nulo: ele LEVANTA
         ERRO, e a `vitrine()` inteira morre junto. Quer dizer: a página da
         cliente deixaria de abrir por causa de um valor torto numa chave de
         aparência. É armadilha velha conhecida deste projeto, e a saída é
         sempre a mesma — comparar como texto antes de converter. */
      'passoHorarios', case
        when c.cfg->>'passoHorarios' in ('15','30','60')
          then (c.cfg->>'passoHorarios')::int else 15 end,
      /* O restaurante pede senha para marcar ("Exigir senha", Meu negócio)?
         Ausente = não: todo restaurante que já existe segue como sempre. Booleano
         pela peneira de texto, como o `fitaBrilho` abaixo. */
      'exigeSenha', lower(btrim(coalesce(c.cfg->>'exigeSenha', 'false')))
                      in ('true', 't', '1', 'sim', 'yes'),

      /* ── A CAMADA DE PERSONALIZAÇÃO POR ESTABELECIMENTO ────────────────
         Cinco chaves, e as cinco AUSENTES no restaurante que nunca mexeu — que é
         o estado de todo restaurante que já existe. Ausente aqui não é "vazio": é
         "faça como sempre fez", e a página da cliente trata assim.

         ⚠ `cores` É UM OBJETO COM BURACOS, DE PROPÓSITO. Cada cor que o dono
         NÃO escolheu fica de fora, e a tela a calcula a partir da principal,
         como faz desde sempre — medindo contraste para decidir a letra. Se
         gravássemos as nove sempre, a conta de hoje congelaria dentro do
         restaurante, e melhorar o cálculo depois não chegaria em ninguém.

         `modo` ausente vale `atual`: o visual de hoje, sem nada novo ligado.
         É o que garante que ninguém acorde com a página diferente. */
      'cores',     coalesce(c.cfg->'cores', '{}'::jsonb),
      'modo',      coalesce(c.cfg->>'modo', 'atual'),
      'logoForma', coalesce(c.cfg->>'logoForma', 'circular'),
      -- A espessura do anel em volta da logo. `media` é o que a página fazia
      -- antes desta escolha existir, então restaurante que nunca mexeu não muda.
      'logoBorda', coalesce(c.cfg->>'logoBorda', 'media'),
      -- A forma da caixa do carrossel. `panoramico` é o 16/8 de antes.
      'slideForma', coalesce(c.cfg->>'slideForma', 'panoramico'),
      /* ── A FITA DO CARRINHO, EM METAL ─────────────────────────────────
         Cinco chaves, e as cinco AUSENTES no restaurante que nunca mexeu. Ausente
         não quer dizer "desligado": quer dizer "o metal de fábrica", que é o
         mesmo do botão de agendar.

         ⚠ `fitaBrilho` SAI COMO BOOLEANO, com a peneira de letra. Não é
         capricho: é a mesma armadilha do `loja` logo acima, e aqui ela morde
         mais fácil porque esta chave é gravada por um botão de dois estados
         — se alguém um dia gravar a string "nao" em vez de `false`, um
         `::boolean` derruba a `vitrine()` inteira. */
      'fitaMetal',  coalesce(c.cfg->>'fitaMetal', 'media'),
      'fitaBrilho', lower(btrim(coalesce(c.cfg->>'fitaBrilho', 'true')))
                      not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'fitaTempo',  coalesce(c.cfg->>'fitaTempo', 'media'),
      /* Sem coalesce: nulo é "não escolhi", e a página herda a cor do botão.
         Um padrão aqui seria uma cor cravada no banco. */
      'fitaCor',    c.cfg->>'fitaCor',
      'fitaBorda',  coalesce(c.cfg->>'fitaBorda', 'reta'),
      'fundoTipo', coalesce(c.cfg->>'fundoTipo', 'cor'),
      'gradiente', c.cfg->>'gradiente'
    )
    /* ── HORÁRIOS, PAGAMENTOS E A APRESENTAÇÃO ──────────────────────────────
       Num SEGUNDO jsonb_build_object, somado ao primeiro com `||`. Função no
       Postgres aceita no máximo 100 argumentos, e o objeto de cima já passa
       de 70 — mais uma rodada de chaves ali e a vitrine() inteira deixaria
       de compilar, levando junto a página de todos os restaurantes.

       Nenhum cast: o que não for objeto vira nulo, e a página peneira de novo
       (funcionamento.js). `::jsonb` ou `::int` em texto do dono já derrubou a
       vitrine inteira neste projeto, mais de uma vez. */
    || jsonb_build_object(
      'funcionamento', case when jsonb_typeof(c.cfg->'funcionamento') = 'object'
                            then c.cfg->'funcionamento' end,
      'pagamentos',    case when jsonb_typeof(c.cfg->'pagamentos') = 'object'
                            then c.cfg->'pagamentos' end,
      'sobre',     nullif(left(btrim(coalesce(c.cfg->>'sobre', '')), 600), ''),
      'instagram', nullif(left(regexp_replace(coalesce(c.cfg->>'instagram', ''),
                                              '[^A-Za-z0-9._]', '', 'g'), 30), ''),
      /* Onde a foto de capa encontra o fundo. Só `reta` sai daqui; ausente
         (nulo) é o arco de sempre, então restaurante que nunca escolheu não muda. */
      'capaForma', case when c.cfg->>'capaForma' = 'reta' then 'reta' end,
      /* O estilo dos atalhos (Pagamentos, Horários, Informações). Só objeto
         passa, sem cast nenhum: os números são peneirados na página. Nulo é
         o cartão com borda de sempre. */
      'atalhos', case when jsonb_typeof(c.cfg->'atalhos') = 'object'
                      then c.cfg->'atalhos' end,
      /* O acabamento do botão de baixo ("Agendar horário" fixo no pé):
         metal e faixa de luz. Só objeto passa, como os atalhos; a página
         peneira os valores (aplicarRodape). Nulo é o botão liso de sempre. */
      'rodape', case when jsonb_typeof(c.cfg->'rodape') = 'object'
                     then c.cfg->'rodape' end,
      /* O botão "Ver produtos" igual ao Agendar horário. Só 'metal' sai;
         nulo é o discreto de sempre. */
      'botaoProdutos', case when c.cfg->>'botaoProdutos' = 'metal' then 'metal' end,
      /* ── COM UMA PESSOA SÓ NO SERVIÇO, PULAR O "COM QUEM?" ──────────────
         O dono escolhe em Meu restaurante. Nasce DESLIGADO: a tela aparece, com
         a única pessoa já marcada — é o que o link faz hoje. A peneira é de
         texto, como a do `precoNaCapa`: `'abacaxi'::boolean` LEVANTARIA e
         derrubaria a `vitrine()` inteira; aqui lixo só mostra a tela. */
      'pularComQuem', lower(btrim(coalesce(c.cfg->>'pularComQuem', 'false')))
                        in ('true', 't', '1', 'yes', 'sim'),
      /* ── A ABERTURA COM O LOGO ─────────────────────────────────────────
         O dono escolhe em Aparência → Abertura. Só objeto passa, sem cast
         nenhum — como os atalhos: o efeito, o tempo e o fundo são peneirados
         na página (`lerIntro`), e lixo vira "sem abertura". Nulo é o link
         de sempre, que abre direto na página. */
      'intro', case when jsonb_typeof(c.cfg->'intro') = 'object'
                    then c.cfg->'intro' end
    ),

    /* ── ⚠ A LOJA, E OS DOIS CAMPOS QUE NÃO PODEM SAIR DAQUI ──────────────
       `custo` é quanto o DONO paga pelo produto. Publicar isso entrega a
       margem dele a qualquer concorrente que abra a página — e a página é
       pública por construção, sem login nenhum. `comissao_pct` é o acerto
       dele com a equipe, que também não é assunto de quem compra.

       Por isso cada campo é NOMEADO, um a um, e nunca `to_jsonb(p)`. Foi
       exatamente assim que três vazamentos apareceram na varredura de
       segurança deste projeto: função `security definer` devolvendo mais do
       que devia, sem ninguém ter decidido isso.

       ⚠ E REPARE NO QUE NÃO GOVERNA A LISTA: `estoque`.

       Seria natural esconder o que está com estoque zero. A coluna nasce ZERO
       e usá-la aqui marcaria como esgotado todo produto recém-cadastrado — e
       o dono passaria a tarde tentando entender por que a loja dele, cheia de
       produto, aparece vazia para a cliente.

       ── ⚠ E POR QUE ISSO NÃO MUDOU COM O MÓDULO 26 ─────────────────────
       Este comentário dizia "NADA no sistema movimenta o estoque — nem a
       comanda", e prometia que o "esgotado" entraria aqui no dia em que a
       comanda desse baixa. O 26_estoque.sql passou a dar, e a frase virou
       mentira. A CONCLUSÃO, porém, continua a mesma — e é por isso que a
       correção é do texto e não do código.

       Dar baixa não é o mesmo que saber quanto tem. O 26 só SUBTRAI: ninguém
       preenche a contagem inicial por ele. Restaurante que cadastra produto sem
       digitar quantidade continua com zero em tudo, e esconder por estoque
       continuaria escondendo a loja inteira de quem mais precisa dela.

       O "esgotado" entra no dia em que o estoque for verdade — o que depende
       de o dono ter contado, não de o sistema ter subtraído.

       Até lá, quem decide o que aparece é o `venda_online`, que é um clique
       consciente. E o pedido vai pelo WhatsApp justamente para a dona poder
       responder "essa cor acabou" — a mensagem termina em "pode confirmar o
       que tem disponível?" por este motivo. */
    'produtos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', pr.id, 'nome', pr.nome, 'marca', pr.marca,
               'descricao', pr.descricao, 'foto', pr.foto,
               -- A categoria vira o filtro embaixo da busca da loja.
               'categoria', nullif(btrim(pr.categoria), ''),
               /* ⚠ NULO, e não o preço com uma marca do lado. Mandar o valor
                  e pedir para a tela não mostrar é publicar o preço mesmo
                  assim: ele viaja pela rede e fica visível a quem abrir o
                  inspetor. Preço escondido tem que sair escondido daqui. */
               'preco', case when pr.preco_visivel then pr.preco else null end)
             order by pr.nome)
        from public.produtos pr
       where pr.salao_id = s.id and pr.ativo and pr.venda_online
         and lower(btrim(coalesce(c.cfg->>'loja', 'true')))
               not in ('false', 'f', '0', 'no', 'nao', 'não')), '[]'::jsonb),

    /* ── ⚠ `dias` PRECISA VIR JUNTO, E NÃO É ENFEITE ─────────────────────
       Quem RECUSA é o banco (`porque_nao_agenda`, no 31). Sem esta chave a
       página da cliente saberia que a segunda-feira não tem horário e não
       saberia POR QUÊ — e a faixa de dias marcaria o dia como "cheio", que é
       mentira: o restaurante está vazio, o serviço é que não é feito ali.

       "Cheio" manda a pessoa esperar uma vaga que nunca vai abrir. Com os
       dias na mão, a tela diz o que é e ela troca de dia num toque.

       Nulo ou vazio = todos os dias, igual ao banco. Serviço que já existe
       vem com nulo, e a tela não muda nada para ele. */
    'servicos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', v.id, 'nome', v.nome, 'categoria', v.categoria,
               'descricao', v.descricao, 'duracaoMin', v.duracao_min,
               'preco', v.preco, 'foto', v.foto,
               'dias', case when v.dias is null or cardinality(v.dias) = 0
                            then null else to_jsonb(v.dias) end,

               /* ── ⚠ O PREÇO DE VERDADE, E POR QUE ELE PRECISOU VIR ───────
                  Aqui saía só `v.preco`, o do catálogo. E o `agendar()` cobra
                  a escada: regra, preço do par, catálogo. MEDIDO na bancada,
                  com o corte a R$ 90 no catálogo e R$ 130 com a profissional:

                      a vitrine mostrava ......... R$  90
                      o agendar() marcava por .... R$ 130

                  Quarenta reais de surpresa no balcão — e a tela não estava
                  errada por descuido: ela nunca soube que existia um segundo
                  preço. Esta é a pior das divergências de dinheiro do
                  projeto, porque é a única que a CLIENTE paga.

                  `precoPorProf` são só os pares que DIFEREM do catálogo: um
                  restaurante onde todo mundo cobra igual não carrega nada a mais.

                  `regras` já vêm NA ORDEM EM QUE GANHAM. A página pega a
                  primeira que casar e pronto — sem repetir em JavaScript a
                  conta de especificidade do 33, que é onde um espelho desses
                  diverge do original com o tempo.

                  `precoMin` é o menor que pode acontecer na janela aberta da
                  agenda, contando pares e regras. É o "a partir de" da capa,
                  onde ainda não há dia nem profissional escolhidos. */
               'precoPorProf', (
                 select jsonb_object_agg(sp.profissional_id, sp.preco)
                   from public.servicos_profissionais sp
                   join public.profissionais p2 on p2.id = sp.profissional_id
                  where sp.servico_id = v.id and sp.preco is not null
                    and sp.preco <> v.preco and p2.ativo and p2.aceita_online),
               'regras', (
                 select jsonb_agg(jsonb_build_object(
                          'profissionalId', r.profissional_id, 'preco', r.preco,
                          'de', r.de, 'ate', r.ate,
                          'dias', case when r.dias is null
                                         or cardinality(r.dias) = 0
                                       then null else to_jsonb(r.dias) end,
                          'horaIni', r.hora_ini, 'horaFim', r.hora_fim)
                        order by (case when r.profissional_id is not null then 8 else 0 end)
                               + (case when r.dias is not null
                                        and cardinality(r.dias) > 0 then 4 else 0 end)
                               + (case when r.hora_ini is not null then 2 else 0 end)
                               + (case when r.de is not null or r.ate is not null
                                       then 1 else 0 end) desc,
                                 r.criado_em desc, r.id desc)
                   from public.precos_regras r
                  where r.servico_id = v.id and r.ativo
                    and (r.ate is null or r.ate >= public.hoje_no_salao(s.id))
                    and (r.de  is null or r.de  <= public.hoje_no_salao(s.id)
                                               + public.dias_liberados(s.id))),
               /* ⚠ A CONTA VEM ESCRITA AQUI, e não por uma chamada ao
                  `preco_minimo_do_servico()` do 33. Mesma pedra da tabela
                  logo acima: o corpo desta função compila agora, e o 33 só
                  roda daqui a oito arquivos. A função lá continua existindo
                  para quem precisar dela de fora; esta é a cópia que a
                  vitrine precisa enxergar sem depender da ordem. */
               'precoMin', least(
                 v.preco,
                 (select min(r2.preco) from public.precos_regras r2
                   where r2.ativo and r2.servico_id = v.id
                     and (r2.de  is null or r2.de  <= public.hoje_no_salao(s.id)
                                                    + public.dias_liberados(s.id))
                     and (r2.ate is null or r2.ate >= public.hoje_no_salao(s.id))),
                 (select min(sp.preco) from public.servicos_profissionais sp
                   join public.profissionais p3 on p3.id = sp.profissional_id
                  where sp.servico_id = v.id and sp.preco is not null
                    and p3.ativo and p3.aceita_online)))
             order by v.categoria nulls last, v.nome)
        from public.servicos v
       where v.salao_id = s.id and v.ativo and v.aceita_online
         /* ⚠ O MÓDULO PENEIRA A LISTA AQUI, e não só na tela. Deixar a lista
            sair e pedir para a página não desenhar seria publicar o catálogo
            de um restaurante que decidiu não trabalhar com serviços — visível a
            quem abrisse o inspetor. É a mesma trava que a loja já tinha, e
            pela mesma razão. */
         and lower(btrim(coalesce(c.cfg->>'usaServicos', 'true')))
               not in ('false', 'f', '0', 'no', 'nao', 'não')), '[]'::jsonb),

    'profissionais', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'nome', coalesce(p.apelido, p.nome),
               'foto', p.foto,
               -- Lista vazia = faz tudo. É como um restaurante pequeno começa, e a
               -- tela já trata assim.
               'servicos', (select coalesce(jsonb_agg(sp.servico_id), '[]'::jsonb)
                              from public.servicos_profissionais sp
                             where sp.profissional_id = p.id))
             order by p.criado_em, p.id)
        from public.profissionais p
       where p.salao_id = s.id and p.ativo and p.aceita_online
         -- A cota do plano vale aqui também: profissional fora da cota não
         -- pode aparecer como opção, senão a cliente escolhe e leva um erro
         -- do gatilho na cara ao confirmar.
         and public.profissional_na_cota(p.id)), '[]'::jsonb)
  )
  from public.saloes s
  /* ⚠ O `cfg` QUE O LINK ENXERGA É O DO PLANO (22_cotas). No Grátis o link
     é o simples: as chaves de aparência saem (cada uma cai no padrão, como
     num restaurante recém-criado) e a loja desliga. Feito aqui, no banco, e não
     na página da cliente: a página obedece o que vem, e o dono não manda no
     navegador de quem visita. Personalizar continua guardado — volta tudo
     no dia em que ele assinar. */
  cross join lateral (select
      case when coalesce(public.recurso_bool(s.id, 'aparencia'), false) then coalesce(s.cfg, '{}'::jsonb)
           else coalesce(s.cfg, '{}'::jsonb) - array[
             'atalhos','botaoProdutos','brilho','capaFoco','capaForma','cartoes','cor','enderecoEstilo',
             'cores','fitaBorda','fitaBrilho','fitaCor','fitaMetal','fitaTempo','fundo',
             'fundoTipo','galeria','gradiente','intro','letra','logoBorda','logoForma',
             'modo','moldura','rodape','slideDe','slideForma','tema','veu']
      end
      || case when coalesce(public.recurso_bool(s.id, 'loja'), false) then '{}'::jsonb
              else '{"loja": "false"}'::jsonb end as cfg) c
  where s.slug = p_slug and s.status = 'ativo'
$$;

-- ###########################################################################
-- ## 86_link_do_pedido.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — o link do pedido, para a lanchonete mandar no WhatsApp (86)
--
-- "Depois que a lanchonete confirma, aparecer no pedido uma moldura para
-- enviar no WhatsApp todos os dados do pedido e o link Acompanhar pedido."
--
-- O link de acompanhar é o do cardápio com o código secreto do pedido
-- (cardapio.html?salao=...&pedido=<token>) — o mesmo que só a cliente tinha,
-- guardado no celular dela. Quem não tem conta passa a abrir o pedido em
-- qualquer aparelho. A tela de Pedidos não recebia esse código (e não deve
-- recebê-lo para todos de uma vez): esta função entrega o de UM pedido, só
-- para a equipe do próprio estabelecimento, na hora de mandar a mensagem.
-- Pode rodar mais de uma vez.
-- ===========================================================================

create or replace function public.token_do_pedido(p_pedido uuid)
returns uuid language plpgsql stable security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  return v.token;
end $$;
revoke all on function public.token_do_pedido(uuid) from public, anon;
grant execute on function public.token_do_pedido(uuid) to authenticated;

-- ###########################################################################
-- ## 87_cliente_no_pedido.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — o cliente já cadastrado, no Novo pedido do painel (87)
--
-- "No Novo pedido, não posso achar o cliente já cadastrado? E cadastrar na
-- hora?" A busca pelo nome usa as fichas que o painel já tem. Esta função
-- completa o que a ficha não guarda: pelo WhatsApp, quantos pedidos a pessoa
-- já fez, quando foi o último e o ÚLTIMO ENDEREÇO de entrega — para o caixa
-- não digitar de novo a rua de quem pede toda semana. Só para a equipe do
-- próprio estabelecimento. (Cadastrar na hora o banco já fazia: o pedido
-- lançado com nome e WhatsApp cria a ficha pelo WhatsApp — o 84.)
-- Pode rodar mais de uma vez.
-- ===========================================================================

create or replace function public.cliente_para_pedido(p_salao uuid, p_telefone text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_tel text;
  r     jsonb;
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  v_tel := public.telefone_nacional(p_telefone);
  if coalesce(v_tel, '') = '' or length(v_tel) < 10 then return null; end if;
  select jsonb_build_object(
           'pedidos', count(*) filter (where p.status <> 'cancelado'),
           'ultimo',  max(p.criado_em),
           'entrega', (select jsonb_build_object('endereco', q.endereco, 'bairro', q.bairro)
                         from public.pedidos q
                        where q.salao_id = p_salao and q.telefone = v_tel
                          and q.tipo_entrega = 'entrega' and q.endereco is not null
                        order by q.criado_em desc limit 1))
    into r
    from public.pedidos p
   where p.salao_id = p_salao and p.telefone = v_tel;
  return r;
end $$;
revoke all on function public.cliente_para_pedido(uuid, text) from public, anon;
grant execute on function public.cliente_para_pedido(uuid, text) to authenticated;

-- ###########################################################################
-- ## 88_planos_por_porte.sql
-- ###########################################################################

-- ===========================================================================
-- 88_planos_por_porte.sql — os planos pelo tamanho da operação
--
-- "E se for uma lanchonete de 1.000 pedidos por dia? Tem que pensar em todo
-- tipo de restaurante e de pedidos, por isso o plano tem que ser correto."
-- (29/11/2026). Um plano só, a R$ 97, servia igual para quem faz 300 pedidos
-- por mês e para quem faz 30.000. Agora o plano é pelo PORTE:
--
--   Grátis     R$ 0     até 50 pedidos por mês (passou, o link para: 66)
--   Essencial  R$ 129,90 até 1.000 pedidos por mês   (uns 33 por dia; era R$ 97 até 02/12/2026)
--   Avançado   R$ 249,90 até 3.000                   (uns 100 por dia)
--   Grande     R$ 449,90 até 10.000                  (uns 330 por dia)
--   Rede       R$ 849,90 acima disso (a partir de; sob medida pelo preço especial)
--
-- Todos os planos pagos têm TODOS os recursos — o Avançado, o Grande e a Rede
-- são o Essencial copiado, só com a faixa maior. O WhatsApp automático sai do
-- plano e vira pacote de mensagens à parte (cada aviso custa na Meta); até a
-- Meta estar ligada, ele aparece como "em breve" (`WHATSAPP_AUTOMATICO_PRONTO`,
-- no app.html). O Profissional (`time`) sai da venda — quem já está nele
-- continua renovando (76).
--
-- ── A FAIXA NÃO TRAVA PEDIDO ──────────────────────────────────────────────
-- `pedidos_faixa` é uma chave nova, de propósito diferente da `pedidos_mes`
-- do Grátis: a do Grátis recusa o pedido (66); a faixa NUNCA recusa. Pedido
-- recusado de quem paga é cliente com fome e restaurante perdendo venda.
--
-- Passou da faixa DOIS MESES SEGUIDOS (os dois últimos meses fechados, no fuso
-- do restaurante), a renovação seguinte é no plano da faixa certa: o painel
-- avisa, e o banco recusa renovar abaixo dela (`exigir_plano_a_venda`, que o
-- Pix e o cartão já chamam). Um mês só acima (uma promoção, um feriado) não
-- muda nada.
--
-- Os códigos são os que o sistema já tinha (`individual`, `duo`, `equipe`,
-- `salao`): a cobrança, o cartão, os módulos adicionais e o painel da
-- plataforma já sabem lidar com eles.
--
-- Pode rodar mais de uma vez. Preço muda aqui E no PRECOS.sql, os dois
-- juntos (o planos_porte.test.sql confere).
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) OS PLANOS
-- ---------------------------------------------------------------------------
-- O Essencial é o Profissional sem o WhatsApp automático e sem o Crediário
-- (módulo à parte) — a mesma conta do 66, repetida aqui para este arquivo
-- bastar sozinho num banco que ainda não recebeu o 66 novo.
update public.planos e
   set recursos = e.recursos || (t.recursos - 'mensagens_mes' - 'lembrete_whatsapp' - 'crediario')
                  || jsonb_build_object('mensagens_mes', 0, 'lembrete_whatsapp', false)
  from public.planos t
 where e.codigo = 'individual' and t.codigo = 'time';

update public.planos set
  nome = 'Essencial', preco_mes = 129.90, ordem = 2, ativo = true,
  recursos = recursos || jsonb_build_object('pedidos_faixa', 1000)
 where codigo = 'individual';

-- O Avançado, o Grande e a Rede: o Essencial inteiro, com a faixa maior (a
-- Rede, sem faixa). Copiado, para nunca um plano maior ter menos recurso.
update public.planos p set
  nome = v.nome, preco_mes = v.preco, ordem = v.ordem, ativo = true,
  recursos = (e.recursos - 'pedidos_faixa')
             || case when v.faixa is null then '{}'::jsonb
                     else jsonb_build_object('pedidos_faixa', v.faixa) end
  from (values ('duo',    'Avançado', 249.90, 3, 3000),
               ('equipe', 'Grande',   449.90, 4, 10000),
               ('salao',  'Rede',     849.90, 5, null::int)) as v(codigo, nome, preco, ordem, faixa),
       public.planos e
 where p.codigo = v.codigo and e.codigo = 'individual';

-- A Rede não tem faixa: tira a chave, caso tenha sobrado de outra colagem.
update public.planos set recursos = recursos - 'pedidos_faixa' where codigo = 'salao';

-- O Profissional sai da venda: o WhatsApp automático vira pacote à parte.
update public.planos set ativo = false, ordem = 9 where codigo = 'time';

/* ⚠ QUEM ESTÁ NUM PLANO FORA DA VENDA CONTINUA LENDO O SEU PLANO.
   A leitura de `planos` era só dos ativos (02_rls: é a vitrine de preços). Com
   o Profissional fora da venda, o painel de quem está nele não achava o
   próprio plano, tratava a casa como Grátis e escondia o Caixa (o
   papeis.test.mjs pegou). Agora lê também o plano de um restaurante em que a
   pessoa trabalha — o visitante sem login continua vendo só a vitrine. */
-- A pergunta "é o plano de uma casa minha?" passa por uma função do dono do
-- banco: o visitante não lê `assinaturas`, e uma subconsulta direta na regra
-- derrubava a vitrine inteira para ele ("permission denied for table
-- assinaturas"). Ela só responde sim/não, e só sobre as casas de quem pergunta.
create or replace function public.plano_de_casa_minha(p_codigo text)
returns boolean language sql stable security definer set search_path = public as $$
  select auth.uid() is not null
     and exists (select 1 from public.assinaturas a
                  where a.plano = p_codigo and public.e_equipe(a.salao_id))
$$;
revoke all on function public.plano_de_casa_minha(text) from public;
grant execute on function public.plano_de_casa_minha(text) to anon, authenticated;

drop policy if exists plano_ler on public.planos;
create policy plano_ler on public.planos for select to anon, authenticated
  using ( ativo or is_super() or public.plano_de_casa_minha(codigo) );

-- ---------------------------------------------------------------------------
-- 2) OS PEDIDOS DE UM MÊS
--
-- `p_meses_atras` 0 é o mês corrente; 1, o passado; 2, o retrasado — sempre no
-- fuso do restaurante. Cancelado e Pix que não caiu não contam: não é venda.
-- ---------------------------------------------------------------------------
create or replace function public.pedidos_do_mes(p_salao uuid, p_meses_atras int default 0)
returns int language sql stable security definer set search_path = public as $$
  with f as (select coalesce(s.fuso, 'America/Sao_Paulo') as fuso from public.saloes s where s.id = p_salao),
       m as (select date_trunc('month', now() at time zone f.fuso)
                      - make_interval(months => greatest(coalesce(p_meses_atras, 0), 0)) as ini,
                    f.fuso
               from f)
  select count(*)::int
    from public.pedidos p, m
   where p.salao_id = p_salao
     and p.criado_em >= (m.ini at time zone m.fuso)
     and p.criado_em <  ((m.ini + interval '1 month') at time zone m.fuso)
     and p.status not in ('cancelado', 'aguardando_pagamento')
$$;
revoke all on function public.pedidos_do_mes(uuid, int) from public, anon, authenticated;
grant execute on function public.pedidos_do_mes(uuid, int) to service_role;

-- ---------------------------------------------------------------------------
-- 3) O PLANO QUE A FAIXA PEDE
--
-- O menor plano à venda cuja faixa cabe no MENOR dos dois últimos meses
-- fechados — "passou dois meses seguidos". Sem pedido nenhum, o Essencial.
-- ---------------------------------------------------------------------------
create or replace function public.plano_exigido_pela_faixa(p_salao uuid)
returns text language plpgsql stable security definer set search_path = public as $$
declare v_menor int;
begin
  v_menor := least(public.pedidos_do_mes(p_salao, 1), public.pedidos_do_mes(p_salao, 2));
  return (select pl.codigo from public.planos pl
           where pl.ativo and pl.preco_mes > 0
             and coalesce((pl.recursos ->> 'pedidos_faixa')::int, 2147483647) >= v_menor
           order by coalesce((pl.recursos ->> 'pedidos_faixa')::int, 2147483647), pl.preco_mes
           limit 1);
end $$;
revoke all on function public.plano_exigido_pela_faixa(uuid) from public, anon, authenticated;
grant execute on function public.plano_exigido_pela_faixa(uuid) to service_role;

-- "1.000", "10.000" — o número como o dono lê.
create or replace function public.milhar(p_n int)
returns text language sql immutable set search_path = public as $$
  select replace(to_char(p_n, 'FM999,999,999'), ',', '.')
$$;

-- ---------------------------------------------------------------------------
-- 4) A VENDA RESPEITA A FAIXA
--
-- A do 76 (plano desativado não se vende), mais: não se compra nem renova um
-- plano de faixa MENOR que a que os dois últimos meses pedem. O Pix
-- (`abrir_cobranca`) e o cartão (`preparar_cartao`) já chamam esta função.
-- ---------------------------------------------------------------------------
create or replace function public.exigir_plano_a_venda(p_salao uuid, p_plano text)
returns void language plpgsql stable security definer set search_path = public as $$
declare
  v_faixa    int;
  v_nome     text;
  v_exigido  text;
  v_faixa_ex int;
  v_nome_ex  text;
begin
  if exists (select 1 from public.planos where codigo = p_plano and not ativo)
     and not exists (select 1 from public.assinaturas where salao_id = p_salao and plano = p_plano)
     and not public.is_super() then
    raise exception 'Este plano não está mais à venda. Escolha um dos planos da tela.'
      using errcode = 'check_violation';
  end if;
  if public.is_super() then return; end if;

  select (recursos ->> 'pedidos_faixa')::int, nome into v_faixa, v_nome
    from public.planos where codigo = p_plano;
  if v_faixa is null then return; end if;          -- sem faixa (a Rede, os antigos)

  v_exigido := public.plano_exigido_pela_faixa(p_salao);
  select coalesce((recursos ->> 'pedidos_faixa')::int, 2147483647), nome into v_faixa_ex, v_nome_ex
    from public.planos where codigo = v_exigido;
  if v_exigido is not null and v_faixa_ex > v_faixa then
    raise exception 'Nos dois últimos meses o restaurante passou de % pedidos, a faixa do %. A renovação é no plano %.',
      public.milhar(v_faixa), v_nome, v_nome_ex
      using errcode = 'check_violation';
  end if;
end $$;
revoke all on function public.exigir_plano_a_venda(uuid, text) from public, anon, authenticated;
grant execute on function public.exigir_plano_a_venda(uuid, text) to service_role;

-- ---------------------------------------------------------------------------
-- 5) O QUE O PAINEL MOSTRA
--
-- Os pedidos deste mês e dos dois anteriores, a faixa do plano (ou o teto do
-- Grátis, que trava) e o plano que a faixa pede. Só para quem cuida do plano.
-- ---------------------------------------------------------------------------
create or replace function public.faixa_de_pedidos(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_plano   text;
  v_rec     jsonb;
  v_exigido text;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  v_plano := public.plano_efetivo(p_salao);
  select recursos into v_rec from public.planos where codigo = v_plano;
  v_exigido := public.plano_exigido_pela_faixa(p_salao);
  return jsonb_build_object(
    'plano',        v_plano,
    'faixa',        (v_rec ->> 'pedidos_faixa')::int,
    'tetoGratis',   (v_rec ->> 'pedidos_mes')::int,
    'noMes',        public.pedidos_do_mes(p_salao, 0),
    'mesPassado',   public.pedidos_do_mes(p_salao, 1),
    'retrasado',    public.pedidos_do_mes(p_salao, 2),
    'exigido',      v_exigido,
    'exigidoNome',  (select nome from public.planos where codigo = v_exigido),
    'exigidoFaixa', (select (recursos ->> 'pedidos_faixa')::int from public.planos where codigo = v_exigido),
    'exigidoPreco', (select preco_mes from public.planos where codigo = v_exigido));
end $$;
revoke all on function public.faixa_de_pedidos(uuid) from public, anon;
grant execute on function public.faixa_de_pedidos(uuid) to authenticated;

-- ###########################################################################
-- ## 89_dashboard_pedidos.sql
-- ###########################################################################

-- ===========================================================================
-- 89_dashboard_pedidos.sql — o Dashboard conta PEDIDOS
--
-- "O Dashboard tem algo de agendamento: faça uma varredura em todo o sistema,
-- tire agendamento e coloque pedidos" (29/11/2026). O `painel_grafico()` (30)
-- nasceu no salão: os "pendentes" eram agendamentos esperando resposta, o
-- "hoje" eram atendimentos, e "o que mais vende" só contava SERVIÇO — numa
-- lanchonete, sempre zero, vazio ou de outro negócio.
--
-- Agora:
--   · pendentes   = pedidos esperando alguém aceitar;
--   · hoje        = os pedidos de hoje: quantos ainda andam, quantos foram
--                   feitos e quanto já foi entregue;
--   · o que mais vende = os itens do cardápio, em quantidade, das vendas
--                   fechadas (o pedido entregue vira venda: 65);
--   · o faturamento, quem mais gasta e quem sumiu continuam das vendas
--     fechadas — que já são os pedidos entregues.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

create or replace function public.painel_grafico(p_salao uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso  text;
  v_hoje  date;
begin
  /* Mesma linha do `relatorio()`: faturamento da casa inteira é assunto de
     GESTÃO, não da recepção nem de quem atende. E é ela que impede o dono do
     restaurante B de ler o ano do restaurante A trocando o uuid na chamada. */
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;

  select fuso into v_fuso from public.saloes where id = p_salao;
  v_fuso := coalesce(v_fuso, 'America/Sao_Paulo');
  v_hoje := (now() at time zone v_fuso)::date;

  return jsonb_build_object(

    /* ── DOZE MESES, INCLUSIVE OS VAZIOS ──────────────────────────────────
       O `generate_series` existe para isto: um mês sem faturamento tem que
       aparecer como zero, e não sumir. Vindo só os meses com venda, a linha
       do gráfico ligaria março a setembro como se fossem vizinhos — e o
       restaurante pareceria ter crescido quando na verdade ficou parado. */
    'ano', coalesce((
      select jsonb_agg(jsonb_build_object(
               'mes', to_char(m.ini, 'YYYY-MM'),
               'valor', coalesce((
                 select round(sum(t.total), 2)
                   from public.comandas_totais t
                  where t.salao_id = p_salao and t.status = 'fechada'
                    and (t.fechada_em at time zone v_fuso)::date >= m.ini::date
                    and (t.fechada_em at time zone v_fuso)::date
                        < (m.ini + interval '1 month')::date), 0))
             order by m.ini)
        from generate_series(
               date_trunc('month', v_hoje::timestamp) - interval '11 months',
               date_trunc('month', v_hoje::timestamp),
               interval '1 month') as m(ini)), '[]'::jsonb),

    -- Sete dias terminando HOJE. É a semana móvel, e não a semana do
    -- calendário: quem abre o dashboard numa terça quer os últimos sete
    -- dias, não dois dias de semana e cinco quadradinhos vazios.
    'semana', coalesce((
      select jsonb_agg(jsonb_build_object(
               'dia', d.dia::date,
               'valor', coalesce((
                 select round(sum(t.total), 2)
                   from public.comandas_totais t
                  where t.salao_id = p_salao and t.status = 'fechada'
                    and (t.fechada_em at time zone v_fuso)::date = d.dia::date), 0))
             order by d.dia)
        from generate_series(v_hoje - 6, v_hoje, interval '1 day') as d(dia)),
      '[]'::jsonb),

    /* ── O QUE ESTÁ ESPERANDO O DONO (89) ─────────────────────────────────
       No restaurante, quem espera é o PEDIDO que ainda não foi aceito. O Pix
       online que não caiu não é pedido para a cozinha (81): não conta. */
    'pendentes', (
      select count(*) from public.pedidos p
       where p.salao_id = p_salao and p.status = 'recebido'
         and not (p.pago_online and p.pago_em is null)),

    -- Os pedidos de hoje: os que ainda estão andando (aceitar, preparar,
    -- entregar), quantos foram feitos e quanto já foi entregue.
    'hojeRestam', (
      select count(*) from public.pedidos p
       where p.salao_id = p_salao
         and p.status in ('recebido', 'em_preparo', 'saiu', 'pronto')
         and not (p.pago_online and p.pago_em is null)
         and (p.criado_em at time zone v_fuso)::date = v_hoje),
    'hojePedidos', (
      select count(*) from public.pedidos p
       where p.salao_id = p_salao
         and p.status not in ('cancelado', 'aguardando_pagamento')
         and not (p.pago_online and p.pago_em is null)
         and (p.criado_em at time zone v_fuso)::date = v_hoje),
    'hojeValor', coalesce((
      select round(sum(p.total), 2) from public.pedidos p
       where p.salao_id = p_salao and p.status = 'entregue'
         and (p.criado_em at time zone v_fuso)::date = v_hoje), 0),

    /* ── O QUE MAIS VENDE, NOS ÚLTIMOS 90 DIAS (89) ───────────────────────
       Os itens do cardápio que mais saíram nas vendas fechadas — o pedido
       entregue vira venda (65). Conta a QUANTIDADE (3 X-Bacon num pedido são
       3) e ordena pelo dinheiro. A chave continua `topServicos`, que é a que a
       tela e a configuração do dashboard já guardam. */
    'topServicos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'nome', x.nome, 'qtd', x.qtd, 'valor', x.valor)
             order by x.valor desc)
        from (select coalesce(pr.nome, s.nome, i.descricao, 'Item') as nome,
                     round(sum(i.qtd))::int as qtd,
                     round(sum(i.total), 2) as valor
                from public.comanda_itens i
                join public.comandas c on c.id = i.comanda_id
                left join public.produtos pr on pr.id = i.produto_id
                left join public.servicos s on s.id = i.servico_id
               where c.salao_id = p_salao and c.status = 'fechada'
                 and (c.fechada_em at time zone v_fuso)::date >= v_hoje - 90
               group by 1
               order by 3 desc
               limit 5) x), '[]'::jsonb),

    -- Os clientes que mais gastaram no mesmo período: é com quem o restaurante
    -- fala primeiro numa promoção.
    'topClientes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'nome', x.nome, 'visitas', x.visitas, 'valor', x.valor)
             order by x.valor desc)
        from (select cl.nome,
                     count(distinct t.id) as visitas,
                     round(sum(t.total), 2) as valor
                from public.comandas_totais t
                join public.clientes cl on cl.id = t.cliente_id
               where t.salao_id = p_salao and t.status = 'fechada'
                 and (t.fechada_em at time zone v_fuso)::date >= v_hoje - 90
               group by cl.id, cl.nome
               order by 3 desc
               limit 5) x), '[]'::jsonb),

    /* ── QUEM SUMIU ───────────────────────────────────────────────────────
       Cliente que já veio e não volta há mais de 60 dias. É a lista mais
       rentável que um restaurante tem e a que ninguém faz: trazer de volta quem já
       conhece a casa custa uma mensagem, e conquistar uma nova custa
       anúncio.

       ⚠ QUEM NUNCA VEIO NÃO ENTRA. Ficha cadastrada e nunca atendida não é
       "sumida", é cadastro — e misturá-las faria o número crescer com o
       cadastro em vez de com o problema. */
    'sumidas', (
      select count(*) from (
        select t.cliente_id, max((t.fechada_em at time zone v_fuso)::date) as ultima
          from public.comandas_totais t
         where t.salao_id = p_salao and t.status = 'fechada'
         group by t.cliente_id) u
       where u.ultima < v_hoje - 60),

    'dia', v_hoje
  );
end $$;

/* A mesma porta do `relatorio()`: só quem está logado, e a própria função
   confere se é gestão. `anon` não entra — a página pública nunca precisa
   disto, e faturamento do restaurante não é assunto de visitante. */
revoke all on function public.painel_grafico(uuid) from public, anon;
grant execute on function public.painel_grafico(uuid) to authenticated;

-- ###########################################################################
-- ## 90_gratis_no_total.sql
-- ###########################################################################

-- ===========================================================================
-- 90_gratis_no_total.sql — "4 itens grátis no total", somando os grupos
--
-- "No açaí, o dono da Paivas falou que são 4 itens grátis no total, mas temos
-- as caldas e a banana, que não pagam nada — e o sistema está pegando a lista
-- dos 4 itens, a calda e a banana." Cada grupo tinha o seu limite: até 4 da
-- lista grátis, mais 1 calda, mais a banana (R$ 0, no grupo das frutas) — 6
-- itens sem pagar. Não havia como dizer "4 no total".
--
-- Agora:
--   · o ITEM ganha `gratis_total`: até quantas opções de R$ 0 o cliente leva,
--     somando os grupos (vazio = sem limite, como sempre foi);
--   · cada GRUPO ganha `conta_gratis` (ligado por padrão): se as opções de
--     R$ 0 dele entram nessa conta. "Ponto da carne" ou "Retirar cebola" são
--     de R$ 0 e não são brinde — é só desligar o grupo;
--   · a opção PAGA nunca entra na conta (o kiwi de R$ 6 no grupo das frutas
--     continua sendo pago, e não gasta grátis);
--   · o banco confere no pedido (`preco_com_opcoes`, que o link, o balcão, o
--     garçom e a mesa já usam); a tela mostra "Grátis: 3 de 4" e trava o 5º.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================
alter table public.produtos add column if not exists gratis_total smallint;
do $c$ begin
  if not exists (select 1 from pg_constraint where conname = 'produtos_gratis_total_check') then
    alter table public.produtos add constraint produtos_gratis_total_check
      check (gratis_total is null or gratis_total between 1 and 50);
  end if;
end $c$;
alter table public.produto_grupos add column if not exists conta_gratis boolean not null default true;

create or replace function public.grupos_do_produto(p_produto uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', g.id, 'nome', g.nome, 'min', g.min, 'max', g.max, 'regra', g.regra,
           -- 90: o grupo entra na conta dos grátis do item, e o limite do item
           -- (repetido em cada grupo: a lista de grupos é o que o link e o painel leem).
           'contaGratis', g.conta_gratis,
           'gratisTotal', (select pr.gratis_total from public.produtos pr where pr.id = p_produto),
           'opcoes', coalesce((select jsonb_agg(jsonb_build_object(
                         'id', o.id, 'nome', o.nome, 'preco', o.preco, 'ativo', o.ativo)
                         order by o.ordem, o.nome)
                       from public.produto_opcoes o where o.grupo_id = g.id), '[]'::jsonb))
         order by g.ordem, g.nome), '[]'::jsonb)
    from public.produto_grupos g
   where g.produto_id = p_produto
$$;

drop function if exists public.salvar_opcoes_do_produto(uuid, jsonb);
create or replace function public.salvar_opcoes_do_produto(p_produto uuid, p_grupos jsonb,
                                                            p_gratis_total int default -1)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_salao uuid; g jsonb; o jsonb; v_grupo uuid; v_og smallint := 0; v_oo smallint;
  v_min int; v_max int; v_nome text;
begin
  select salao_id into v_salao from public.produtos where id = p_produto;
  if v_salao is null or not public.e_gestor(v_salao) then
    raise exception 'Só a gestão muda o cardápio.' using errcode = 'insufficient_privilege';
  end if;
  if p_grupos is null or jsonb_typeof(p_grupos) <> 'array' then
    raise exception 'Os complementos vieram num formato que não entendo.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_grupos) > 15 then
    raise exception 'No máximo 15 grupos de complementos por item.' using errcode = 'check_violation';
  end if;

  delete from public.produto_grupos where produto_id = p_produto;
  for g in select value from jsonb_array_elements(p_grupos) loop
    v_og := v_og + 1;
    v_nome := nullif(left(btrim(coalesce(g->>'nome', '')), 60), '');
    if v_nome is null then
      raise exception 'Dê um nome a cada grupo (por exemplo: Tamanho, Borda, Adicionais).'
        using errcode = 'check_violation';
    end if;
    if jsonb_typeof(g->'opcoes') <> 'array' or jsonb_array_length(g->'opcoes') = 0 then
      raise exception 'O grupo "%" está sem opções.', v_nome using errcode = 'check_violation';
    end if;
    if jsonb_array_length(g->'opcoes') > 60 then
      raise exception 'O grupo "%" tem opções demais (máximo 60).', v_nome using errcode = 'check_violation';
    end if;
    v_min := coalesce(nullif(g->>'min', '')::int, 0);
    v_max := coalesce(nullif(g->>'max', '')::int, 1);
    if v_min < 0 or v_max < 1 or v_min > v_max or v_max > 20 then
      raise exception 'No grupo "%", confira o mínimo e o máximo.', v_nome using errcode = 'check_violation';
    end if;
    if v_min > jsonb_array_length(g->'opcoes') then
      raise exception 'O grupo "%" pede mais escolhas do que tem opções.', v_nome using errcode = 'check_violation';
    end if;
    insert into public.produto_grupos (id, salao_id, produto_id, nome, min, max, regra, ordem, conta_gratis)
    values (coalesce(nullif(g->>'id', '')::uuid, gen_random_uuid()), v_salao, p_produto, v_nome,
            v_min, v_max,
            case when g->>'regra' in ('soma', 'maior', 'media') then g->>'regra' else 'soma' end,
            v_og, coalesce((g->>'contaGratis')::boolean, true))
    returning id into v_grupo;
    v_oo := 0;
    for o in select value from jsonb_array_elements(g->'opcoes') loop
      v_oo := v_oo + 1;
      if nullif(btrim(coalesce(o->>'nome', '')), '') is null then
        raise exception 'No grupo "%", uma opção está sem nome.', v_nome using errcode = 'check_violation';
      end if;
      if coalesce(o->>'preco', '0') !~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'No grupo "%", confira o preço de "%".', v_nome, o->>'nome'
          using errcode = 'check_violation';
      end if;
      insert into public.produto_opcoes (id, grupo_id, salao_id, nome, preco, ativo, ordem)
      values (coalesce(nullif(o->>'id', '')::uuid, gen_random_uuid()), v_grupo, v_salao,
              left(btrim(o->>'nome'), 60),
              replace(coalesce(nullif(o->>'preco', ''), '0'), ',', '.')::numeric,
              coalesce((o->>'ativo')::boolean, true), v_oo);
    end loop;
  end loop;
  /* 90: o limite de grátis do item. -1 (o padrão) = não mexer: um painel
     antigo, que ainda não manda este campo, não apaga o limite de ninguém.
     Vazio ou 0 = sem limite. */
  if p_gratis_total is distinct from -1 then
    if p_gratis_total is not null and p_gratis_total <> 0
       and (p_gratis_total < 1 or p_gratis_total > 50) then
      raise exception 'O limite de itens grátis vai de 1 a 50 (ou vazio, sem limite).'
        using errcode = 'check_violation';
    end if;
    update public.produtos set gratis_total = nullif(p_gratis_total, 0) where id = p_produto;
  end if;
  return public.grupos_do_produto(p_produto);
end $$;

create or replace function public.preco_com_opcoes(p_produto uuid, p_base numeric, p_opcoes jsonb)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  g       record;
  v_ids   uuid[];
  v_sel   record;
  v_preco numeric := coalesce(p_base, 0);
  v_partes text[] := '{}';
  v_lista jsonb := '[]'::jsonb;
  v_txt   text;
  v_frac  text;
  v_total int;
  v_gratis int;
begin
  if p_opcoes is not null and jsonb_typeof(p_opcoes) <> 'array' then
    raise exception 'As opções do item vieram num formato que não entendo.' using errcode = 'check_violation';
  end if;
  begin
    select coalesce(array_agg(distinct x::uuid), '{}') into v_ids
      from jsonb_array_elements_text(coalesce(p_opcoes, '[]'::jsonb)) x;
  exception when others then
    raise exception 'Uma das opções do item não existe mais. Confira o pedido.' using errcode = 'check_violation';
  end;

  -- Toda opção escolhida tem de ser deste item e estar ligada.
  if exists (select 1 from unnest(v_ids) i
              where not exists (select 1 from public.produto_opcoes o
                                  join public.produto_grupos gg on gg.id = o.grupo_id
                                 where o.id = i and gg.produto_id = p_produto and o.ativo)) then
    raise exception 'Uma das opções escolhidas não está mais disponível. Confira o pedido.'
      using errcode = 'check_violation';
  end if;

  /* 90: "4 itens grátis no total". Conta as opções de R$ 0 escolhidas nos
     grupos que entram na conta (a calda, a banana, os adicionais grátis…). */
  select gratis_total into v_total from public.produtos where id = p_produto;
  if v_total is not null then
    select count(*) into v_gratis
      from public.produto_opcoes o join public.produto_grupos gg on gg.id = o.grupo_id
     where o.id = any(v_ids) and gg.produto_id = p_produto and gg.conta_gratis and o.preco = 0;
    if v_gratis > v_total then
      raise exception 'Neste item são até % itens grátis no total, e foram escolhidos %. Tire %.',
        v_total, v_gratis, v_gratis - v_total
        using errcode = 'check_violation';
    end if;
  end if;

  for g in select * from public.produto_grupos where produto_id = p_produto order by ordem, nome loop
    select count(*) as n, coalesce(sum(o.preco), 0) as soma, coalesce(max(o.preco), 0) as maior,
           coalesce(avg(o.preco), 0) as media,
           string_agg(o.nome, ', ' order by o.ordem, o.nome) as nomes,
           array_agg(o.nome order by o.ordem, o.nome) as lista
      into v_sel
      from public.produto_opcoes o where o.grupo_id = g.id and o.id = any(v_ids);
    if v_sel.n < g.min then
      raise exception '%', case when g.min = 1 then format('Escolha %s.', lower(g.nome))
                                else format('Em "%s", escolha pelo menos %s.', g.nome, g.min) end
        using errcode = 'check_violation';
    end if;
    if v_sel.n > g.max then
      raise exception 'Em "%", escolha no máximo %.', g.nome, g.max using errcode = 'check_violation';
    end if;
    if v_sel.n = 0 then continue; end if;

    v_preco := v_preco + round(case g.regra when 'maior' then v_sel.maior
                                            when 'media' then v_sel.media
                                            else v_sel.soma end, 2);
    -- Meio a meio: "½ Calabresa, ½ Frango" (um terço, um quarto...).
    if g.regra <> 'soma' and v_sel.n > 1 then
      v_frac := case v_sel.n when 2 then '½' when 3 then '⅓' when 4 then '¼' else '1/' || v_sel.n end;
      select string_agg(v_frac || ' ' || n, ', ') into v_txt from unnest(v_sel.lista) n;
    else
      v_txt := v_sel.nomes;
    end if;
    v_partes := v_partes || (g.nome || ': ' || v_txt);
    v_lista := v_lista || jsonb_build_object('grupo', g.nome, 'opcoes', to_jsonb(v_sel.lista));
  end loop;

  return jsonb_build_object('preco', round(v_preco, 2),
                            'texto', array_to_string(v_partes, ' · '),
                            'opcoes', v_lista);
end $$;

-- A assinatura do salvar ganhou o limite (com padrão): sai a de dois argumentos.
revoke all on function public.grupos_do_produto(uuid) from public, anon, authenticated;
revoke all on function public.salvar_opcoes_do_produto(uuid, jsonb, int) from public, anon;
grant execute on function public.salvar_opcoes_do_produto(uuid, jsonb, int) to authenticated;
revoke all on function public.preco_com_opcoes(uuid, numeric, jsonb) from public, anon, authenticated;

-- ###########################################################################
-- ## 91_gratis_e_quantidade.sql
-- ###########################################################################

-- ===========================================================================
-- 91_gratis_e_quantidade.sql — "4 grátis; passou, cobra" e "2x leite em pó"
--
-- O dono da Paivas, depois do 90: "Explica o que o cliente tem direito. Ao
-- invés de selecionar aparecer 1, porque o cliente pode pedir duas vezes o
-- leite em pó, seria em dobro e aí conta duas vezes. E colocar valor em cada
-- um que não tem valor: caso atinja os 4 itens do 300 ml, aí sim cobra a mais
-- — nos que não têm valor, colocar 2 reais."
--
-- O 90 contava só as opções de R$ 0 e TRAVAVA a quinta. Agora:
--   · cada GRUPO pode deixar REPETIR a mesma opção (`repetir`): o link mostra
--     − 2 + no lugar da caixinha, e "2x Leite em pó" conta 2 nos grátis e 2
--     no máximo do grupo. Só nos grupos que somam (meio a meio não repete);
--   · nos grupos que entram na conta (`conta_gratis`), conta TUDO o que for
--     escolhido, com preço ou sem. As N primeiras unidades saem de graça; da
--     N+1ª em diante, cada uma cobra o preço da opção. Quem tem preço vira
--     "grátis até N, depois R$ 2,00";
--   · opção de R$ 0 nunca passa do limite (não há o que cobrar): essa continua
--     travando, como no 90;
--   · havendo preços diferentes entre os que contam, os grátis são os mais
--     caros (a conta a favor do cliente, e a mesma no link e no banco).
--
-- ⚠ Com isso, um grupo PAGO marcado como "entra na conta" passa a ter as suas
-- opções grátis dentro do limite. O "Premium" do açaí precisa ficar desmarcado,
-- e o painel cria todo grupo novo desmarcado.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================
alter table public.produto_grupos add column if not exists repetir boolean not null default false;

create or replace function public.grupos_do_produto(p_produto uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', g.id, 'nome', g.nome, 'min', g.min, 'max', g.max, 'regra', g.regra,
           'contaGratis', g.conta_gratis,
           -- 91: a mesma opção mais de uma vez ("2x Leite em pó").
           'repetir', g.repetir,
           'gratisTotal', (select pr.gratis_total from public.produtos pr where pr.id = p_produto),
           'opcoes', coalesce((select jsonb_agg(jsonb_build_object(
                         'id', o.id, 'nome', o.nome, 'preco', o.preco, 'ativo', o.ativo)
                         order by o.ordem, o.nome)
                       from public.produto_opcoes o where o.grupo_id = g.id), '[]'::jsonb))
         order by g.ordem, g.nome), '[]'::jsonb)
    from public.produto_grupos g
   where g.produto_id = p_produto
$$;

create or replace function public.salvar_opcoes_do_produto(p_produto uuid, p_grupos jsonb,
                                                            p_gratis_total int default -1)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_salao uuid; g jsonb; o jsonb; v_grupo uuid; v_og smallint := 0; v_oo smallint;
  v_min int; v_max int; v_nome text; v_regra text;
begin
  select salao_id into v_salao from public.produtos where id = p_produto;
  if v_salao is null or not public.e_gestor(v_salao) then
    raise exception 'Só a gestão muda o cardápio.' using errcode = 'insufficient_privilege';
  end if;
  if p_grupos is null or jsonb_typeof(p_grupos) <> 'array' then
    raise exception 'Os complementos vieram num formato que não entendo.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_grupos) > 15 then
    raise exception 'No máximo 15 grupos de complementos por item.' using errcode = 'check_violation';
  end if;

  delete from public.produto_grupos where produto_id = p_produto;
  for g in select value from jsonb_array_elements(p_grupos) loop
    v_og := v_og + 1;
    v_nome := nullif(left(btrim(coalesce(g->>'nome', '')), 60), '');
    if v_nome is null then
      raise exception 'Dê um nome a cada grupo (por exemplo: Tamanho, Borda, Adicionais).'
        using errcode = 'check_violation';
    end if;
    if jsonb_typeof(g->'opcoes') <> 'array' or jsonb_array_length(g->'opcoes') = 0 then
      raise exception 'O grupo "%" está sem opções.', v_nome using errcode = 'check_violation';
    end if;
    if jsonb_array_length(g->'opcoes') > 60 then
      raise exception 'O grupo "%" tem opções demais (máximo 60).', v_nome using errcode = 'check_violation';
    end if;
    v_min := coalesce(nullif(g->>'min', '')::int, 0);
    v_max := coalesce(nullif(g->>'max', '')::int, 1);
    if v_min < 0 or v_max < 1 or v_min > v_max or v_max > 20 then
      raise exception 'No grupo "%", confira o mínimo e o máximo.', v_nome using errcode = 'check_violation';
    end if;
    v_regra := case when g->>'regra' in ('soma', 'maior', 'media') then g->>'regra' else 'soma' end;
    /* Repetindo, o mínimo pode ser atingido com uma opção só ("2x"); sem
       repetir, o grupo não pode pedir mais escolhas do que tem opções. */
    if v_min > jsonb_array_length(g->'opcoes')
       and not (coalesce((g->>'repetir')::boolean, false) and v_regra = 'soma') then
      raise exception 'O grupo "%" pede mais escolhas do que tem opções.', v_nome using errcode = 'check_violation';
    end if;
    insert into public.produto_grupos (id, salao_id, produto_id, nome, min, max, regra, ordem,
                                       conta_gratis, repetir)
    values (coalesce(nullif(g->>'id', '')::uuid, gen_random_uuid()), v_salao, p_produto, v_nome,
            v_min, v_max, v_regra, v_og,
            coalesce((g->>'contaGratis')::boolean, true),
            -- Repetir só faz sentido em grupo que soma e deixa mais de uma.
            coalesce((g->>'repetir')::boolean, false) and v_regra = 'soma' and v_max > 1)
    returning id into v_grupo;
    v_oo := 0;
    for o in select value from jsonb_array_elements(g->'opcoes') loop
      v_oo := v_oo + 1;
      if nullif(btrim(coalesce(o->>'nome', '')), '') is null then
        raise exception 'No grupo "%", uma opção está sem nome.', v_nome using errcode = 'check_violation';
      end if;
      if coalesce(o->>'preco', '0') !~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'No grupo "%", confira o preço de "%".', v_nome, o->>'nome'
          using errcode = 'check_violation';
      end if;
      insert into public.produto_opcoes (id, grupo_id, salao_id, nome, preco, ativo, ordem)
      values (coalesce(nullif(o->>'id', '')::uuid, gen_random_uuid()), v_grupo, v_salao,
              left(btrim(o->>'nome'), 60),
              replace(coalesce(nullif(o->>'preco', ''), '0'), ',', '.')::numeric,
              coalesce((o->>'ativo')::boolean, true), v_oo);
    end loop;
  end loop;
  if p_gratis_total is distinct from -1 then
    if p_gratis_total is not null and p_gratis_total <> 0
       and (p_gratis_total < 1 or p_gratis_total > 50) then
      raise exception 'O limite de itens grátis vai de 1 a 50 (ou vazio, sem limite).'
        using errcode = 'check_violation';
    end if;
    update public.produtos set gratis_total = nullif(p_gratis_total, 0) where id = p_produto;
  end if;
  return public.grupos_do_produto(p_produto);
end $$;

/* As opções escolhidas de um item, cada uma com QUANTAS vezes vale: no grupo
   que repete, as vezes que veio na lista; nos outros, uma (a lista repetida
   num grupo que não repete vale uma vez só, como sempre valeu). */
create or replace function public.opcoes_escolhidas(p_produto uuid, p_todos uuid[])
returns table (id uuid, grupo_id uuid, nome text, preco numeric, ordem smallint, qtd int)
language sql stable set search_path = public as $$
  select o.id, o.grupo_id, o.nome, o.preco, o.ordem,
         case when gg.repetir then count(*)::int else 1 end
    from unnest(p_todos) t(id)
    join public.produto_opcoes o on o.id = t.id
    join public.produto_grupos gg on gg.id = o.grupo_id
   where gg.produto_id = p_produto
   group by o.id, o.grupo_id, o.nome, o.preco, o.ordem, gg.repetir
$$;

create or replace function public.preco_com_opcoes(p_produto uuid, p_base numeric, p_opcoes jsonb)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  g          record;
  v_todos    uuid[];
  v_ids      uuid[];
  v_sel      record;
  v_preco    numeric := coalesce(p_base, 0);
  v_partes   text[] := '{}';
  v_lista    jsonb := '[]'::jsonb;
  v_txt      text;
  v_frac     text;
  v_total    int;
  v_zeros    int := 0;
  v_desconto numeric := 0;
begin
  if p_opcoes is not null and jsonb_typeof(p_opcoes) <> 'array' then
    raise exception 'As opções do item vieram num formato que não entendo.' using errcode = 'check_violation';
  end if;
  begin
    select coalesce(array_agg(x::uuid), '{}') into v_todos
      from jsonb_array_elements_text(coalesce(p_opcoes, '[]'::jsonb)) x;
  exception when others then
    raise exception 'Uma das opções do item não existe mais. Confira o pedido.' using errcode = 'check_violation';
  end;
  if cardinality(v_todos) > 300 then
    raise exception 'Opções demais neste item.' using errcode = 'check_violation';
  end if;
  select coalesce(array_agg(distinct i), '{}') into v_ids from unnest(v_todos) i;

  -- Toda opção escolhida tem de ser deste item e estar ligada.
  if exists (select 1 from unnest(v_ids) i
              where not exists (select 1 from public.produto_opcoes o
                                  join public.produto_grupos gg on gg.id = o.grupo_id
                                 where o.id = i and gg.produto_id = p_produto and o.ativo)) then
    raise exception 'Uma das opções escolhidas não está mais disponível. Confira o pedido.'
      using errcode = 'check_violation';
  end if;

  /* 91: OS GRÁTIS DO ITEM. Contam todas as unidades dos grupos que entram na
     conta (e que somam). As de R$ 0 gastam os grátis primeiro e não podem
     passar do limite; as com preço ocupam o que sobrar, as mais caras antes,
     e o resto é cobrado. */
  select gratis_total into v_total from public.produtos where id = p_produto;
  if v_total is not null then
    select coalesce(sum(e.qtd) filter (where e.preco = 0), 0) into v_zeros
      from public.opcoes_escolhidas(p_produto, v_todos) e
      join public.produto_grupos gg on gg.id = e.grupo_id
     where gg.conta_gratis and gg.regra = 'soma';
    if v_zeros > v_total then
      raise exception 'Neste item são até % itens grátis no total, e foram escolhidos %. Tire %.',
        v_total, v_zeros, v_zeros - v_total
        using errcode = 'check_violation';
    end if;
    select coalesce(sum(u.preco), 0) into v_desconto
      from (select e.preco
              from public.opcoes_escolhidas(p_produto, v_todos) e
              join public.produto_grupos gg on gg.id = e.grupo_id
              cross join generate_series(1, e.qtd)
             where gg.conta_gratis and gg.regra = 'soma' and e.preco > 0
             order by e.preco desc
             limit greatest(v_total - v_zeros, 0)) u;
  end if;

  for g in select * from public.produto_grupos where produto_id = p_produto order by ordem, nome loop
    select coalesce(sum(e.qtd), 0) as n, count(*) as distintas,
           coalesce(sum(e.preco * e.qtd), 0) as soma, coalesce(max(e.preco), 0) as maior,
           coalesce(avg(e.preco), 0) as media,
           string_agg(case when e.qtd > 1 then e.qtd || 'x ' else '' end || e.nome, ', '
                      order by e.ordem, e.nome) as nomes,
           array_agg(case when e.qtd > 1 then e.qtd || 'x ' else '' end || e.nome
                     order by e.ordem, e.nome) as lista
      into v_sel
      from public.opcoes_escolhidas(p_produto, v_todos) e where e.grupo_id = g.id;
    if v_sel.n < g.min then
      raise exception '%', case when g.min = 1 then format('Escolha %s.', lower(g.nome))
                                else format('Em "%s", escolha pelo menos %s.', g.nome, g.min) end
        using errcode = 'check_violation';
    end if;
    if v_sel.n > g.max then
      raise exception 'Em "%", escolha no máximo %.', g.nome, g.max using errcode = 'check_violation';
    end if;
    if v_sel.n = 0 then continue; end if;

    v_preco := v_preco + round(case g.regra when 'maior' then v_sel.maior
                                            when 'media' then v_sel.media
                                            else v_sel.soma end, 2);
    -- Meio a meio: "½ Calabresa, ½ Frango" (um terço, um quarto...).
    if g.regra <> 'soma' and v_sel.distintas > 1 then
      v_frac := case v_sel.distintas when 2 then '½' when 3 then '⅓' when 4 then '¼'
                                     else '1/' || v_sel.distintas end;
      select string_agg(v_frac || ' ' || n, ', ') into v_txt from unnest(v_sel.lista) n;
    else
      v_txt := v_sel.nomes;
    end if;
    v_partes := v_partes || (g.nome || ': ' || v_txt);
    v_lista := v_lista || jsonb_build_object('grupo', g.nome, 'opcoes', to_jsonb(v_sel.lista));
  end loop;

  return jsonb_build_object('preco', round(v_preco - v_desconto, 2),
                            'texto', array_to_string(v_partes, ' · '),
                            'opcoes', v_lista);
end $$;

revoke all on function public.grupos_do_produto(uuid) from public, anon, authenticated;
revoke all on function public.salvar_opcoes_do_produto(uuid, jsonb, int) from public, anon;
grant execute on function public.salvar_opcoes_do_produto(uuid, jsonb, int) to authenticated;
revoke all on function public.opcoes_escolhidas(uuid, uuid[]) from public, anon, authenticated;
revoke all on function public.preco_com_opcoes(uuid, numeric, jsonb) from public, anon, authenticated;

-- ###########################################################################
-- ## 92_detalhe_dos_gratis.sql
-- ###########################################################################

-- ===========================================================================
-- 92_detalhe_dos_gratis.sql — o que saiu grátis e o que foi cobrado, em cada
-- pedido: no cartão do pedido, na notinha e no relatório
--
-- O dono, olhando um açaí de 500 ml com 7 adicionais no painel: "Tem que estar
-- especificado para o atendente o que é grátis e o que é pago, sair até na
-- notinha, tudo certinho detalhado, para não dar erro e para puxar no
-- relatório depois." O 91 cobrava certo (5 grátis, 2 a R$ 2), mas o pedido só
-- guardava o nome e o preço final: ninguém via QUAIS saíram de graça.
--   · preco_com_opcoes: cada escolha vem com a quantidade, o preço da unidade,
--     quantas saíram de graça e quanto foi cobrado. O pedido já grava essa
--     lista (pedido_itens.opcoes) em todos os caminhos — link, balcão, mesa e
--     garçom — então nenhuma função de pedido precisou mudar;
--   · pedidos_da_loja: o painel recebe a lista, para o cartão e a notinha;
--   · relatorio_adicionais: quantos de cada adicional saíram no período,
--     quantos grátis, quantos cobrados e quanto entrou.
-- Pedido feito antes deste arquivo não tem o detalhe: o painel mostra como
-- mostrava, só com os nomes.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

create or replace function public.preco_com_opcoes(p_produto uuid, p_base numeric, p_opcoes jsonb)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  g          record;
  v_todos    uuid[];
  v_ids      uuid[];
  v_sel      record;
  v_preco    numeric := coalesce(p_base, 0);
  v_partes   text[] := '{}';
  v_lista    jsonb := '[]'::jsonb;
  v_txt      text;
  v_frac     text;
  v_total    int;
  v_zeros    int := 0;
  v_desconto numeric := 0;
  v_livres   jsonb := '{}'::jsonb;   -- 92: quantas unidades de cada opção saíram de graça
  v_det      jsonb;
begin
  if p_opcoes is not null and jsonb_typeof(p_opcoes) <> 'array' then
    raise exception 'As opções do item vieram num formato que não entendo.' using errcode = 'check_violation';
  end if;
  begin
    select coalesce(array_agg(x::uuid), '{}') into v_todos
      from jsonb_array_elements_text(coalesce(p_opcoes, '[]'::jsonb)) x;
  exception when others then
    raise exception 'Uma das opções do item não existe mais. Confira o pedido.' using errcode = 'check_violation';
  end;
  if cardinality(v_todos) > 300 then
    raise exception 'Opções demais neste item.' using errcode = 'check_violation';
  end if;
  select coalesce(array_agg(distinct i), '{}') into v_ids from unnest(v_todos) i;

  -- Toda opção escolhida tem de ser deste item e estar ligada.
  if exists (select 1 from unnest(v_ids) i
              where not exists (select 1 from public.produto_opcoes o
                                  join public.produto_grupos gg on gg.id = o.grupo_id
                                 where o.id = i and gg.produto_id = p_produto and o.ativo)) then
    raise exception 'Uma das opções escolhidas não está mais disponível. Confira o pedido.'
      using errcode = 'check_violation';
  end if;

  /* 91: OS GRÁTIS DO ITEM. Contam todas as unidades dos grupos que entram na
     conta (e que somam). As de R$ 0 gastam os grátis primeiro e não podem
     passar do limite; as com preço ocupam o que sobrar, as mais caras antes,
     e o resto é cobrado. */
  select gratis_total into v_total from public.produtos where id = p_produto;
  if v_total is not null then
    select coalesce(sum(e.qtd) filter (where e.preco = 0), 0) into v_zeros
      from public.opcoes_escolhidas(p_produto, v_todos) e
      join public.produto_grupos gg on gg.id = e.grupo_id
     where gg.conta_gratis and gg.regra = 'soma';
    if v_zeros > v_total then
      raise exception 'Neste item são até % itens grátis no total, e foram escolhidos %. Tire %.',
        v_total, v_zeros, v_zeros - v_total
        using errcode = 'check_violation';
    end if;
    select coalesce(sum(u.preco), 0) into v_desconto
      from (select e.preco
              from public.opcoes_escolhidas(p_produto, v_todos) e
              join public.produto_grupos gg on gg.id = e.grupo_id
              cross join generate_series(1, e.qtd)
             where gg.conta_gratis and gg.regra = 'soma' and e.preco > 0
             order by e.preco desc
             limit greatest(v_total - v_zeros, 0)) u;
    /* 92: QUAIS saíram de graça, para o cartão do pedido, a notinha e o
       relatório. A mesma ordem da conta: as de R$ 0 primeiro, depois as mais
       caras; empatou o preço, vale a ordem do cardápio (o grupo, depois a
       opção). As N primeiras unidades são as grátis. */
    select coalesce(jsonb_object_agg(x.id, x.livres), '{}'::jsonb) into v_livres
      from (select r.id, count(*) filter (where r.n <= v_total) as livres
              from (select e.id, row_number() over (order by (e.preco = 0) desc, e.preco desc,
                                                            gg.ordem, e.ordem, e.nome) as n
                      from public.opcoes_escolhidas(p_produto, v_todos) e
                      join public.produto_grupos gg on gg.id = e.grupo_id
                      cross join generate_series(1, e.qtd)
                     where gg.conta_gratis and gg.regra = 'soma') r
             group by r.id) x;
  end if;

  for g in select * from public.produto_grupos where produto_id = p_produto order by ordem, nome loop
    select coalesce(sum(e.qtd), 0) as n, count(*) as distintas,
           coalesce(sum(e.preco * e.qtd), 0) as soma, coalesce(max(e.preco), 0) as maior,
           coalesce(avg(e.preco), 0) as media,
           string_agg(case when e.qtd > 1 then e.qtd || 'x ' else '' end || e.nome, ', '
                      order by e.ordem, e.nome) as nomes,
           array_agg(case when e.qtd > 1 then e.qtd || 'x ' else '' end || e.nome
                     order by e.ordem, e.nome) as lista
      into v_sel
      from public.opcoes_escolhidas(p_produto, v_todos) e where e.grupo_id = g.id;
    if v_sel.n < g.min then
      raise exception '%', case when g.min = 1 then format('Escolha %s.', lower(g.nome))
                                else format('Em "%s", escolha pelo menos %s.', g.nome, g.min) end
        using errcode = 'check_violation';
    end if;
    if v_sel.n > g.max then
      raise exception 'Em "%", escolha no máximo %.', g.nome, g.max using errcode = 'check_violation';
    end if;
    if v_sel.n = 0 then continue; end if;

    v_preco := v_preco + round(case g.regra when 'maior' then v_sel.maior
                                            when 'media' then v_sel.media
                                            else v_sel.soma end, 2);
    -- Meio a meio: "½ Calabresa, ½ Frango" (um terço, um quarto...).
    if g.regra <> 'soma' and v_sel.distintas > 1 then
      v_frac := case v_sel.distintas when 2 then '½' when 3 then '⅓' when 4 then '¼'
                                     else '1/' || v_sel.distintas end;
      select string_agg(v_frac || ' ' || n, ', ') into v_txt from unnest(v_sel.lista) n;
    else
      v_txt := v_sel.nomes;
    end if;
    v_partes := v_partes || (g.nome || ': ' || v_txt);
    /* 92: cada escolha com a quantidade, o preço da unidade, quantas saíram
       de graça e quanto foi cobrado. O pedido grava esta lista (pedido_itens.
       opcoes) em qualquer caminho: link, balcão, mesa e garçom. No meio a
       meio o preço é da regra do grupo, e não da opção: sem "cobrado". */
    select jsonb_agg(jsonb_build_object(
             'nome', e.nome, 'qtd', e.qtd, 'preco', e.preco,
             'gratis', coalesce((v_livres ->> e.id::text)::int, 0),
             'cobrado', case when g.regra = 'soma'
                             then e.preco * (e.qtd - coalesce((v_livres ->> e.id::text)::int, 0)) end)
           order by e.ordem, e.nome)
      into v_det
      from public.opcoes_escolhidas(p_produto, v_todos) e where e.grupo_id = g.id;
    v_lista := v_lista || jsonb_build_object('grupo', g.nome, 'opcoes', to_jsonb(v_sel.lista),
      'itens', v_det,
      'gratisDoItem', case when v_total is not null and g.conta_gratis and g.regra = 'soma' then v_total end);
  end loop;

  return jsonb_build_object('preco', round(v_preco - v_desconto, 2),
                            'texto', array_to_string(v_partes, ' · '),
                            'opcoes', v_lista,
                            'base', coalesce(p_base, 0),
                            'gratis', case when v_total is not null
                                           then jsonb_build_object('total', v_total, 'desconto', v_desconto) end);
end $$;

create or replace function public.pedidos_da_loja(p_salao uuid, p_horas int default 24)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', p.id, 'numero', p.numero, 'status', p.status,
             'nome', p.nome, 'telefone', p.telefone, 'entrega', p.tipo_entrega,
             'endereco', p.endereco, 'bairro', p.bairro,
             'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
             'desconto', p.desconto, 'cupom', p.cupom_codigo, 'vendaErro', p.venda_erro,
             'origem', p.origem, 'mesa', p.mesa, 'entregador', p.entregador,
             'garcom', p.garcom_nome, 'conta', p.conta_id,
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'pagoOnline', p.pago_online, 'pagoEm', p.pago_em,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'minutos', public.minutos_na_cozinha(p.status, p.aceito_em),
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'id', i.id, 'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'garcom', i.garcom_nome, 'observacao', i.observacao,
                         -- 92: o que foi escolhido, com o que saiu grátis e o que foi cobrado.
                         'opcoes', i.opcoes,
                         'tempo', i.tempo_preparo, 'pronto', i.pronto_em is not null,
                         'atrasado', public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))
                         order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       -- (81) O Pix online que ainda não caiu não é pedido para a cozinha.
       and p.status <> 'aguardando_pagamento'
       and not (p.pago_online and p.pago_em is null)
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;

/* Os adicionais do período: cada opção, quantas vezes saiu, quantas grátis,
   quantas cobradas e quanto entrou. Conta pela data da venda (o pedido
   entregue), como o faturamento e a "Loja pelo link" do Relatórios. */
create or replace function public.relatorio_adicionais(p_salao uuid, p_de date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_fuso text; v_ini timestamptz; v_fim timestamptz;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  if p_de is null or p_ate is null or p_ate < p_de then
    raise exception 'Confira as datas do período.' using errcode = 'check_violation';
  end if;
  select coalesce(s.fuso, 'America/Sao_Paulo') into v_fuso from public.saloes s where s.id = p_salao;
  v_ini := (p_de::timestamp) at time zone v_fuso;
  v_fim := ((p_ate + 1)::timestamp) at time zone v_fuso;
  return coalesce((
    select jsonb_agg(jsonb_build_object('grupo', x.grupo, 'nome', x.nome, 'qtd', x.qtd,
                                        'gratis', x.gratis, 'cobrados', x.qtd - x.gratis, 'valor', x.valor)
                     order by x.qtd desc, x.grupo, x.nome)
      from (select g ->> 'grupo' as grupo, it ->> 'nome' as nome,
                   sum((it ->> 'qtd')::int * i.quantidade) as qtd,
                   sum(coalesce((it ->> 'gratis')::int, 0) * i.quantidade) as gratis,
                   sum(coalesce((it ->> 'cobrado')::numeric, 0) * i.quantidade) as valor
              from public.pedidos p
              join public.pedido_itens i on i.pedido_id = p.id
              cross join lateral jsonb_array_elements(
                case when jsonb_typeof(i.opcoes) = 'array' then i.opcoes else '[]'::jsonb end) g
              cross join lateral jsonb_array_elements(
                case when jsonb_typeof(g -> 'itens') = 'array' then g -> 'itens' else '[]'::jsonb end) it
             where p.salao_id = p_salao and p.status = 'entregue'
               and p.entregue_em >= v_ini and p.entregue_em < v_fim
             group by 1, 2) x
  ), '[]'::jsonb);
end $$;

revoke all on function public.preco_com_opcoes(uuid, numeric, jsonb) from public, anon, authenticated;
revoke all on function public.relatorio_adicionais(uuid, date, date) from public, anon;
grant execute on function public.relatorio_adicionais(uuid, date, date) to authenticated;

-- ###########################################################################
-- ## 93_cancelamento.sql
-- ###########################################################################

-- ===========================================================================
-- 93_cancelamento.sql — cancelar pedido com regra: motivo, senha do gerente
-- e registro de quem cancelou
--
-- O dono: "normalmente os estabelecimentos não têm o botão cancelar pedido?
-- A lanchonete perde com isso, correto?". O botão existe em todo sistema de
-- pedidos (o cliente desistiu, acabou o item, trote). Quem perde é a casa
-- quando ele é mal usado: o cliente paga em dinheiro, leva o lanche, e o
-- pedido é cancelado no painel. Até aqui qualquer um da equipe cancelava em
-- qualquer etapa, sem motivo e sem ficar registrado quem foi.
--   · motivo obrigatório (vai para o cliente e para o relatório);
--   · pedido ainda não aceito: qualquer um da equipe cancela (é recusar);
--   · pedido já aceito (na cozinha, pronto, saiu): só o dono ou quem
--     administra, ou quem atende digitando a SENHA DO GERENTE. Cada dono ou
--     administrador cria a sua; o pedido guarda de quem era a senha usada;
--   · 5 senhas erradas em 15 minutos travam a pessoa por 15 minutos;
--   · o pedido guarda quem cancelou, quem autorizou e em que etapa estava;
--   · cancelado depois do aceite, o dono e quem administra recebem um aviso
--     no celular (o aviso do aparelho, o mesmo do pedido novo);
--   · Pix online já pago: a resposta avisa que o dinheiro precisa ser
--     devolvido no Mercado Pago;
--   · relatorio_cancelamentos: quantos, quanto, por motivo, por pessoa.
-- O cliente continua podendo cancelar pelo link só antes do aceite.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

-- ── O pedido guarda quem cancelou, quem autorizou e em que etapa estava ────
alter table public.pedidos add column if not exists cancelado_perfil uuid
  references public.perfis(id) on delete set null;
alter table public.pedidos add column if not exists cancelado_autorizou uuid
  references public.perfis(id) on delete set null;
alter table public.pedidos add column if not exists cancelado_etapa text;

-- ── A senha do gerente: uma por pessoa (dono ou administrador) e por casa ──
-- Guardada com sal e sha256, nunca o número. Nenhuma policy: só as funções
-- daqui leem e gravam; a tabela não é alcançável pelo navegador.
create table if not exists public.senhas_gerente (
  salao_id  uuid not null references public.saloes(id) on delete cascade,
  perfil_id uuid not null references public.perfis(id) on delete cascade,
  sal       text not null,
  hash      text not null,
  criada_em timestamptz not null default now(),
  primary key (salao_id, perfil_id)
);
alter table public.senhas_gerente enable row level security;
revoke all on public.senhas_gerente from public, anon, authenticated;

create table if not exists public.senha_gerente_tentativas (
  id        bigserial primary key,
  salao_id  uuid not null references public.saloes(id) on delete cascade,
  perfil_id uuid,
  acertou   boolean not null,
  em        timestamptz not null default now()
);
create index if not exists senha_gerente_tentativas_quem on public.senha_gerente_tentativas (perfil_id, em);
alter table public.senha_gerente_tentativas enable row level security;
revoke all on public.senha_gerente_tentativas from public, anon, authenticated;

create or replace function public.hash_senha_gerente(p_sal text, p_senha text)
returns text language sql immutable set search_path = public as $$
  select encode(sha256(convert_to(p_sal || ':' || p_senha, 'UTF8')), 'hex')
$$;
revoke all on function public.hash_senha_gerente(text, text) from public, anon, authenticated;

/* Criar, trocar ou tirar (vazio) a MINHA senha de gerente nesta casa. Só
   quem administra tem senha de gerente. De 4 a 8 números, e nada de "1111"
   nem "1234": é a primeira que alguém tenta. */
create or replace function public.definir_senha_gerente(p_salao uuid, p_senha text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_senha text := btrim(coalesce(p_senha, '')); v_sal text;
begin
  if auth.uid() is null or not public.e_gestor(p_salao) then
    raise exception 'Só o dono ou quem administra tem senha de gerente.'
      using errcode = 'insufficient_privilege';
  end if;
  if v_senha = '' then
    delete from public.senhas_gerente where salao_id = p_salao and perfil_id = auth.uid();
    return jsonb_build_object('ok', true, 'tem', false);
  end if;
  if v_senha !~ '^[0-9]{4,8}$' then
    raise exception 'A senha do gerente tem de 4 a 8 números.' using errcode = 'check_violation';
  end if;
  if v_senha ~ '^(.)\1+$' or strpos('0123456789012345678909876543210', v_senha) > 0 then
    raise exception 'Escolha uma senha menos óbvia (nada de 1111 ou 1234).' using errcode = 'check_violation';
  end if;
  v_sal := gen_random_uuid()::text;
  insert into public.senhas_gerente (salao_id, perfil_id, sal, hash)
  values (p_salao, auth.uid(), v_sal, public.hash_senha_gerente(v_sal, v_senha))
  on conflict (salao_id, perfil_id) do update
     set sal = excluded.sal, hash = excluded.hash, criada_em = now();
  return jsonb_build_object('ok', true, 'tem', true);
end $$;
revoke all on function public.definir_senha_gerente(uuid, text) from public, anon;
grant execute on function public.definir_senha_gerente(uuid, text) to authenticated;

-- Para a tela: eu tenho senha? alguém da gestão tem? (nada além de sim/não)
create or replace function public.senha_gerente_status(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  return jsonb_build_object(
    'minha', exists (select 1 from public.senhas_gerente s
                      where s.salao_id = p_salao and s.perfil_id = auth.uid()),
    'alguma', exists (select 1 from public.senhas_gerente s
                        join public.vinculos v on v.perfil_id = s.perfil_id and v.salao_id = s.salao_id
                       where s.salao_id = p_salao and v.status = 'ativo' and v.papel in ('dono', 'admin')));
end $$;
revoke all on function public.senha_gerente_status(uuid) from public, anon;
grant execute on function public.senha_gerente_status(uuid) to authenticated;

/* Confere a senha: devolve de quem ela é (só dono ou administrador ATIVO na
   casa; quem saiu da equipe perde a senha junto). Anota cada tentativa e
   trava depois de 5 erradas em 15 minutos. Não levanta erro na senha errada:
   o erro desfaria a anotação da tentativa, e a trava nunca chegaria. */
create or replace function public.conferir_senha_gerente(p_salao uuid, p_senha text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_erros int; v_dono uuid;
begin
  select count(*) into v_erros from public.senha_gerente_tentativas t
   where t.perfil_id = auth.uid() and t.salao_id = p_salao and not t.acertou
     and t.em > now() - interval '15 minutes'
     and t.em > coalesce((select max(t2.em) from public.senha_gerente_tentativas t2
                           where t2.perfil_id = auth.uid() and t2.salao_id = p_salao and t2.acertou),
                         '-infinity'::timestamptz);
  if v_erros >= 5 then
    return jsonb_build_object('perfil', null, 'travado', true, 'restam', 0);
  end if;
  select s.perfil_id into v_dono
    from public.senhas_gerente s
    join public.vinculos v on v.perfil_id = s.perfil_id and v.salao_id = s.salao_id
   where s.salao_id = p_salao and v.status = 'ativo' and v.papel in ('dono', 'admin')
     and s.hash = public.hash_senha_gerente(s.sal, btrim(coalesce(p_senha, '')))
   limit 1;
  insert into public.senha_gerente_tentativas (salao_id, perfil_id, acertou)
  values (p_salao, auth.uid(), v_dono is not null);
  return jsonb_build_object('perfil', v_dono, 'travado', v_dono is null and v_erros + 1 >= 5,
                            'restam', case when v_dono is null then greatest(0, 4 - v_erros) end);
end $$;
revoke all on function public.conferir_senha_gerente(uuid, text) from public, anon, authenticated;

-- ── O andamento do pedido, com a regra do cancelamento ─────────────────────
/* A versão do 37, mais: motivo obrigatório para cancelar, a senha do gerente
   depois do aceite, quem cancelou e quem autorizou, o aviso no celular da
   gestão e o lembrete do Pix online. A de três argumentos sai: duas com o
   mesmo nome deixam o PostgREST sem saber qual chamar. */
drop function if exists public.mudar_status_pedido(uuid, text, text);
create or replace function public.mudar_status_pedido(
  p_pedido uuid, p_status text, p_motivo text default null, p_senha text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v    public.pedidos;
  c    jsonb;
  pode text[];
  v_motivo text;
  v_autorizou uuid;
  v_conf jsonb;
  v_quem text;
  v_aut text;
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  pode := case v.status
    when 'recebido'   then array['em_preparo', 'cancelado']
    when 'em_preparo' then array[case v.tipo_entrega when 'entrega' then 'saiu' else 'pronto' end,
                                 'entregue', 'cancelado']
    when 'saiu'       then array['entregue', 'cancelado']
    when 'pronto'     then array['entregue', 'cancelado']
    else array[]::text[] end;
  if not (p_status = any(pode)) then
    raise exception 'Este pedido está "%" e não pode ir para "%".', v.status, p_status
      using errcode = 'check_violation';
  end if;

  if p_status = 'cancelado' then
    v_motivo := nullif(left(btrim(coalesce(p_motivo, '')), 200), '');
    if v_motivo is null or length(v_motivo) < 3 then
      raise exception 'Escreva o motivo do cancelamento.' using errcode = 'check_violation';
    end if;
    -- Já aceito: a cozinha começou. Só a gestão, ou a senha do gerente.
    if v.status <> 'recebido' then
      if public.e_gestor(v.salao_id) then
        v_autorizou := auth.uid();
      else
        if nullif(btrim(coalesce(p_senha, '')), '') is null then
          return jsonb_build_object('ok', false, 'precisa', 'senha');
        end if;
        v_conf := public.conferir_senha_gerente(v.salao_id, p_senha);
        if v_conf ->> 'perfil' is null then
          return jsonb_build_object('ok', false, 'erro', 'senha',
            'travado', (v_conf ->> 'travado')::boolean, 'restam', (v_conf ->> 'restam')::int);
        end if;
        v_autorizou := (v_conf ->> 'perfil')::uuid;
      end if;
    end if;
  end if;

  update public.pedidos set
    status       = p_status,
    aceito_em    = case when p_status = 'em_preparo' then now() else aceito_em end,
    saiu_em      = case when p_status = 'saiu' then now() else saiu_em end,
    pronto_em    = case when p_status = 'pronto' then now() else pronto_em end,
    entregue_em  = case when p_status = 'entregue' then now() else entregue_em end,
    cancelado_em = case when p_status = 'cancelado' then now() else cancelado_em end,
    cancelado_por = case when p_status = 'cancelado' then 'casa' else cancelado_por end,
    cancelado_perfil = case when p_status = 'cancelado' then auth.uid() else cancelado_perfil end,
    cancelado_autorizou = case when p_status = 'cancelado' then v_autorizou else cancelado_autorizou end,
    cancelado_etapa = case when p_status = 'cancelado' then v.status else cancelado_etapa end,
    motivo       = case when p_status = 'cancelado' then v_motivo else motivo end
   where id = v.id;

  -- O que ficou pendente na fila e perdeu o sentido sai antes da nova.
  update public.notificacoes set status = 'cancelado', motivo = 'o pedido mudou de etapa'
   where pedido_id = v.id and status = 'pendente';

  c := public.cfg_pedidos(v.salao_id);
  if (c->>'avisarCliente')::boolean then
    perform public.enfileirar_pedido(v.id, case p_status
        when 'em_preparo' then 'pedido_confirmado'
        when 'saiu'       then 'pedido_a_caminho'
        when 'pronto'     then 'pedido_pronto'
        when 'cancelado'  then 'pedido_cancelado' end, v.telefone)
      where p_status <> 'entregue';
  end if;

  /* Cancelado depois do aceite: o dono e quem administra ficam sabendo no
     celular, menos quem cancelou (ele já sabe). */
  if p_status = 'cancelado' and v.status <> 'recebido' then
    select nullif(btrim(nome), '') into v_quem from public.perfis where id = auth.uid();
    if v_autorizou is distinct from auth.uid() then
      select nullif(btrim(nome), '') into v_aut from public.perfis where id = v_autorizou;
    end if;
    perform public.push_avisar(v.salao_id,
      array(select x.perfil_id from public.vinculos x
             where x.salao_id = v.salao_id and x.status = 'ativo' and x.papel in ('dono', 'admin')
               and x.perfil_id is distinct from auth.uid()),
      'Pedido cancelado',
      '#' || v.numero || ' · R$ ' || replace(to_char(coalesce(v.total, 0), 'FM999990.00'), '.', ',')
        || ' · por ' || coalesce(v_quem, 'alguém da equipe')
        || case when v_aut is not null then ' (senha de ' || v_aut || ')' else '' end
        || ' · ' || v_motivo,
      './app.html#pedidos',
      'cancelado:' || v.id);
  end if;

  return jsonb_build_object('ok', true, 'status', p_status,
    'devolverPix', p_status = 'cancelado' and coalesce(v.pago_online, false) and v.pago_em is not null);
end $$;
revoke all on function public.mudar_status_pedido(uuid, text, text, text) from public, anon;
grant execute on function public.mudar_status_pedido(uuid, text, text, text) to authenticated;

-- ── O painel: quem cancelou, quem autorizou, em que etapa ──────────────────
create or replace function public.pedidos_da_loja(p_salao uuid, p_horas int default 24)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', p.id, 'numero', p.numero, 'status', p.status,
             'nome', p.nome, 'telefone', p.telefone, 'entrega', p.tipo_entrega,
             'endereco', p.endereco, 'bairro', p.bairro,
             'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
             'desconto', p.desconto, 'cupom', p.cupom_codigo, 'vendaErro', p.venda_erro,
             'origem', p.origem, 'mesa', p.mesa, 'entregador', p.entregador,
             'garcom', p.garcom_nome, 'conta', p.conta_id,
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'pagoOnline', p.pago_online, 'pagoEm', p.pago_em,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             -- 93: quem cancelou, quem autorizou (a senha de quem) e em que etapa.
             'canceladoPorNome', (select nullif(btrim(x.nome), '') from public.perfis x where x.id = p.cancelado_perfil),
             'autorizadoPorNome', case when p.cancelado_autorizou is distinct from p.cancelado_perfil
               then (select nullif(btrim(x.nome), '') from public.perfis x where x.id = p.cancelado_autorizou) end,
             'canceladoEtapa', p.cancelado_etapa,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'minutos', public.minutos_na_cozinha(p.status, p.aceito_em),
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'id', i.id, 'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'garcom', i.garcom_nome, 'observacao', i.observacao,
                         -- 92: o que foi escolhido, com o que saiu grátis e o que foi cobrado.
                         'opcoes', i.opcoes,
                         'tempo', i.tempo_preparo, 'pronto', i.pronto_em is not null,
                         'atrasado', public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))
                         order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       -- (81) O Pix online que ainda não caiu não é pedido para a cozinha.
       and p.status <> 'aguardando_pagamento'
       and not (p.pago_online and p.pago_em is null)
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;

-- ── O relatório dos cancelamentos ──────────────────────────────────────────
/* Pelo dia do cancelamento, no fuso da casa. O motivo agrupa pelo que vem
   antes dos dois-pontos ("Acabou um item: massa" conta em "Acabou um item").
   Só a gestão vê. */
create or replace function public.relatorio_cancelamentos(p_salao uuid, p_de date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_fuso text; v_ini timestamptz; v_fim timestamptz;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  if p_de is null or p_ate is null or p_ate < p_de then
    raise exception 'Confira as datas do período.' using errcode = 'check_violation';
  end if;
  select coalesce(s.fuso, 'America/Sao_Paulo') into v_fuso from public.saloes s where s.id = p_salao;
  v_ini := (p_de::timestamp) at time zone v_fuso;
  v_fim := ((p_ate + 1)::timestamp) at time zone v_fuso;
  return (
    with c as (
      select p.*,
             case when p.cancelado_por = 'cliente' then 'O cliente, pelo link'
                  else coalesce((select nullif(btrim(x.nome), '') from public.perfis x where x.id = p.cancelado_perfil),
                                'Equipe (sem registro)') end as quem,
             (select nullif(btrim(x.nome), '') from public.perfis x
               where x.id = p.cancelado_autorizou and p.cancelado_autorizou is distinct from p.cancelado_perfil) as autorizou,
             case when p.cancelado_por = 'cliente' then 'O cliente cancelou pelo link'
                  else coalesce(nullif(btrim(split_part(coalesce(p.motivo, ''), ':', 1)), ''), 'Sem motivo') end as grupo,
             coalesce(p.cancelado_etapa, 'recebido') <> 'recebido' as depois
        from public.pedidos p
       where p.salao_id = p_salao and p.status = 'cancelado'
         and p.cancelado_em >= v_ini and p.cancelado_em < v_fim
    )
    select jsonb_build_object(
      'qtd', (select count(*) from c),
      'valor', (select coalesce(sum(total), 0) from c),
      'depoisDoAceite', (select count(*) from c where depois),
      'valorDepoisDoAceite', (select coalesce(sum(total), 0) from c where depois),
      'peloCliente', (select count(*) from c where cancelado_por = 'cliente'),
      'pixDevolver', (select count(*) from c where coalesce(pago_online, false) and pago_em is not null),
      'porMotivo', coalesce((select jsonb_agg(jsonb_build_object('motivo', grupo, 'qtd', n, 'valor', v) order by n desc, lower(grupo))
                               from (select grupo, count(*) n, sum(total) v from c group by grupo) m), '[]'::jsonb),
      'porPessoa', coalesce((select jsonb_agg(jsonb_build_object('nome', quem, 'qtd', n, 'depois', d, 'valor', v)
                                              order by n desc, lower(quem))
                               from (select quem, count(*) n, count(*) filter (where depois) d, sum(total) v
                                       from c group by quem) m), '[]'::jsonb),
      'lista', coalesce((select jsonb_agg(jsonb_build_object(
                           'numero', numero, 'quando', cancelado_em, 'cliente', nome, 'total', total,
                           'motivo', motivo, 'etapa', coalesce(cancelado_etapa, 'recebido'),
                           'quem', quem, 'autorizou', autorizou,
                           'pixDevolver', coalesce(pago_online, false) and pago_em is not null)
                           order by cancelado_em desc)
                           from (select * from c order by cancelado_em desc limit 50) l), '[]'::jsonb))
  );
end $$;
revoke all on function public.relatorio_cancelamentos(uuid, date, date) from public, anon;
grant execute on function public.relatorio_cancelamentos(uuid, date, date) to authenticated;

-- ###########################################################################
-- ## 94_detalhe_para_o_cliente.sql
-- ###########################################################################

-- ===========================================================================
-- 94_detalhe_para_o_cliente.sql — o cliente vê o que saiu grátis e o que
-- pagou a mais, como o atendente
--
-- O dono, com o print do acompanhamento do pedido no celular do cliente:
-- "Pro cliente não está aparecendo o que ele está pagando a mais dos
-- adicionais, organizar que nem pro atendente." O 92 já grava em cada item do
-- pedido a lista das escolhas com o grátis e o cobrado (pedido_itens.opcoes);
-- o painel recebe pelo pedidos_da_loja. Faltava o meu_pedido (a página de
-- acompanhar do cliente, pelo token do pedido) devolver a mesma lista.
--
-- Nada além disso muda: a mesma função do 81, com a lista no item. Ela não
-- leva nenhum dado de outra pessoa: são as escolhas do próprio pedido.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

create or replace function public.meu_pedido(p_token uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'numero', p.numero, 'status', p.status, 'criado_em', p.criado_em,
    'entrega', p.tipo_entrega, 'bairro', p.bairro,
    'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
    'desconto', p.desconto, 'cupom', p.cupom_codigo, 'mesa', p.mesa,
    'fidelidade', case when coalesce((public.cfg_pedidos(s.id)->'fidelidade'->>'ligado')::boolean, false)
                        and coalesce(p.telefone, '') <> '' then (
      select jsonb_build_object(
               'pedidos', (f->>'pedidos')::int, 'desconto', (f->>'desconto')::numeric,
               'faltam', (f->>'pedidos')::int - (x.entregues % (f->>'pedidos')::int),
               'temDesconto', x.entregues / (f->>'pedidos')::int > x.resgates)
        from (select public.cfg_pedidos(s.id)->'fidelidade' as f) ff,
             lateral (select count(*) filter (where q.status = 'entregue') as entregues,
                             count(*) filter (where q.cupom_codigo = 'FIDELIDADE' and q.status <> 'cancelado') as resgates
                        from public.pedidos q where q.salao_id = s.id and q.telefone = p.telefone) x) end,
    'pagamento', p.pagamento, 'troco', p.troco_para, 'motivo', p.motivo,
    'pixOnline', p.pago_online, 'pagoEm', p.pago_em, 'pixExpiraEm', p.pix_expira_em,
    'cancelado_por', p.cancelado_por,
    'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                'observacao', i.observacao,
                -- 94: o que saiu grátis e o que foi cobrado (92), para o cliente também.
                'opcoes', i.opcoes) order by i.ordem), '[]'::jsonb)
                from public.pedido_itens i where i.pedido_id = p.id),
    'casa', s.nome, 'slug', s.slug, 'whatsapp', coalesce(s.whatsapp, s.telefone),
    'tempo', public.cfg_pedidos(s.id)->>'tempo')
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.token = p_token
$$;
revoke all on function public.meu_pedido(uuid) from public;
grant execute on function public.meu_pedido(uuid) to anon, authenticated;

-- ###########################################################################
-- ## 95_relatorio_pedido_a_pedido.sql
-- ###########################################################################

-- ===========================================================================
-- 95_relatorio_pedido_a_pedido.sql — o relatório pedido a pedido, e o resumo
-- de cada cliente
--
-- O dono: "No relatório precisamos conseguir filtrar e exportar como eu
-- quiser, em PDF ou planilha. Clientes eu também consigo exportar?"
--
-- O Relatórios só tinha somas (o `relatorio()`, o `relatorio_vendas()`...):
-- não dava para filtrar "só as entregas pagas no Pix do bairro Centro" nem
-- tirar a lista para a contabilidade. Duas funções, só de leitura:
--
--   · pedidos_do_periodo(salão, de, até): cada pedido do período, pelo dia
--     em que foi FEITO, no fuso da casa, com os itens. O painel filtra e
--     exporta (PDF, Excel, CSV) a partir desta lista. Só dono e quem
--     administra: é o faturamento da casa, pedido a pedido.
--
--   · resumo_dos_clientes(salão): para cada ficha de Clientes, quantos
--     pedidos fez, o primeiro, o último e quanto gastou (só os entregues).
--     O pedido chega pelo WhatsApp, e é por ele que se liga à ficha, como o
--     Novo pedido já faz (87). O "gastou" só vai para a gestão.
--
-- Nenhuma tabela muda. Pode rodar mais de uma vez.
-- ===========================================================================

create or replace function public.pedidos_do_periodo(p_salao uuid, p_de date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso text;
  v_ini  timestamptz;
  v_fim  timestamptz;
  v_lim  constant int := 20000;   -- um ano de uma casa grande cabe; mais que isso, o período é grande demais
  v_n    int;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  if p_de is null or p_ate is null or p_ate < p_de then
    raise exception 'Confira as datas do período.' using errcode = 'check_violation';
  end if;
  if p_ate - p_de > 400 then
    raise exception 'Escolha um período de até 13 meses.' using errcode = 'check_violation';
  end if;
  select coalesce(s.fuso, 'America/Sao_Paulo') into v_fuso from public.saloes s where s.id = p_salao;
  v_ini := (p_de::timestamp) at time zone v_fuso;
  v_fim := ((p_ate + 1)::timestamp) at time zone v_fuso;

  -- Os mesmos de fora da cozinha: o Pix online que ainda não caiu não é pedido.
  select count(*) into v_n
    from public.pedidos p
   where p.salao_id = p_salao and p.criado_em >= v_ini and p.criado_em < v_fim
     and p.status <> 'aguardando_pagamento'
     and not (coalesce(p.pago_online, false) and p.pago_em is null);

  return jsonb_build_object(
    'total', v_n, 'limite', v_lim, 'fuso', v_fuso,
    'lista', coalesce((
      select jsonb_agg(x.j order by x.criado_em)
        from (
          select p.criado_em, jsonb_build_object(
                   'id', p.id, 'numero', p.numero, 'status', p.status,
                   'criado_em', p.criado_em, 'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
                   'entrega', p.tipo_entrega, 'origem', p.origem, 'mesa', p.mesa,
                   'nome', p.nome, 'telefone', p.telefone, 'bairro', p.bairro,
                   'pagamento', p.pagamento, 'pagoOnline', coalesce(p.pago_online, false),
                   'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'desconto', p.desconto,
                   'cupom', p.cupom_codigo, 'total', p.total,
                   'entregador', p.entregador, 'garcom', p.garcom_nome,
                   'motivo', case when p.status = 'cancelado' then p.motivo end,
                   -- Quem cancelou, pelo nome (o 93 guarda a pessoa em cancelado_perfil).
                   'canceladoPor', case when p.status <> 'cancelado' then null
                                        when p.cancelado_por = 'cliente' then 'O cliente, pelo link'
                                        else coalesce((select nullif(btrim(x.nome), '') from public.perfis x
                                                        where x.id = p.cancelado_perfil), 'Equipe') end,
                   'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                                      'nome', i.nome, 'qtd', i.quantidade, 'preco', i.preco,
                                      'categoria', pr.categoria)
                                    order by i.ordem), '[]'::jsonb)
                               from public.pedido_itens i
                               left join public.produtos pr on pr.id = i.produto_id
                              where i.pedido_id = p.id)) as j
            from public.pedidos p
           where p.salao_id = p_salao and p.criado_em >= v_ini and p.criado_em < v_fim
             and p.status <> 'aguardando_pagamento'
             and not (coalesce(p.pago_online, false) and p.pago_em is null)
           order by p.criado_em
           limit v_lim
        ) x), '[]'::jsonb));
end $$;
revoke all on function public.pedidos_do_periodo(uuid, date, date) from public, anon;
grant execute on function public.pedidos_do_periodo(uuid, date, date) to authenticated;

create or replace function public.resumo_dos_clientes(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_gestor boolean;
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  v_gestor := public.e_gestor(p_salao);
  return coalesce((
    with p as (
      select p.telefone,
             count(*) filter (where p.status <> 'cancelado')      as pedidos,
             min(p.criado_em) filter (where p.status <> 'cancelado') as primeiro,
             max(p.criado_em) filter (where p.status <> 'cancelado') as ultimo,
             sum(p.total) filter (where p.status = 'entregue')     as gasto
        from public.pedidos p
       where p.salao_id = p_salao and coalesce(p.telefone, '') <> ''
         and p.status <> 'aguardando_pagamento'
         and not (coalesce(p.pago_online, false) and p.pago_em is null)
       group by p.telefone)
    select jsonb_object_agg(c.id, jsonb_build_object(
             'pedidos', p.pedidos, 'primeiro', p.primeiro, 'ultimo', p.ultimo,
             'gasto', case when v_gestor then round(coalesce(p.gasto, 0), 2) end))
      from public.clientes c
      join p on p.telefone = public.telefone_nacional(c.telefone)
     where c.salao_id = p_salao and coalesce(c.telefone, '') <> ''
  ), '{}'::jsonb);
end $$;
revoke all on function public.resumo_dos_clientes(uuid) from public, anon;
grant execute on function public.resumo_dos_clientes(uuid) to authenticated;

-- ###########################################################################
-- ## 96_chamados.sql
-- ###########################################################################

-- ===========================================================================
-- 96_chamados.sql — o suporte por chamado, dentro do sistema
--
-- O dono: "No suporte, em vez de WhatsApp, pode ser outra coisa?", e
-- escolheu o chamado no sistema. O restaurante escreve a dúvida no painel
-- (já com o restaurante e a tela em que estava); a plataforma lê e responde
-- no admin; a resposta chega no sino do painel e no celular de quem abriu.
-- Fica tudo registrado, dos dois lados.
--
-- ── AS TABELAS ────────────────────────────────────────────────────────────
--   chamados            um por assunto: de que restaurante, quem abriu, em que
--                       tela, e a situação:
--                         aberto      esperando o suporte;
--                         respondido  o suporte respondeu, a vez é do restaurante;
--                         fechado     resolvido (qualquer lado fecha; uma
--                                     mensagem nova do restaurante reabre).
--   chamado_mensagens   a conversa, de quem (restaurante ou suporte) e o texto.
--   chamado_lidos       até quando CADA PESSOA do restaurante leu o chamado: o
--                       sino de quem não leu a resposta continua acendendo.
--                       Do lado da plataforma, o lido é do chamado
--                       (`lido_suporte_em`): quem responde é uma equipe só.
--
-- ── QUEM VÊ O QUÊ ─────────────────────────────────────────────────────────
-- Ninguém lê as tabelas direto (sem grant): só pelas funções abaixo.
--   · dono e gerente veem todos os chamados do restaurante;
--   · o resto da equipe vê os que ela mesma abriu;
--   · a plataforma (`is_super()`) vê todos, pelo admin.
-- A conta da plataforma no modo suporte NÃO abre chamado em nome do
-- restaurante: as funções do restaurante pedem vínculo de verdade
-- (`papel_no_salao`), e não o "sim" que `e_equipe()` dá à plataforma.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

create table if not exists public.chamados (
  id               uuid primary key default gen_random_uuid(),
  numero           bigint generated by default as identity unique,
  salao_id         uuid not null references public.saloes(id) on delete cascade,
  aberto_por       uuid references public.perfis(id) on delete set null,
  assunto          text not null check (length(btrim(assunto)) between 3 and 120),
  -- Onde a pessoa estava quando abriu (o título da tela) e o aparelho
  -- ("Celular Android · Chrome"): as duas primeiras perguntas do suporte.
  tela             text check (tela is null or length(tela) <= 80),
  aparelho         text check (aparelho is null or length(aparelho) <= 120),
  status           text not null default 'aberto'
                   check (status in ('aberto', 'respondido', 'fechado')),
  criado_em        timestamptz not null default now(),
  atualizado_em    timestamptz not null default now(),
  fechado_em       timestamptz,
  lido_suporte_em  timestamptz
);
create index if not exists ix_chamados_salao on public.chamados(salao_id, atualizado_em desc);
create index if not exists ix_chamados_vivos on public.chamados(atualizado_em desc) where status <> 'fechado';

create table if not exists public.chamado_mensagens (
  id          uuid primary key default gen_random_uuid(),
  chamado_id  uuid not null references public.chamados(id) on delete cascade,
  de          text not null check (de in ('restaurante', 'suporte')),
  autor       uuid references public.perfis(id) on delete set null,
  autor_nome  text,
  texto       text not null check (length(btrim(texto)) between 1 and 4000),
  criado_em   timestamptz not null default now()
);
create index if not exists ix_chamado_mensagens on public.chamado_mensagens(chamado_id, criado_em);

create table if not exists public.chamado_lidos (
  chamado_id  uuid not null references public.chamados(id) on delete cascade,
  perfil_id   uuid not null references public.perfis(id) on delete cascade,
  lido_em     timestamptz not null default now(),
  primary key (chamado_id, perfil_id)
);

alter table public.chamados enable row level security;
alter table public.chamado_mensagens enable row level security;
alter table public.chamado_lidos enable row level security;
revoke all on public.chamados from public, anon, authenticated;
revoke all on public.chamado_mensagens from public, anon, authenticated;
revoke all on public.chamado_lidos from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- As réguas
-- ---------------------------------------------------------------------------
-- Pode ver este chamado, do lado do restaurante? Gestão vê todos; o resto, os seus.
create or replace function public.chamado_meu(p_chamado uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((
    select public.papel_no_salao(c.salao_id) in ('dono', 'admin')
        or (public.papel_no_salao(c.salao_id) is not null and c.aberto_por = auth.uid())
      from public.chamados c where c.id = p_chamado), false)
$$;
revoke all on function public.chamado_meu(uuid) from public, anon, authenticated;

-- O nome de quem escreve, como fica na conversa.
create or replace function public.chamado_nome_de(p_perfil uuid)
returns text language sql stable security definer set search_path = public as $$
  select coalesce((select nullif(btrim(p.nome), '') from public.perfis p where p.id = p_perfil), 'Equipe')
$$;
revoke all on function public.chamado_nome_de(uuid) from public, anon, authenticated;

-- Um chamado inteiro, com a conversa (as duas telas usam o mesmo formato).
create or replace function public.chamado_json(p_chamado uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', c.id, 'numero', c.numero, 'salaoId', c.salao_id,
    'salao', s.nome, 'slug', s.slug,
    'assunto', c.assunto, 'tela', c.tela, 'aparelho', c.aparelho, 'status', c.status,
    'criadoEm', c.criado_em, 'atualizadoEm', c.atualizado_em, 'fechadoEm', c.fechado_em,
    'abertoPor', public.chamado_nome_de(c.aberto_por),
    'mensagens', coalesce((select jsonb_agg(jsonb_build_object(
        'id', m.id, 'de', m.de, 'autor', m.autor_nome, 'texto', m.texto, 'criadoEm', m.criado_em)
        order by m.criado_em, m.id)
      from public.chamado_mensagens m where m.chamado_id = c.id), '[]'::jsonb))
  from public.chamados c join public.saloes s on s.id = c.salao_id
  where c.id = p_chamado
$$;
revoke all on function public.chamado_json(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- O RESTAURANTE
-- ---------------------------------------------------------------------------
create or replace function public.abrir_chamado(
  p_salao uuid, p_assunto text, p_texto text,
  p_tela text default null, p_aparelho text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_assunto text := btrim(coalesce(p_assunto, ''));
  v_texto   text := btrim(coalesce(p_texto, ''));
  v_id uuid; v_num bigint;
begin
  if auth.uid() is null then
    raise exception 'Entre de novo para falar com o suporte.' using errcode = 'insufficient_privilege';
  end if;
  if p_salao is null or public.papel_no_salao(p_salao) is null then
    raise exception 'Só a equipe do restaurante abre chamado. No modo suporte, responda pelo painel da plataforma.'
      using errcode = 'insufficient_privilege';
  end if;
  if length(v_assunto) < 3 or length(v_assunto) > 120 then
    raise exception 'Escreva o assunto em poucas palavras (de 3 a 120 letras).' using errcode = 'check_violation';
  end if;
  if length(v_texto) < 3 or length(v_texto) > 4000 then
    raise exception 'Conte o que aconteceu (até 4.000 letras).' using errcode = 'check_violation';
  end if;
  -- Freio de mão: um restaurante não abre mais de 10 chamados em 24 horas.
  if (select count(*) from public.chamados c
       where c.salao_id = p_salao and c.criado_em > now() - interval '24 hours') >= 10 then
    raise exception 'Muitos chamados abertos hoje. Escreva no chamado que já está aberto.'
      using errcode = 'check_violation';
  end if;

  insert into public.chamados (salao_id, aberto_por, assunto, tela, aparelho)
       values (p_salao, auth.uid(), v_assunto,
               nullif(left(btrim(coalesce(p_tela, '')), 80), ''),
               nullif(left(btrim(coalesce(p_aparelho, '')), 120), ''))
    returning id, numero into v_id, v_num;
  insert into public.chamado_mensagens (chamado_id, de, autor, autor_nome, texto)
       values (v_id, 'restaurante', auth.uid(), public.chamado_nome_de(auth.uid()), v_texto);
  insert into public.chamado_lidos (chamado_id, perfil_id) values (v_id, auth.uid())
  on conflict (chamado_id, perfil_id) do update set lido_em = now();
  return jsonb_build_object('ok', true, 'id', v_id, 'numero', v_num);
end $$;

-- A lista do restaurante: os mais mexidos primeiro, com "tem resposta nova".
create or replace function public.chamados_do_restaurante(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_gestor boolean;
begin
  if auth.uid() is null or p_salao is null or public.papel_no_salao(p_salao) is null then
    raise exception 'Só a equipe do restaurante vê os chamados dele.' using errcode = 'insufficient_privilege';
  end if;
  v_gestor := public.papel_no_salao(p_salao) in ('dono', 'admin');
  return coalesce((select jsonb_agg(x.j order by x.atualizado_em desc) from (
    select c.atualizado_em, jsonb_build_object(
      'id', c.id, 'numero', c.numero, 'assunto', c.assunto, 'status', c.status,
      'criadoEm', c.criado_em, 'atualizadoEm', c.atualizado_em,
      'abertoPor', public.chamado_nome_de(c.aberto_por), 'meu', c.aberto_por = auth.uid(),
      'ultima', (select jsonb_build_object('de', m.de, 'texto', left(m.texto, 160), 'criadoEm', m.criado_em)
                   from public.chamado_mensagens m where m.chamado_id = c.id
                  order by m.criado_em desc, m.id desc limit 1),
      'novo', exists (select 1 from public.chamado_mensagens m
                       where m.chamado_id = c.id and m.de = 'suporte'
                         and m.criado_em > coalesce((select l.lido_em from public.chamado_lidos l
                                                      where l.chamado_id = c.id and l.perfil_id = auth.uid()),
                                                    '-infinity'::timestamptz))) as j
      from public.chamados c
     where c.salao_id = p_salao and (v_gestor or c.aberto_por = auth.uid())
     order by c.atualizado_em desc limit 50) x), '[]'::jsonb);
end $$;

-- Abre um chamado e marca como lido por esta pessoa.
create or replace function public.ver_chamado(p_chamado uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or not public.chamado_meu(p_chamado) then
    raise exception 'Este chamado não é seu, ou não existe mais.' using errcode = 'insufficient_privilege';
  end if;
  insert into public.chamado_lidos (chamado_id, perfil_id) values (p_chamado, auth.uid())
  on conflict (chamado_id, perfil_id) do update set lido_em = now();
  return public.chamado_json(p_chamado);
end $$;

-- O restaurante escreve de novo. Num chamado fechado, reabre.
create or replace function public.responder_chamado(p_chamado uuid, p_texto text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_texto text := btrim(coalesce(p_texto, '')); v_salao uuid;
begin
  if auth.uid() is null or not public.chamado_meu(p_chamado) then
    raise exception 'Este chamado não é seu, ou não existe mais.' using errcode = 'insufficient_privilege';
  end if;
  if length(v_texto) < 1 or length(v_texto) > 4000 then
    raise exception 'Escreva a mensagem (até 4.000 letras).' using errcode = 'check_violation';
  end if;
  select c.salao_id into v_salao from public.chamados c where c.id = p_chamado;
  if (select count(*) from public.chamado_mensagens m join public.chamados c on c.id = m.chamado_id
       where c.salao_id = v_salao and m.de = 'restaurante' and m.criado_em > now() - interval '1 hour') >= 60 then
    raise exception 'Muitas mensagens em pouco tempo. Espere a resposta do suporte.' using errcode = 'check_violation';
  end if;
  insert into public.chamado_mensagens (chamado_id, de, autor, autor_nome, texto)
       values (p_chamado, 'restaurante', auth.uid(), public.chamado_nome_de(auth.uid()), v_texto);
  update public.chamados set status = 'aberto', fechado_em = null, atualizado_em = now()
   where id = p_chamado;
  insert into public.chamado_lidos (chamado_id, perfil_id) values (p_chamado, auth.uid())
  on conflict (chamado_id, perfil_id) do update set lido_em = now();
  return public.chamado_json(p_chamado);
end $$;

-- "Resolvido": o restaurante fecha. Escrever de novo reabre.
create or replace function public.fechar_chamado(p_chamado uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or not public.chamado_meu(p_chamado) then
    raise exception 'Este chamado não é seu, ou não existe mais.' using errcode = 'insufficient_privilege';
  end if;
  update public.chamados set status = 'fechado', fechado_em = now(), atualizado_em = now()
   where id = p_chamado and status <> 'fechado';
  return public.chamado_json(p_chamado);
end $$;

-- O sino: quantos chamados desta pessoa têm resposta do suporte que ela não leu.
create or replace function public.chamados_no_sino(p_salao uuid)
returns int language plpgsql stable security definer set search_path = public as $$
declare v_gestor boolean;
begin
  if auth.uid() is null or p_salao is null or public.papel_no_salao(p_salao) is null then
    return 0;
  end if;
  v_gestor := public.papel_no_salao(p_salao) in ('dono', 'admin');
  return (select count(*) from public.chamados c
           where c.salao_id = p_salao and (v_gestor or c.aberto_por = auth.uid())
             and exists (select 1 from public.chamado_mensagens m
                          where m.chamado_id = c.id and m.de = 'suporte'
                            and m.criado_em > coalesce((select l.lido_em from public.chamado_lidos l
                                                         where l.chamado_id = c.id and l.perfil_id = auth.uid()),
                                                       '-infinity'::timestamptz)));
end $$;

revoke all on function public.abrir_chamado(uuid, text, text, text, text) from public, anon;
revoke all on function public.chamados_do_restaurante(uuid) from public, anon;
revoke all on function public.ver_chamado(uuid) from public, anon;
revoke all on function public.responder_chamado(uuid, text) from public, anon;
revoke all on function public.fechar_chamado(uuid) from public, anon;
revoke all on function public.chamados_no_sino(uuid) from public, anon;
grant execute on function public.abrir_chamado(uuid, text, text, text, text) to authenticated;
grant execute on function public.chamados_do_restaurante(uuid) to authenticated;
grant execute on function public.ver_chamado(uuid) to authenticated;
grant execute on function public.responder_chamado(uuid, text) to authenticated;
grant execute on function public.fechar_chamado(uuid) to authenticated;
grant execute on function public.chamados_no_sino(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- A PLATAFORMA (admin.html)
-- ---------------------------------------------------------------------------
-- Todos os chamados: primeiro os que esperam o suporte, depois o resto, os
-- mais mexidos no alto. Os fechados há mais de 30 dias saem da lista.
create or replace function public.chamados_plataforma()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê os chamados de suporte.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((select jsonb_agg(x.j order by x.espera desc, x.atualizado_em desc) from (
    select c.status = 'aberto' as espera, c.atualizado_em, jsonb_build_object(
      'id', c.id, 'numero', c.numero, 'salaoId', c.salao_id, 'salao', s.nome, 'slug', s.slug,
      'assunto', c.assunto, 'tela', c.tela, 'status', c.status,
      'criadoEm', c.criado_em, 'atualizadoEm', c.atualizado_em,
      'abertoPor', public.chamado_nome_de(c.aberto_por),
      'ultima', (select jsonb_build_object('de', m.de, 'texto', left(m.texto, 160), 'criadoEm', m.criado_em)
                   from public.chamado_mensagens m where m.chamado_id = c.id
                  order by m.criado_em desc, m.id desc limit 1),
      'novo', exists (select 1 from public.chamado_mensagens m
                       where m.chamado_id = c.id and m.de = 'restaurante'
                         and m.criado_em > coalesce(c.lido_suporte_em, '-infinity'::timestamptz))) as j
      from public.chamados c join public.saloes s on s.id = c.salao_id
     where c.status <> 'fechado' or c.fechado_em > now() - interval '30 days'
     order by (c.status = 'aberto') desc, c.atualizado_em desc limit 200) x), '[]'::jsonb);
end $$;

create or replace function public.ver_chamado_plataforma(p_chamado uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê os chamados de suporte.' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from public.chamados c where c.id = p_chamado) then
    raise exception 'Este chamado não existe mais.' using errcode = 'check_violation';
  end if;
  update public.chamados set lido_suporte_em = now() where id = p_chamado;
  return public.chamado_json(p_chamado);
end $$;

-- A resposta do suporte. Com p_fechar, responde e já dá por resolvido.
-- Avisa no celular de quem abriu (se essa pessoa ligou os avisos).
create or replace function public.responder_chamado_plataforma(
  p_chamado uuid, p_texto text, p_fechar boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_texto text := btrim(coalesce(p_texto, '')); c record; v_msg uuid;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma responde os chamados.' using errcode = 'insufficient_privilege';
  end if;
  if length(v_texto) < 1 or length(v_texto) > 4000 then
    raise exception 'Escreva a resposta (até 4.000 letras).' using errcode = 'check_violation';
  end if;
  select * into c from public.chamados where id = p_chamado;
  if not found then
    raise exception 'Este chamado não existe mais.' using errcode = 'check_violation';
  end if;
  insert into public.chamado_mensagens (chamado_id, de, autor, autor_nome, texto)
       values (p_chamado, 'suporte', auth.uid(), 'Suporte PediHub', v_texto)
    returning id into v_msg;
  update public.chamados
     set status = case when coalesce(p_fechar, false) then 'fechado' else 'respondido' end,
         fechado_em = case when coalesce(p_fechar, false) then now() else null end,
         atualizado_em = now(), lido_suporte_em = now()
   where id = p_chamado;
  if c.aberto_por is not null then
    begin
      perform public.push_avisar(c.salao_id, array[c.aberto_por],
        'O suporte respondeu',
        'Chamado #' || c.numero || ': ' || left(c.assunto, 150),
        './app.html#suporte', 'chamado:' || v_msg);
    exception when others then
      null;   -- sem o aviso no celular, a resposta continua no sino
    end;
  end if;
  return public.chamado_json(p_chamado);
end $$;

create or replace function public.fechar_chamado_plataforma(p_chamado uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma fecha os chamados por aqui.' using errcode = 'insufficient_privilege';
  end if;
  update public.chamados set status = 'fechado', fechado_em = now(), atualizado_em = now(),
                             lido_suporte_em = now()
   where id = p_chamado and status <> 'fechado';
  return public.chamado_json(p_chamado);
end $$;

revoke all on function public.chamados_plataforma() from public, anon;
revoke all on function public.ver_chamado_plataforma(uuid) from public, anon;
revoke all on function public.responder_chamado_plataforma(uuid, text, boolean) from public, anon;
revoke all on function public.fechar_chamado_plataforma(uuid) from public, anon;
grant execute on function public.chamados_plataforma() to authenticated;
grant execute on function public.ver_chamado_plataforma(uuid) to authenticated;
grant execute on function public.responder_chamado_plataforma(uuid, text, boolean) to authenticated;
grant execute on function public.fechar_chamado_plataforma(uuid) to authenticated;

-- ###########################################################################
-- ## 97_taxa_a_combinar.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 97: BAIRRO FORA DA LISTA, COM A TAXA A COMBINAR
--
-- "Se o cliente precisar pedir um lanche e não tem o bairro dele cadastrado,
-- que é longe, como é que eu faço? Nem todos os bairros vou saber como
-- colocar a taxa." Antes, com a lista de bairros preenchida, quem morava num
-- bairro de fora só podia retirar.
--
-- Agora o cliente escolhe "Meu bairro não está na lista", escreve o bairro
-- e, se quiser, manda a localização do celular. O pedido chega com a taxa A
-- COMBINAR: a casa olha onde é (o mapa, o WhatsApp), diz a taxa e só então
-- aceita. O cliente vê a taxa e o total novo no acompanhamento, e o aviso de
-- "pedido confirmado" já sai com o total certo.
--
--   1. pedidos.taxa_a_combinar, pedidos.taxa_combinada_em, pedidos.localizacao;
--   2. cfg_pedidos(): 'foraDaLista' (ligado se não disser nada; a casa
--      desliga em Entrega e pagamento);
--   3. registrar_pedido() (o do 81): aceita o bairro fora da lista quando o
--      cliente marcou e a casa deixa; guarda a localização; Pix online não;
--   4. definir_taxa_pedido(): a equipe diz a taxa, antes de aceitar;
--   5. a trava: pedido com a taxa a combinar não sai de "recebido" (a não ser
--      cancelado) sem a taxa dita;
--   6. pedidos_da_loja(), meu_pedido(), o texto do WhatsApp e o aviso no
--      celular contam que a taxa está a combinar;
--   7. A LOCALIZAÇÃO EM TODA ENTREGA. "No pedido é bom sempre confirmar a
--      localização, em todos os pedidos, configurável no Meu negócio."
--      cfg_pedidos(): 'localizacao' = 'fora' (só no bairro fora da lista),
--      'pedir' (em toda entrega, o cliente pode pular; o padrão) ou 'exigir'
--      (o pedido de entrega do link só vai com ela). O entregador recebe a
--      localização no link dele (Google Maps e Waze vão direto ao ponto).
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

-- ── 1) As colunas ───────────────────────────────────────────────────────────
alter table public.pedidos add column if not exists taxa_a_combinar boolean not null default false;
alter table public.pedidos add column if not exists taxa_combinada_em timestamptz;
alter table public.pedidos add column if not exists localizacao jsonb;

-- ── 2) A configuração (a do 84), com o bairro fora da lista ────────────────
create or replace function public.cfg_pedidos(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'aceitando', coalesce((p->>'aceitando')::boolean, true),
    'entrega',   coalesce((p->>'entrega')::boolean, true),
    'retirada',  coalesce((p->>'retirada')::boolean, true),
    'taxaPadrao', greatest(coalesce(case when p->>'taxaPadrao' ~ '^[0-9]+([.][0-9]+)?$'
                                         then (p->>'taxaPadrao')::numeric end, 0), 0),
    'taxas', coalesce((select jsonb_agg(jsonb_build_object(
                         'bairro', btrim(t->>'bairro'),
                         'taxa', greatest(coalesce(case when t->>'taxa' ~ '^[0-9]+([.][0-9]+)?$'
                                                        then (t->>'taxa')::numeric end, 0), 0)))
                         from jsonb_array_elements(case when jsonb_typeof(p->'taxas') = 'array'
                                                        then p->'taxas' else '[]'::jsonb end) t
                        where coalesce(btrim(t->>'bairro'), '') <> ''), '[]'::jsonb),
    'minimo', greatest(coalesce(case when p->>'minimo' ~ '^[0-9]+([.][0-9]+)?$'
                                     then (p->>'minimo')::numeric end, 0), 0),
    'tempo', nullif(left(btrim(coalesce(p->>'tempo', '')), 40), ''),
    'pagamentos', coalesce((select jsonb_agg(x) from jsonb_array_elements_text(
                              case when jsonb_typeof(p->'pagamentos') = 'array'
                                   then p->'pagamentos' else '[]'::jsonb end) x
                             where x in ('pix','dinheiro','debito','credito','cartao')),
                           '["pix","dinheiro","debito","credito"]'::jsonb),
    -- 81: oferecer "Pix online" no link (só vale com o Mercado Pago conectado).
    'pixOnline', coalesce(case when p->>'pixOnline' in ('true','false') then (p->>'pixOnline')::boolean end, false),
    /* 82: como o cardápio aparece no link — com as fotos (o de sempre) ou só
       a lista, como o cardápio impresso —, se cada item mostra o número, e se
       a fileira das categorias fica presa no alto enquanto se rola tudo. */
    'cardapio', jsonb_build_object(
       'estilo',  case when p->'cardapio'->>'estilo' = 'lista' then 'lista' else 'fotos' end,
       'numerar', coalesce(case when p->'cardapio'->>'numerar' in ('true','false')
                                then (p->'cardapio'->>'numerar')::boolean end, false),
       -- a fileira das categorias presa no alto, acompanhando a rolagem (ligada se não disser nada)
       'fixar',   coalesce(case when p->'cardapio'->>'fixar' in ('true','false')
                                then (p->'cardapio'->>'fixar')::boolean end, true)),
    /* 83: o tipo do estabelecimento que a cliente vê (Lanchonete, Pizzaria…).
       Só os da lista; o resto vira restaurante. Ver funcionamento.js. */
    'segmento', case when p->>'segmento' in ('restaurante','lanchonete','hamburgueria','pizzaria',
                        'acaiteria','pastelaria','padaria','cafeteria','doceria','sorveteria',
                        'marmitaria','espetaria','bar','adega','food_truck')
                     then p->>'segmento' else 'restaurante' end,
    /* 84: perguntar o aniversário no pedido do link (o cliente pode pular).
       Ligado se não disser nada. */
    'aniversario', coalesce(case when p->>'aniversario' in ('true','false')
                                 then (p->>'aniversario')::boolean end, true),
    /* 97: bairro fora da lista. Com a lista de bairros preenchida, o cliente
       de um bairro que não está nela pode pedir assim mesmo, com a taxa a
       combinar: a casa diz a taxa antes de aceitar. Ligado se não disser nada. */
    'foraDaLista', coalesce(case when p->>'foraDaLista' in ('true','false')
                                 then (p->>'foraDaLista')::boolean end, true),
    /* 97: a localização do cliente nos pedidos de entrega do link: 'fora'
       (só no bairro fora da lista), 'pedir' (em toda entrega, pode pular) ou
       'exigir' (toda entrega vai com ela). Em Meu negócio. Padrão: pedir. */
    'localizacao', case when p->>'localizacao' in ('fora', 'pedir', 'exigir')
                        then p->>'localizacao' else 'pedir' end,
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
    -- 75: quanto o motoboy ganha.
    'motoboy', jsonb_build_object(
       'modo',   case when p->'motoboy'->>'modo' = 'fixo' then 'fixo' else 'taxa' end,
       'valor',  least(greatest(coalesce(case when p->'motoboy'->>'valor' ~ '^[0-9]{1,4}([.][0-9]+)?$'
                                              then (p->'motoboy'->>'valor')::numeric end, 0), 0), 1000),
       'diaria', least(greatest(coalesce(case when p->'motoboy'->>'diaria' ~ '^[0-9]{1,4}([.][0-9]+)?$'
                                              then (p->'motoboy'->>'diaria')::numeric end, 0), 0), 5000)),
    'fidelidade', jsonb_build_object(
       'ligado',   coalesce((p->'fidelidade'->>'ligado')::boolean, false),
       'pedidos',  least(greatest(coalesce(case when p->'fidelidade'->>'pedidos' ~ '^[0-9]{1,2}$'
                                                then (p->'fidelidade'->>'pedidos')::int end, 10), 2), 50),
       'desconto', least(greatest(coalesce(case when p->'fidelidade'->>'desconto' ~ '^[0-9]{1,2}([.][0-9]+)?$'
                                                then (p->'fidelidade'->>'desconto')::numeric end, 10), 1), 50)))
  from (select case when jsonb_typeof(s.cfg->'pedidos') = 'object'
                    then s.cfg->'pedidos' else '{}'::jsonb end as p
          from public.saloes s where s.id = p_salao) x
$$;

-- ── 3) O núcleo do pedido (o do 81), com o bairro fora da lista ──────────────
create or replace function public.registrar_pedido(p_salao uuid, p_pedido jsonb, p_origem text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s          public.saloes;
  c          jsonb;
  v_nome     text;
  v_tel      text;
  v_modo     text;
  v_end      jsonb;
  v_bairro   text;
  v_taxa     numeric(10,2) := 0;
  v_pag      text;
  v_online   boolean := false;   -- 81: Pix online, pago antes de ir para a cozinha
  v_troco    numeric(10,2);
  v_obs      text;
  v_subtotal numeric(10,2) := 0;
  v_total    numeric(10,2);
  v_cliente  uuid;
  v_pedido   uuid;
  v_numero   bigint;
  v_token    uuid;
  v_ordem    smallint := 0;
  v_qtd      int;
  v_item     jsonb;
  v_calc     jsonb;
  v_linhas   jsonb := '[]'::jsonb;
  v_cod      text;
  v_cupom    jsonb;
  v_desc     numeric(10,2) := 0;
  pr         record;
  v_link     boolean := coalesce(p_origem, 'link') = 'link';
  v_mesa     text;
  v_fid      boolean := false;
  v_fcfg     jsonb;
  v_entreg   int;
  v_resg     int;
  v_combinar boolean := false;   -- 97: bairro fora da lista, taxa a combinar
  v_local    jsonb;              -- 97: a localização que o celular do cliente mandou
begin
  select * into s from public.saloes where id = p_salao and status = 'ativo';
  if s.id is null then
    raise exception 'Estabelecimento não encontrado.' using errcode = 'no_data_found';
  end if;
  if s.tipo <> 'restaurante' then
    raise exception 'Este estabelecimento não recebe pedidos pelo link.'
      using errcode = 'check_violation';
  end if;
  if not coalesce(public.recurso_bool(s.id, 'loja'), false) then
    raise exception 'Os pedidos pelo link não estão disponíveis para este estabelecimento agora.'
      using errcode = 'check_violation';
  end if;
  c := public.cfg_pedidos(s.id);
  if v_link and not (c->>'aceitando')::boolean then
    raise exception 'O % não está recebendo pedidos agora.', s.nome
      using errcode = 'check_violation';
  end if;
  if v_link and not public.aberto_agora(s.id) then
    raise exception 'O % está fechado agora. Os pedidos voltam quando abrir.', s.nome
      using errcode = 'check_violation';
  end if;

  v_nome := nullif(left(btrim(coalesce(p_pedido->>'nome', '')), 80), '');
  /* (78) O MESMO CELULAR É A MESMA PESSOA. Gravado sempre sem o 55 na frente,
     como a ficha da cliente (05) e o cupom (68). Antes, "(51) 99999-8888" e
     "+55 51 99999-8888" — o celular preenche sozinho no formato internacional
     — contavam como duas clientes: o cartão fidelidade recomeçava do zero. */
  v_tel  := public.telefone_nacional(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  -- No balcão o telefone é opcional (quem pede no caixa não precisa dar).
  -- Na mesa (71) o telefone é opcional: quem pede está ali, sentado.
  if ((v_link and coalesce(p_pedido->>'entrega', '') <> 'mesa') or v_tel is not null)
     and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');

  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada', 'mesa') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
  -- A mesa (71): o número vem do QR da mesa; no link, tem de existir.
  if v_modo = 'mesa' then
    v_mesa := nullif(left(btrim(coalesce(p_pedido->>'mesa', '')), 10), '');
    if v_link and (coalesce((c->>'mesas')::int, 0) = 0
                   or v_mesa !~ '^[0-9]{1,3}$' or v_mesa::int < 1 or v_mesa::int > (c->>'mesas')::int) then
      raise exception 'Esta mesa não recebe pedido pelo link. Chame o garçom.' using errcode = 'check_violation';
    end if;
    if v_mesa is null then
      raise exception 'Diga o número da mesa.' using errcode = 'check_violation';
    end if;
  end if;
  if v_link and v_modo <> 'mesa' and not (c->>v_modo)::boolean then
    raise exception '%', case v_modo when 'entrega' then 'Este estabelecimento não faz entrega — só retirada.'
                                     else 'Este estabelecimento não faz retirada — só entrega.' end
      using errcode = 'check_violation';
  end if;

  if v_modo = 'entrega' then
    v_end := case when jsonb_typeof(p_pedido->'endereco') = 'object' then p_pedido->'endereco' else '{}'::jsonb end;
    v_end := jsonb_build_object(
      'rua',         nullif(left(btrim(coalesce(v_end->>'rua', '')), 120), ''),
      'numero',      nullif(left(btrim(coalesce(v_end->>'numero', '')), 20), ''),
      'complemento', nullif(left(btrim(coalesce(v_end->>'complemento', '')), 80), ''),
      'bairro',      nullif(left(btrim(coalesce(v_end->>'bairro', '')), 80), ''),
      'referencia',  nullif(left(btrim(coalesce(v_end->>'referencia', '')), 120), ''));
    if v_end->>'rua' is null or v_end->>'numero' is null or v_end->>'bairro' is null then
      raise exception 'Para entregar, preencha a rua, o número e o bairro.'
        using errcode = 'check_violation';
    end if;
    v_bairro := v_end->>'bairro';
    if jsonb_array_length(c->'taxas') > 0 then
      select (t->>'taxa')::numeric, t->>'bairro' into v_taxa, v_bairro
        from jsonb_array_elements(c->'taxas') t
       where public.virar_slug(t->>'bairro') = public.virar_slug(v_end->>'bairro')
       limit 1;
      if not found then
        /* (97) BAIRRO FORA DA LISTA: o cliente disse que o bairro dele não
           está na lista, e a casa deixa pedir assim. A taxa fica a combinar
           (zero por enquanto) e o pedido não pode ser aceito sem ela. */
        if v_link and coalesce((c->>'foraDaLista')::boolean, true)
           and coalesce(p_pedido->>'foraDaLista', '') = 'true' then
          v_combinar := true;
        elsif v_link then
          raise exception 'O % não entrega no bairro %.', s.nome, v_end->>'bairro'
            using errcode = 'check_violation';
        end if;
        v_taxa := 0;
        v_bairro := v_end->>'bairro';
      end if;
      v_end := v_end || jsonb_build_object('bairro', v_bairro);
    else
      v_taxa := (c->>'taxaPadrao')::numeric;
    end if;
    /* (97) A localização do celular do cliente, se ele tocou em "Usar minha
       localização": latitude, longitude e a precisão em metros. Só números
       dentro do mapa; o resto é ignorado, sem derrubar o pedido. */
    if jsonb_typeof(p_pedido->'local') = 'object'
       and coalesce(p_pedido->'local'->>'lat', '') ~ '^-?[0-9]{1,2}([.][0-9]{1,12})?$'
       and coalesce(p_pedido->'local'->>'lng', '') ~ '^-?[0-9]{1,3}([.][0-9]{1,12})?$' then
      if abs((p_pedido->'local'->>'lat')::numeric) <= 90 and abs((p_pedido->'local'->>'lng')::numeric) <= 180 then
        v_local := jsonb_build_object(
          'lat', round((p_pedido->'local'->>'lat')::numeric, 6),
          'lng', round((p_pedido->'local'->>'lng')::numeric, 6),
          'precisao', case when coalesce(p_pedido->'local'->>'precisao', '') ~ '^[0-9]{1,7}([.][0-9]+)?$'
                           then least(round((p_pedido->'local'->>'precisao')::numeric), 100000) end);
      end if;
    end if;
    /* (97) A casa exige a localização em toda entrega do link (Meu negócio).
       O balcão não: quem digita o pedido é a equipe. */
    if v_link and v_local is null and c->>'localizacao' = 'exigir' then
      raise exception 'Para entregar, o % pede a sua localização. Toque em "Usar minha localização" e confirme de novo.', s.nome
        using errcode = 'check_violation';
    end if;
    -- No balcão a taxa pode ser combinada na hora, e vale a digitada.
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;

  v_pag := p_pedido->>'pagamento';
  /* (81) PIX ONLINE: só pelo link, fora da mesa, e só com o Mercado Pago do
     restaurante conectado e a opção ligada. Grava como 'pix' (o caixa e a
     venda já sabem lidar) e marca `pago_online`; o pedido nasce esperando o
     pagamento e só vai para a cozinha quando o Pix cair. */
  -- (97) Sem a taxa, não há total para cobrar no Pix online.
  if v_pag = 'pix_online' and v_combinar then
    raise exception 'Com a taxa de entrega a combinar, o Pix online não dá. Escolha pagar na entrega.'
      using errcode = 'check_violation';
  end if;
  if v_pag = 'pix_online' then
    if not v_link or v_modo = 'mesa' then
      raise exception 'O Pix online é só para pedidos pelo link.' using errcode = 'check_violation';
    end if;
    if not coalesce((c->>'pixOnline')::boolean, false)
       or not exists (select 1 from public.mp_contas m where m.salao_id = s.id) then
      raise exception 'Este restaurante não está recebendo Pix online agora. Escolha outra forma de pagamento.'
        using errcode = 'check_violation';
    end if;
    v_pag := 'pix'; v_online := true;
  end if;
  if v_pag is null or v_pag not in ('pix', 'dinheiro', 'debito', 'credito', 'cartao', 'na_mesa')
     or (v_pag = 'na_mesa' and v_modo <> 'mesa')
     or (v_link and not v_online and v_pag <> 'na_mesa' and not (c->'pagamentos') ? v_pag) then
    raise exception 'Escolha como vai pagar.' using errcode = 'check_violation';
  end if;
  v_obs := nullif(left(btrim(coalesce(p_pedido->>'observacao', '')), 300), '');

  if jsonb_typeof(p_pedido->'itens') <> 'array' or jsonb_array_length(p_pedido->'itens') = 0 then
    raise exception 'O pedido está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_pedido->'itens') > 50 then
    raise exception 'Itens demais num pedido só.' using errcode = 'check_violation';
  end if;

  if v_link and v_tel <> '' and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.telefone = v_tel and p.status in ('recebido', 'aguardando_pagamento')) >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;

  -- O preço de cada item sai do cadastro — agora com as opções (67).
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    -- (79) O preço que vale HOJE: o da promoção, se houver uma no prazo.
    select pr2.id, pr2.nome,
           public.preco_vigente(pr2.preco, pr2.preco_promo, pr2.promo_ate, s.fuso) as preco,
           pr2.preco_visivel into pr
      from public.produtos pr2
     where pr2.id::text = coalesce(v_item->>'produto', '') and pr2.salao_id = s.id
       and pr2.ativo and (pr2.venda_online or not v_link);
    if pr.id is null then
      raise exception 'Um dos itens saiu do cardápio. Confira o pedido.'
        using errcode = 'check_violation';
    end if;
    if v_link and not pr.preco_visivel then
      raise exception 'O item % está sem preço no cardápio e não pode ser pedido pelo link.', pr.nome
        using errcode = 'check_violation';
    end if;
    begin
      v_calc := public.preco_com_opcoes(pr.id, pr.preco, v_item->'opcoes');
    exception when check_violation then
      raise exception '%: %', pr.nome, sqlerrm using errcode = 'check_violation';
    end;
    v_subtotal := v_subtotal + (v_calc->>'preco')::numeric * v_qtd;
    v_linhas := v_linhas || jsonb_build_object(
      'produto', pr.id,
      'nome', left(pr.nome || coalesce(' — ' || nullif(v_calc->>'texto', ''), ''), 400),
      'preco', (v_calc->>'preco')::numeric, 'quantidade', v_qtd,
      'opcoes', case when jsonb_array_length(v_calc->'opcoes') > 0 then v_calc->'opcoes' end,
      'observacao', nullif(left(btrim(coalesce(v_item->>'observacao', '')), 160), ''));
  end loop;

  if v_link and v_modo <> 'mesa' and v_subtotal < (c->>'minimo')::numeric then
    raise exception 'O pedido mínimo é de %.', public.reais((c->>'minimo')::numeric)
      using errcode = 'check_violation';
  end if;
  /* O cupom (68): sobre o subtotal dos itens, nunca sobre a entrega. O
     mínimo do pedido é conferido ANTES do desconto, como em todo delivery. */
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
  /* A FIDELIDADE (71): a cada N pedidos entregues para o mesmo WhatsApp, o
     próximo sai com o desconto — sozinho, sem código. Não soma com cupom:
     quem digitou um cupom fica com ele, e a fidelidade espera o próximo. */
  v_fcfg := c->'fidelidade';
  if v_cupom is null and v_tel <> '' and coalesce((v_fcfg->>'ligado')::boolean, false) then
    select count(*) filter (where p.status = 'entregue'),
           count(*) filter (where p.cupom_codigo = 'FIDELIDADE' and p.status <> 'cancelado')
      into v_entreg, v_resg
      from public.pedidos p where p.salao_id = s.id and p.telefone = v_tel;
    if v_entreg / greatest((v_fcfg->>'pedidos')::int, 1) > v_resg then
      v_desc := round(v_subtotal * (v_fcfg->>'desconto')::numeric / 100, 2);
      v_fid := true;
    end if;
  end if;
  v_total := v_subtotal - v_desc + v_taxa;

  if v_pag = 'dinheiro' and coalesce(p_pedido->>'troco', '') <> '' then
    if not (p_pedido->>'troco') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
      raise exception 'Confira o valor do troco.' using errcode = 'check_violation';
    end if;
    v_troco := replace(p_pedido->>'troco', ',', '.')::numeric;
    if v_troco < v_total then
      raise exception 'O troco precisa ser para um valor maior que o total (%).', public.reais(v_total)
        using errcode = 'check_violation';
    end if;
  end if;

  if v_tel <> '' then
    begin
      v_cliente := public.ficha_do_cliente(s.id, v_nome, v_tel);
    exception when others then
      v_cliente := null;
    end;
  end if;

  v_numero := public.proximo_numero(s.id, 'pedido');
  insert into public.pedidos
    (salao_id, numero, cliente_id, nome, telefone, tipo_entrega, endereco, bairro,
     subtotal, taxa_entrega, total, pagamento, troco_para, observacao, cupom_codigo, desconto,
     origem, status, aceito_em, mesa, pago_online, pix_expira_em, taxa_a_combinar, localizacao)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' when v_fid then 'FIDELIDADE' end, v_desc,
          coalesce(p_origem, 'link'),
          case when v_online then 'aguardando_pagamento' when v_link then 'recebido' else 'em_preparo' end,
          case when v_link then null else now() end,
          case when v_modo = 'mesa' then v_mesa end,
          v_online, case when v_online then now() + interval '30 minutes' end,
          v_combinar, case when v_modo = 'entrega' then v_local end)
  returning id, token into v_pedido, v_token;

  if v_cupom is not null then
    insert into public.cupom_usos (cupom_id, salao_id, origem, telefone, desconto, pedido_id)
         values ((v_cupom->>'cupom_id')::uuid, s.id, 'produtos',
                 nullif(public.telefone_nacional(nullif(v_tel, '')), ''), v_desc, v_pedido);
  end if;

  for v_item in select value from jsonb_array_elements(v_linhas) loop
    v_ordem := v_ordem + 1;
    insert into public.pedido_itens (pedido_id, produto_id, nome, preco, quantidade, observacao, ordem, opcoes)
    values (v_pedido, (v_item->>'produto')::uuid, v_item->>'nome', (v_item->>'preco')::numeric,
            (v_item->>'quantidade')::int, v_item->>'observacao', v_ordem,
            case when jsonb_typeof(v_item->'opcoes') = 'array' then v_item->'opcoes' end);
  end loop;

  -- (81) O Pix online só avisa o restaurante quando o pagamento cai (pix_confirmar).
  if v_link and not v_online and (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;

  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'fidelidade', v_fid,
                            'pixOnline', v_online,
                            'taxaACombinar', v_combinar,
                            'status', case when v_online then 'aguardando_pagamento'
                                           when v_link then 'recebido' else 'em_preparo' end);
end $$;

-- ── 4) A casa diz a taxa ────────────────────────────────────────────────────
/* Qualquer um da equipe que aceita pedido (é quem está com o pedido na mão).
   Só no pedido que nasceu com a taxa a combinar e ainda não foi aceito: dá
   para corrigir enquanto não aceitou. O total é refeito no banco. Se o troco
   que o cliente pediu ficou menor que o total novo, a resposta avisa. */
create or replace function public.definir_taxa_pedido(p_pedido uuid, p_taxa numeric)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v       public.pedidos;
  v_taxa  numeric(10,2);
  v_total numeric(10,2);
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  if not v.taxa_a_combinar then
    raise exception 'Este pedido já tem a taxa do bairro.' using errcode = 'check_violation';
  end if;
  if v.status <> 'recebido' then
    raise exception 'A taxa é combinada antes de aceitar o pedido.' using errcode = 'check_violation';
  end if;
  if p_taxa is null or p_taxa < 0 or p_taxa > 999 then
    raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
  end if;
  v_taxa  := round(p_taxa, 2);
  v_total := coalesce(v.subtotal, 0) - coalesce(v.desconto, 0) + v_taxa;
  update public.pedidos
     set taxa_entrega = v_taxa, total = v_total, taxa_combinada_em = now()
   where id = v.id;
  return jsonb_build_object('ok', true, 'taxa', v_taxa, 'total', v_total,
    'trocoBaixo', v.troco_para is not null and v.troco_para < v_total);
end $$;
revoke all on function public.definir_taxa_pedido(uuid, numeric) from public, anon;
grant execute on function public.definir_taxa_pedido(uuid, numeric) to authenticated;

-- ── 4b) O entregador vê onde o cliente está ────────────────────────────────
/* O mesmo do 75, com a localização que o cliente mandou: no link do
   entregador, o Google Maps e o Waze abrem no ponto, e não na busca pelo
   endereço escrito (que erra rua de nome repetido e bairro novo). */
create or replace function public.entregas_do_entregador(p_token uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l public.entregador_links; s public.saloes; v_hoje date;
begin
  l := public.entregador_do_link(p_token);
  if l.salao_id is null then return jsonb_build_object('ok', false); end if;
  select * into s from public.saloes where id = l.salao_id;
  v_hoje := (now() at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date;
  return jsonb_build_object(
    'ok', true, 'entregador', l.nome, 'casa', s.nome,
    'telefoneCasa', coalesce(s.whatsapp, s.telefone),
    'cidade', concat_ws(' - ', nullif(btrim(s.endereco->>'cidade'), ''), nullif(btrim(s.endereco->>'uf'), '')),
    'caminho', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'numero', p.numero, 'nome', p.nome, 'telefone', p.telefone,
        'endereco', p.endereco, 'bairro', p.bairro, 'total', p.total, 'pagamento', p.pagamento,
        'troco', p.troco_para, 'observacao', p.observacao, 'saiuEm', p.saiu_em,
        -- 97: onde o cliente está, se ele mandou (o Maps e o Waze vão direto ao ponto).
        'local', p.localizacao,
        'itens', (select coalesce(jsonb_agg(jsonb_build_object('nome', i.nome, 'quantidade', i.quantidade)
                    order by i.ordem), '[]'::jsonb) from public.pedido_itens i where i.pedido_id = p.id))
        order by p.saiu_em, p.numero)
      from public.pedidos p
     where p.salao_id = l.salao_id and p.status = 'saiu' and p.tipo_entrega = 'entrega' and p.entregador = l.nome), '[]'::jsonb),
    'hoje', coalesce(public.contas_dos_entregadores(l.salao_id, v_hoje, v_hoje, l.nome)->0, jsonb_build_object(
        'entregador', l.nome, 'entregas', 0, 'dinheiro', 0, 'ganha', 0, 'saldo', 0)),
    'entregues', coalesce((select jsonb_agg(jsonb_build_object('numero', p.numero, 'bairro', p.bairro,
        'total', p.total, 'pagamento', p.pagamento, 'entregueEm', p.entregue_em) order by p.entregue_em desc)
      from public.pedidos p
     where p.salao_id = l.salao_id and p.status = 'entregue' and p.tipo_entrega = 'entrega' and p.entregador = l.nome
       and (p.entregue_em at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date = v_hoje), '[]'::jsonb));
end $$;
revoke all on function public.entregas_do_entregador(uuid) from public;
grant execute on function public.entregas_do_entregador(uuid) to anon, authenticated;

-- ── 5) A trava: sem a taxa, não aceita ──────────────────────────────────────
/* Vale para qualquer caminho que mude o status (a tela de sempre, o Quadro,
   a Simples, um script): o pedido de taxa a combinar só sai de "recebido"
   para "cancelado" enquanto a taxa não foi dita. */
create or replace function public.tg_taxa_antes_de_aceitar()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.taxa_a_combinar and new.taxa_combinada_em is null
     and old.status = 'recebido' and new.status not in ('recebido', 'cancelado') then
    raise exception 'Antes de aceitar, diga a taxa de entrega deste pedido (o bairro não está na lista).'
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
drop trigger if exists tg_taxa_antes_de_aceitar on public.pedidos;
create trigger tg_taxa_antes_de_aceitar
  before update of status on public.pedidos
  for each row execute function public.tg_taxa_antes_de_aceitar();

-- ── 6) O que o painel, o cliente e os avisos leem ───────────────────────────
create or replace function public.pecas_pedido(p_pedido uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'nome',    split_part(btrim(p.nome), ' ', 1),
    'empresa', s.nome,
    'numero',  p.numero::text,
    'total',   public.reais(p.total)
               || case when p.taxa_a_combinar and p.taxa_combinada_em is null
                       then ' + taxa de entrega a combinar' else '' end,
    'tempo',   coalesce(public.cfg_pedidos(p.salao_id)->>'tempo', 'em breve'),
    'modo',    case when p.tipo_entrega = 'entrega'
                    then 'entrega' || coalesce(' no bairro ' || nullif(btrim(p.bairro), ''), '')
                    when p.tipo_entrega = 'mesa' then 'na mesa ' || coalesce(p.mesa, '')
                    else 'retirada no balcão' end,
    'motivo',  coalesce(nullif(btrim(p.motivo), ''), 'não informado'),
    'itens',   (select count(*) from public.pedido_itens i where i.pedido_id = p.id))
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.id = p_pedido
$$;

create or replace function public.tg_push_pedido()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  -- Quem lançou foi a própria equipe (garçom na mesa, telefone, balcão):
  -- não há o que avisar a ela mesma.
  if coalesce(new.origem, 'link') <> 'link' then return null; end if;
  -- (81) O Pix online toca quando o pagamento cai: na troca de
  -- 'aguardando_pagamento' para 'recebido', e não ao nascer.
  if new.status = 'aguardando_pagamento' then return null; end if;
  if tg_op = 'UPDATE' and not (old.status = 'aguardando_pagamento' and new.status = 'recebido') then
    return null;
  end if;
  perform public.push_avisar(new.salao_id, public.push_quem_cuida(new.salao_id),
    'Pedido novo',
    coalesce(nullif(btrim(coalesce(new.nome, '')), ''), 'Cliente')
      || ' · R$ ' || replace(to_char(coalesce(new.total, 0), 'FM999990.00'), '.', ',')
      || case new.tipo_entrega when 'entrega' then ' · entrega'
                                 || case when new.taxa_a_combinar then ', taxa a combinar' else '' end
                               when 'mesa' then ' · mesa ' || coalesce(new.mesa, '')
                               else ' · retirada' end,
    './app.html#pedidos',
    'pedido:' || new.id);
  return null;
end $$;

create or replace function public.pedidos_da_loja(p_salao uuid, p_horas int default 24)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', p.id, 'numero', p.numero, 'status', p.status,
             'nome', p.nome, 'telefone', p.telefone, 'entrega', p.tipo_entrega,
             'endereco', p.endereco, 'bairro', p.bairro,
             'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
             'desconto', p.desconto, 'cupom', p.cupom_codigo, 'vendaErro', p.venda_erro,
             'origem', p.origem, 'mesa', p.mesa, 'entregador', p.entregador,
             'garcom', p.garcom_nome, 'conta', p.conta_id,
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'pagoOnline', p.pago_online, 'pagoEm', p.pago_em,
             -- 97: bairro fora da lista. A combinar até a casa dizer a taxa; e onde o cliente está.
             'taxaACombinar', p.taxa_a_combinar and p.taxa_combinada_em is null,
             'taxaCombinada', p.taxa_a_combinar and p.taxa_combinada_em is not null,
             'local', p.localizacao,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             -- 93: quem cancelou, quem autorizou (a senha de quem) e em que etapa.
             'canceladoPorNome', (select nullif(btrim(x.nome), '') from public.perfis x where x.id = p.cancelado_perfil),
             'autorizadoPorNome', case when p.cancelado_autorizou is distinct from p.cancelado_perfil
               then (select nullif(btrim(x.nome), '') from public.perfis x where x.id = p.cancelado_autorizou) end,
             'canceladoEtapa', p.cancelado_etapa,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'minutos', public.minutos_na_cozinha(p.status, p.aceito_em),
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'id', i.id, 'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'garcom', i.garcom_nome, 'observacao', i.observacao,
                         -- 92: o que foi escolhido, com o que saiu grátis e o que foi cobrado.
                         'opcoes', i.opcoes,
                         'tempo', i.tempo_preparo, 'pronto', i.pronto_em is not null,
                         'atrasado', public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))
                         order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       -- (81) O Pix online que ainda não caiu não é pedido para a cozinha.
       and p.status <> 'aguardando_pagamento'
       and not (p.pago_online and p.pago_em is null)
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;

create or replace function public.meu_pedido(p_token uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'numero', p.numero, 'status', p.status, 'criado_em', p.criado_em,
    'entrega', p.tipo_entrega, 'bairro', p.bairro,
    'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
    'desconto', p.desconto, 'cupom', p.cupom_codigo, 'mesa', p.mesa,
    'fidelidade', case when coalesce((public.cfg_pedidos(s.id)->'fidelidade'->>'ligado')::boolean, false)
                        and coalesce(p.telefone, '') <> '' then (
      select jsonb_build_object(
               'pedidos', (f->>'pedidos')::int, 'desconto', (f->>'desconto')::numeric,
               'faltam', (f->>'pedidos')::int - (x.entregues % (f->>'pedidos')::int),
               'temDesconto', x.entregues / (f->>'pedidos')::int > x.resgates)
        from (select public.cfg_pedidos(s.id)->'fidelidade' as f) ff,
             lateral (select count(*) filter (where q.status = 'entregue') as entregues,
                             count(*) filter (where q.cupom_codigo = 'FIDELIDADE' and q.status <> 'cancelado') as resgates
                        from public.pedidos q where q.salao_id = s.id and q.telefone = p.telefone) x) end,
    'pagamento', p.pagamento, 'troco', p.troco_para, 'motivo', p.motivo,
    'pixOnline', p.pago_online, 'pagoEm', p.pago_em, 'pixExpiraEm', p.pix_expira_em,
    -- 97: a taxa do bairro fora da lista, a combinar até a casa dizer o valor.
    'taxaACombinar', p.taxa_a_combinar and p.taxa_combinada_em is null,
    'taxaCombinada', p.taxa_a_combinar and p.taxa_combinada_em is not null,
    'cancelado_por', p.cancelado_por,
    'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                'observacao', i.observacao,
                -- 94: o que saiu grátis e o que foi cobrado (92), para o cliente também.
                'opcoes', i.opcoes) order by i.ordem), '[]'::jsonb)
                from public.pedido_itens i where i.pedido_id = p.id),
    'casa', s.nome, 'slug', s.slug, 'whatsapp', coalesce(s.whatsapp, s.telefone),
    'tempo', public.cfg_pedidos(s.id)->>'tempo')
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.token = p_token
$$;

revoke all on function public.cfg_pedidos(uuid) from public, anon, authenticated;
revoke all on function public.registrar_pedido(uuid, jsonb, text) from public, anon, authenticated;
revoke all on function public.pecas_pedido(uuid) from public, anon, authenticated;
revoke all on function public.pedidos_da_loja(uuid, int) from public, anon;
grant execute on function public.pedidos_da_loja(uuid, int) to authenticated;
revoke all on function public.meu_pedido(uuid) from public;
grant execute on function public.meu_pedido(uuid) to anon, authenticated;

-- ###########################################################################
-- ## 100_pix_recebido.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 100: PIX RECEBIDO (O PIX PELA CHAVE, CONFIRMADO PELA CASA)
--
-- "Quando copio a chave Pix e confirmo o pedido, tem algum atalho para dizer
-- que já foi pago?" O Pix online (81) se confirma sozinho, pelo Mercado
-- Pago. O Pix pela chave, não: o dinheiro cai no banco da casa e o sistema
-- não fica sabendo. O pedido seguia "Pix", o cliente seguia vendo a chave e
-- o entregador seguia sem saber se cobrava.
--
-- Agora a casa confere no banco e toca em "Pix recebido". O pedido fica
-- PAGO no painel (Lista, Quadro e Simples), na notinha e no WhatsApp; o
-- cliente vê "Pix recebido" no acompanhamento; o entregador vê "já pago".
-- Tocou sem querer: Desfazer.
--
--   1. marcar_pix_recebido(): a equipe marca (ou desmarca) o Pix pela chave.
--      Usa a mesma coluna do Pix online, pedidos.pago_em, com
--      pago_online = false: quem já lê pago_em (o painel, o cliente) passa a
--      ver o pago sem mudar nada. O Pix online não se marca nem se desmarca
--      à mão: quem confirma é o Mercado Pago;
--   2. entregas_do_entregador() (o do 97): diz se o pedido já está pago.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

-- ── 1) A casa marca o Pix que caiu ──────────────────────────────────────────
/* Qualquer um da equipe que cuida dos pedidos (é quem confere o banco e
   entrega). Só no Pix pela chave, e não no pedido cancelado. Marcar de novo
   não muda a hora; desmarcar volta o pedido a "Pix" e o cliente volta a ver
   a chave. */
create or replace function public.marcar_pix_recebido(p_pedido uuid, p_recebido boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  if coalesce(v.pago_online, false) then
    raise exception 'Este é Pix online: quem confirma é o Mercado Pago.' using errcode = 'check_violation';
  end if;
  if v.pagamento <> 'pix' then
    raise exception 'Este pedido não é no Pix.' using errcode = 'check_violation';
  end if;
  if v.status = 'cancelado' then
    raise exception 'Este pedido foi cancelado.' using errcode = 'check_violation';
  end if;
  if coalesce(p_recebido, true) then
    update public.pedidos set pago_em = coalesce(pago_em, now()) where id = v.id
      returning pago_em into v.pago_em;
  else
    update public.pedidos set pago_em = null where id = v.id;
    v.pago_em := null;
  end if;
  return jsonb_build_object('ok', true, 'pagoEm', v.pago_em);
end $$;
revoke all on function public.marcar_pix_recebido(uuid, boolean) from public, anon;
grant execute on function public.marcar_pix_recebido(uuid, boolean) to authenticated;

-- ── 2) O entregador sabe que já está pago ───────────────────────────────────
/* O mesmo do 97, com 'pago': o Pix online que caiu e o Pix pela chave que a
   casa marcou. No link do entregador, "Pix: já pago. Não cobre nada." */
create or replace function public.entregas_do_entregador(p_token uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l public.entregador_links; s public.saloes; v_hoje date;
begin
  l := public.entregador_do_link(p_token);
  if l.salao_id is null then return jsonb_build_object('ok', false); end if;
  select * into s from public.saloes where id = l.salao_id;
  v_hoje := (now() at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date;
  return jsonb_build_object(
    'ok', true, 'entregador', l.nome, 'casa', s.nome,
    'telefoneCasa', coalesce(s.whatsapp, s.telefone),
    'cidade', concat_ws(' - ', nullif(btrim(s.endereco->>'cidade'), ''), nullif(btrim(s.endereco->>'uf'), '')),
    'caminho', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'numero', p.numero, 'nome', p.nome, 'telefone', p.telefone,
        'endereco', p.endereco, 'bairro', p.bairro, 'total', p.total, 'pagamento', p.pagamento,
        'troco', p.troco_para, 'observacao', p.observacao, 'saiuEm', p.saiu_em,
        -- 97: onde o cliente está, se ele mandou (o Maps e o Waze vão direto ao ponto).
        'local', p.localizacao,
        -- 100: já pago (o Pix online que caiu, ou o Pix pela chave que a casa marcou).
        'pago', p.pago_em is not null,
        'itens', (select coalesce(jsonb_agg(jsonb_build_object('nome', i.nome, 'quantidade', i.quantidade)
                    order by i.ordem), '[]'::jsonb) from public.pedido_itens i where i.pedido_id = p.id))
        order by p.saiu_em, p.numero)
      from public.pedidos p
     where p.salao_id = l.salao_id and p.status = 'saiu' and p.tipo_entrega = 'entrega' and p.entregador = l.nome), '[]'::jsonb),
    'hoje', coalesce(public.contas_dos_entregadores(l.salao_id, v_hoje, v_hoje, l.nome)->0, jsonb_build_object(
        'entregador', l.nome, 'entregas', 0, 'dinheiro', 0, 'ganha', 0, 'saldo', 0)),
    'entregues', coalesce((select jsonb_agg(jsonb_build_object('numero', p.numero, 'bairro', p.bairro,
        'total', p.total, 'pagamento', p.pagamento, 'entregueEm', p.entregue_em) order by p.entregue_em desc)
      from public.pedidos p
     where p.salao_id = l.salao_id and p.status = 'entregue' and p.tipo_entrega = 'entrega' and p.entregador = l.nome
       and (p.entregue_em at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date = v_hoje), '[]'::jsonb));
end $$;
revoke all on function public.entregas_do_entregador(uuid) from public;
grant execute on function public.entregas_do_entregador(uuid) to anon, authenticated;

-- ###########################################################################
-- ## 101_whatsapp_loja.sql
-- ###########################################################################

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

-- ###########################################################################
-- ## 102_whatsapp_completo.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 102: o aviso do WhatsApp da lanchonete com o pedido COMPLETO
--
-- "Funcionou, porém vem resumido... tem que ter todas as informações: que
-- lanche, valores e todos os detalhes, como o pedido. E demorou para chegar."
--
-- 1) A mensagem completa. Três modelos novos na conta de cada casa conectada
--    (o servidor cria: _wa/loja.js), com os itens, o endereço, o pagamento, o
--    total e a previsão, e o botão "Acompanhar o pedido":
--      pedido aceito        pedihub_pedido_completo   (8 valores + botão)
--      saiu para entrega    pedihub_pedido_saiu       (6 valores + botão)
--      pronto para retirar  pedihub_pedido_retirar    (6 valores)
--    O cancelado continua o de antes (101).
--
--    ⚠ A Meta NÃO aceita quebra de linha dentro de um valor: os itens vão um
--    depois do outro, separados por " · ", e o botão abre o pedido inteiro.
--
--    O curto de antes continua na linha da fila (modelo e variaveis): enquanto
--    a Meta não aprova o modelo novo, o servidor manda o curto. Nada fica sem
--    aviso na troca.
--
-- 2) Sem demora. A fila da casa aceita o estabelecimento (p_salao): o painel
--    pede o envio na hora em que a lanchonete toca no botão, sem esperar a
--    volta do despertador. O despertador continua, para o que sobrar.
--
-- Os valores são montados NA HORA DO ENVIO, e não quando o aviso entra na
-- fila: o entregador escolhido depois do aceite já sai no "saiu para entrega".
--
-- Pode rodar mais de uma vez. Precisa do 101.
-- ===========================================================================

-- ── 1) As peças da mensagem completa ────────────────────────────────────────

/* O nome do item como o cliente leu no cardápio, numa linha só. O banco grava
   "Milk-shake — Sabor: Morango" (ou com " · " entre os grupos): vira
   "Milk-shake, Sabor: Morango", com os grupos separados por "; " (o " · "
   fica para separar um item do outro). */
create or replace function public.nome_do_item_no_aviso(p_nome text)
returns text language sql immutable set search_path = public as $$
  select case
    when position(' — ' in n) > 0
      then split_part(n, ' — ', 1) || ', '
           || replace(substr(n, position(' — ' in n) + 3), ' · ', '; ')
    when position(' · ' in n) > 0 and position(': ' in substr(n, position(' · ' in n))) > 0
      then split_part(n, ' · ', 1) || ', '
           || replace(substr(n, position(' · ' in n) + 3), ' · ', '; ')
    else n
  end
  from (select btrim(coalesce(p_nome, '')) as n) x
$$;

/* Os itens, um depois do outro: "1x X-Salada, obs.: sem cebola (R$ 22,00) ·
   1x Milk-shake, Sabor: Morango (R$ 18,00)". Com muitos itens, para antes de
   passar do tamanho que a Meta aceita e diz quantos faltam (o botão mostra
   todos). A observação do pedido vai no fim. */
create or replace function public.itens_do_aviso(p_pedido uuid)
returns text language plpgsql stable security definer set search_path = public as $$
declare
  r record;
  v_out text := '';
  v_um text;
  v_resto int := 0;
  v_obs text;
  v_teto int;
begin
  /* A observação do pedido vai no fim e não pode ser cortada: o espaço dela
     sai do espaço dos itens. */
  select nullif(btrim(regexp_replace(coalesce(p.observacao, ''), '\s+', ' ', 'g')), '') into v_obs
    from public.pedidos p where p.id = p_pedido;
  v_obs := left(v_obs, 200);
  v_teto := 640 - coalesce(length(' · Obs. do pedido: ' || v_obs), 0);
  for r in
    select i.quantidade, i.nome, i.preco, nullif(btrim(coalesce(i.observacao, '')), '') as obs
      from public.pedido_itens i
     where i.pedido_id = p_pedido
     order by i.ordem nulls last, i.id
  loop
    v_um := coalesce(r.quantidade, 1) || 'x ' || public.nome_do_item_no_aviso(r.nome)
         || coalesce(', obs.: ' || r.obs, '')
         || ' (' || case when coalesce(r.preco, 0) * coalesce(r.quantidade, 1) = 0 then 'grátis'
                         else public.reais(r.preco * coalesce(r.quantidade, 1)) end || ')';
    if v_resto > 0 or length(v_out) + length(v_um) > v_teto then
      v_resto := v_resto + 1;
    else
      v_out := v_out || case when v_out = '' then '' else ' · ' end || v_um;
    end if;
  end loop;
  if v_resto > 0 then
    v_out := v_out || ' · e mais ' || v_resto
          || case when v_resto = 1 then ' item' else ' itens' end || ' (veja no botão)';
  end if;
  if v_obs is not null then
    v_out := v_out || case when v_out = '' then '' else ' · ' end || 'Obs. do pedido: ' || v_obs;
  end if;
  return nullif(v_out, '');
end $$;

/* Onde: "Entrega: Rua das Flores, 120 · ap 3 · Cidade Nova", "Retirada:
   Rua Principal, 45 · Centro" (o endereço da casa), ou "Mesa 4". No "saiu
   para entrega", o entregador vai junto. O endereço da casa pode ser o
   formato antigo (uma linha só, texto). */
create or replace function public.local_do_aviso(p_pedido uuid, p_tipo text)
returns text language sql stable security definer set search_path = public as $$
  select case
    when p.tipo_entrega = 'entrega' then
      'Entrega: ' || coalesce(nullif(concat_ws(' · ',
          nullif(concat_ws(', ', nullif(btrim(p.endereco->>'rua'), ''), nullif(btrim(p.endereco->>'numero'), '')), ''),
          nullif(btrim(p.endereco->>'complemento'), ''),
          coalesce(nullif(btrim(p.endereco->>'bairro'), ''), nullif(btrim(p.bairro), ''))), ''),
        'no endereço combinado')
      || case when p_tipo = 'pedido_a_caminho' and nullif(btrim(coalesce(p.entregador, '')), '') is not null
              then ' · entregador ' || btrim(p.entregador) else '' end
    when p.tipo_entrega = 'mesa' then coalesce('Mesa ' || nullif(btrim(p.mesa), ''), 'Na mesa')
    else coalesce(
      case when p_tipo = 'pedido_pronto' then 'Retirar em: ' else 'Retirada: ' end
      || nullif(case when jsonb_typeof(s.endereco) = 'string' then btrim(s.endereco #>> '{}')
                              when jsonb_typeof(s.endereco) = 'object' then concat_ws(' · ',
          nullif(concat_ws(' · ',
            nullif(concat_ws(', ', nullif(btrim(s.endereco->>'logradouro'), ''), nullif(btrim(s.endereco->>'numero'), '')), ''),
            nullif(btrim(s.endereco->>'complemento'), '')), ''),
          nullif(concat_ws(' · ', nullif(btrim(s.endereco->>'bairro'), ''),
            nullif(concat_ws('/', nullif(btrim(s.endereco->>'cidade'), ''), nullif(btrim(s.endereco->>'uf'), '')), '')), ''))
                         end, ''),
      -- A casa sem endereço no cadastro.
      case when p_tipo = 'pedido_pronto' then 'Retirar no balcão' else 'Retirada no balcão' end)
  end
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.id = p_pedido
$$;

/* Como paga: "Pix, já pago", "Pix, chave: ...", "Dinheiro, troco para
   R$ 50,00", "Cartão de débito". A chave Pix só sai se a casa tem Pix e o
   pedido ainda não foi pago, para o cliente pagar antes de o entregador
   chegar (a mesma regra do aviso pelo botão). */
create or replace function public.pagamento_do_aviso(p_pedido uuid)
returns text language sql stable security definer set search_path = public as $$
  select case
    when coalesce(p.pago_online, false) or p.pago_em is not null then 'Pix, já pago'
    when p.pagamento = 'pix' then 'Pix'
         || coalesce(', chave: ' || nullif(btrim(coalesce(s.cfg->'pagamentos'->>'pix', '')), ''), '')
    when p.pagamento = 'dinheiro' then 'Dinheiro'
         || case when coalesce(p.troco_para, 0) > 0 then ', troco para ' || public.reais(p.troco_para) else '' end
    when p.pagamento = 'debito'  then 'Cartão de débito'
    when p.pagamento = 'credito' then 'Cartão de crédito'
    when p.pagamento = 'cartao'  then 'Cartão'
    when p.pagamento = 'na_mesa' then 'Na mesa, no fim'
    else coalesce(nullif(btrim(coalesce(p.pagamento, '')), ''), 'a combinar')
  end
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.id = p_pedido
$$;

/* O total, com o que entra nele: "R$ 45,00 (com R$ 5,00 de entrega)",
   "R$ 40,00 + taxa de entrega a combinar", "R$ 38,00 (com R$ 5,00 de
   entrega e R$ 2,00 de desconto)". */
create or replace function public.total_do_aviso(p_pedido uuid, p_detalhe boolean default true)
returns text language sql stable security definer set search_path = public as $$
  select public.reais(p.total)
    || case when p.taxa_a_combinar and p.taxa_combinada_em is null then ' + taxa de entrega a combinar' else '' end
    || case when not p_detalhe then ''
            else coalesce(' (com ' || nullif(concat_ws(' e ',
                   case when p.tipo_entrega = 'entrega' and coalesce(p.taxa_entrega, 0) > 0
                             and not (p.taxa_a_combinar and p.taxa_combinada_em is null)
                        then public.reais(p.taxa_entrega) || ' de entrega' end,
                   case when coalesce(p.desconto, 0) > 0 then public.reais(p.desconto) || ' de desconto' end), '') || ')', '')
       end
  from public.pedidos p where p.id = p_pedido
$$;

/* O aviso completo de um pedido: { modelo, variaveis, botao }. A ordem das
   variáveis é o contrato com o texto dos modelos (MODELOS em _wa/loja.js).
   `botao` é o código do pedido, que completa o endereço do botão
   "Acompanhar o pedido" (cardapio.html?pedido=<código>). Tipo sem modelo
   completo (o cancelado): null, e sai o de antes. */
create or replace function public.aviso_completo(p_pedido uuid, p_tipo text)
returns jsonb language sql stable security definer set search_path = public as $$
  select case p_tipo
    when 'pedido_confirmado' then jsonb_build_object(
      'modelo', 'pedihub_pedido_completo',
      'variaveis', jsonb_build_array(
        public.variavel_limpa(c.primeiro), public.variavel_limpa(p.numero::text), public.variavel_limpa(s.nome),
        public.variavel_limpa(public.itens_do_aviso(p.id), 700),
        public.variavel_limpa(public.local_do_aviso(p.id, p_tipo), 200),
        public.variavel_limpa(public.pagamento_do_aviso(p.id), 140),
        public.variavel_limpa(public.total_do_aviso(p.id), 140),
        public.variavel_limpa(coalesce(public.cfg_pedidos(p.salao_id)->>'tempo', 'em breve'), 60)),
      'botao', p.token::text)
    when 'pedido_a_caminho' then jsonb_build_object(
      'modelo', 'pedihub_pedido_saiu',
      'variaveis', jsonb_build_array(
        public.variavel_limpa(c.primeiro), public.variavel_limpa(p.numero::text), public.variavel_limpa(s.nome),
        public.variavel_limpa(public.local_do_aviso(p.id, p_tipo), 200),
        public.variavel_limpa(public.total_do_aviso(p.id, false), 140),
        public.variavel_limpa(public.pagamento_do_aviso(p.id), 140)),
      'botao', p.token::text)
    when 'pedido_pronto' then jsonb_build_object(
      'modelo', 'pedihub_pedido_retirar',
      'variaveis', jsonb_build_array(
        public.variavel_limpa(c.primeiro), public.variavel_limpa(p.numero::text), public.variavel_limpa(s.nome),
        public.variavel_limpa(public.local_do_aviso(p.id, p_tipo), 200),
        public.variavel_limpa(public.total_do_aviso(p.id, false), 140),
        public.variavel_limpa(public.pagamento_do_aviso(p.id), 140)))
  end
  from public.pedidos p
  join public.saloes s on s.id = p.salao_id
  cross join lateral (select coalesce(nullif(split_part(btrim(coalesce(p.nome, '')), ' ', 1), ''), 'cliente') as primeiro) c
  -- Sem o código do pedido não há botão: sai o aviso de antes.
  where p.id = p_pedido and (p.token is not null or p_tipo = 'pedido_pronto')
$$;

-- ── 2) A fila da casa: o aviso completo, e uma casa só quando o painel pede ─
/* A mesma do 101, com três colunas a mais (a conta, os modelos que a casa já
   tem e o aviso completo) e o filtro por casa. A assinatura muda: a antiga
   sai antes. O despertador chama sem p_salao (todas as casas); o painel, com. */
drop function if exists public.notificacao_proxima_loja(int);
create or replace function public.notificacao_proxima_loja(p_lote int default 1, p_salao uuid default null)
returns table (id uuid, salao_id uuid, destino text, corpo text, tipo text,
               modelo text, variaveis jsonb, phone_id text, token text,
               waba_id text, modelos jsonb, completo jsonb)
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
       and (p_salao is null or n.salao_id = p_salao)
     order by n.quando
     limit greatest(1, p_lote)
     for update of n skip locked)
  update public.notificacoes n
     set status = 'enviando', tentativas = n.tentativas + 1,
         proxima_em = now() + interval '10 minutes', pela_loja = true
    from alvo, public.whatsapp_lojas w
   where n.id = alvo.id and w.salao_id = n.salao_id
  returning n.id, n.salao_id, n.destino, n.corpo, n.tipo, n.modelo, n.variaveis, w.phone_id, w.token,
            w.waba_id, w.modelos,
            case when n.pedido_id is not null then public.aviso_completo(n.pedido_id, n.tipo) end;
end $$;

-- ── As portas ───────────────────────────────────────────────────────────────
revoke all on function public.nome_do_item_no_aviso(text) from public, anon, authenticated;
revoke all on function public.itens_do_aviso(uuid) from public, anon, authenticated;
revoke all on function public.local_do_aviso(uuid, text) from public, anon, authenticated;
revoke all on function public.pagamento_do_aviso(uuid) from public, anon, authenticated;
revoke all on function public.total_do_aviso(uuid, boolean) from public, anon, authenticated;
revoke all on function public.aviso_completo(uuid, text) from public, anon, authenticated;
revoke all on function public.notificacao_proxima_loja(int, uuid) from public, anon, authenticated;
grant execute on function public.aviso_completo(uuid, text) to service_role;
grant execute on function public.notificacao_proxima_loja(int, uuid) to service_role;
