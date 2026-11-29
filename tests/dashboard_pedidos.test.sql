-- ===========================================================================
-- PediHub — o Dashboard conta pedidos (89_dashboard_pedidos)
--
-- "O Dashboard tem algo de agendamento: tire agendamento e coloque pedidos."
--   1. pendentes = pedidos esperando aceitar (o Pix online que não caiu, não);
--   2. hoje = os pedidos de hoje: quantos, quantos ainda andam e quanto já foi
--      entregue; o de ontem e o cancelado ficam de fora;
--   3. o que mais vende = os itens do cardápio, em QUANTIDADE, das vendas
--      fechadas.
-- ===========================================================================
\set ON_ERROR_STOP on
\ir ../supabase/66_planos_pedihub.sql
\ir ../supabase/89_dashboard_pedidos.sql

insert into auth.users (id) values ('a8900000-0000-0000-0000-00000000000a');
insert into public.perfis (id, nome, telefone) values
  ('a8900000-0000-0000-0000-00000000000a', 'Dona Dash', '+5511970008901') on conflict (id) do nothing;
insert into public.saloes (id, slug, nome, status, fuso, tipo) values
  ('58900000-0000-0000-0000-00000000000a', 'dash-89', 'Lanchonete Dash', 'ativo', 'America/Sao_Paulo', 'restaurante');
insert into public.vinculos (perfil_id, salao_id, papel, status) values
  ('a8900000-0000-0000-0000-00000000000a', '58900000-0000-0000-0000-00000000000a', 'dono', 'ativo');
insert into public.assinaturas (salao_id, plano, status, vence_em) values
  ('58900000-0000-0000-0000-00000000000a', 'individual', 'ativa', current_date + 20)
on conflict (salao_id) do update set plano = excluded.plano, status = excluded.status, vence_em = excluded.vence_em;
insert into public.produtos (id, salao_id, nome, preco, ativo) values
  ('58910000-0000-0000-0000-0000000000b1', '58900000-0000-0000-0000-00000000000a', 'X-Bacon', 30, true),
  ('58910000-0000-0000-0000-0000000000b2', '58900000-0000-0000-0000-00000000000a', 'Refri', 6, true);
grant usage on schema auth to anon, authenticated;

create or replace function t_como(p_quem uuid, p_sql text) returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_quem::text, ''), true);
  if p_quem is null then set local role anon; else set local role authenticated; end if;
  execute p_sql into r;
  reset role;
  return r;
end $$;
create or replace function t_painel() returns jsonb language sql as $$
  select t_como('a8900000-0000-0000-0000-00000000000a',
                $q$select public.painel_grafico('58900000-0000-0000-0000-00000000000a')$q$)
$$;
create or replace function t_ped(n int, st text, total numeric, quando timestamptz,
                                 pix boolean default false) returns void language sql as $$
  insert into public.pedidos (salao_id, numero, nome, telefone, tipo_entrega,
                              subtotal, taxa_entrega, total, pagamento, status, criado_em, pago_online)
  values ('58900000-0000-0000-0000-00000000000a', n, 'Cliente', '5511966000000', 'retirada',
          total, 0, total, 'pix', st, quando, pix)
$$;

-- Hoje: 2 esperando (+1 Pix online que não caiu), 1 em preparo, 1 entregue de R$ 36,
-- 1 cancelado. Ontem: 1 esperando (velho) — conta nos pendentes, não no hoje.
select t_ped(1, 'recebido',   30, now());
select t_ped(2, 'recebido',   30, now());
select t_ped(3, 'recebido',   30, now(), true);
select t_ped(4, 'em_preparo', 30, now());
select t_ped(5, 'entregue',   36, now());
select t_ped(6, 'cancelado',  30, now());
select t_ped(7, 'recebido',   30, now() - interval '1 day 2 hours');

\echo ''
\echo '1. Pedidos esperando'
select t_igual('três esperando aceitar (o Pix online que não caiu fica fora)',
  (t_painel() ->> 'pendentes')::bigint, 3);

\echo ''
\echo '2. Os pedidos de hoje'
select t_igual('quatro pedidos hoje (o cancelado, o Pix que não caiu e o de ontem, não)',
  (t_painel() ->> 'hojePedidos')::bigint, 4);
select t_igual('três ainda andando (dois esperando e um em preparo)',
  (t_painel() ->> 'hojeRestam')::bigint, 3);
select t_texto('R$ 36 já entregue hoje', t_painel() ->> 'hojeValor', '36.00');

\echo ''
\echo '3. O que mais vende: os itens do cardápio, em quantidade'
do $v$
declare c uuid; cl uuid;
begin
  insert into public.clientes (salao_id, nome) values ('58900000-0000-0000-0000-00000000000a', 'Ana') returning id into cl;
  insert into public.comandas (salao_id, cliente_id) values ('58900000-0000-0000-0000-00000000000a', cl) returning id into c;
  insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit) values
    (c, 'produto', '58910000-0000-0000-0000-0000000000b1', 'X-Bacon', 3, 30),
    (c, 'produto', '58910000-0000-0000-0000-0000000000b2', 'Refri', 2, 6);
  insert into public.pagamentos (comanda_id, forma, valor) values (c, 'dinheiro', 102);
  update public.comandas set status = 'fechada' where id = c;
end $v$;
select t_texto('o X-Bacon na frente, com 3 vendidos e R$ 90',
  (select (x ->> 'nome') || ' ' || (x ->> 'qtd') || ' ' || (x ->> 'valor')
     from jsonb_array_elements(t_painel() -> 'topServicos') x limit 1),
  'X-Bacon 3 90.00');
select t_igual('e o Refri em segundo',
  (select count(*) from jsonb_array_elements(t_painel() -> 'topServicos') x where x ->> 'nome' = 'Refri'), 1);
