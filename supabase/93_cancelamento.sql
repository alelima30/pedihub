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
