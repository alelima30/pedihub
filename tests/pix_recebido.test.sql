-- ===========================================================================
-- PediHub — Pix recebido: o Pix pela chave, confirmado pela casa (100)
--
-- "Quando copio a chave Pix e confirmo o pedido, tem algum atalho para dizer
-- que já foi pago?"
--   1. a equipe da casa marca: o pedido fica pago (pago_em), o painel e o
--      cliente leem; marcar de novo não muda a hora;
--   2. Desfazer: volta a "Pix", e o cliente volta a ver a chave;
--   3. só a equipe DA casa; o cliente (anônimo) e outra casa, não;
--   4. só no Pix pela chave: não no dinheiro, não no Pix online (quem
--      confirma é o Mercado Pago), não no pedido cancelado;
--   5. o entregador vê que já está pago.
-- ===========================================================================
\set ON_ERROR_STOP on

insert into auth.users (id) values ('a1000000-0000-0000-0000-00000000000a'), ('a1000000-0000-0000-0000-00000000000b'),
  ('a1000000-0000-0000-0000-00000000000c');
insert into public.perfis (id, nome, telefone) values
  ('a1000000-0000-0000-0000-00000000000a', 'Dona Rê', '+5511961000001'),
  ('a1000000-0000-0000-0000-00000000000b', 'Caixa Duda', '+5511961000002'),
  ('a1000000-0000-0000-0000-00000000000c', 'Dono de Outra', '+5511961000003')
on conflict (id) do update set nome = excluded.nome, telefone = excluded.telefone;
insert into public.saloes (id, slug, nome, status, fuso, cfg) values
  ('51000000-0000-0000-0000-00000000000a', 'lanche-100', 'Lanche do 100', 'ativo', 'America/Sao_Paulo',
   '{"pedidos":{"taxas":[{"bairro":"Centro","taxa":5}],"entregadores":["Beto"]},"pagamentos":{"formas":["pix","dinheiro"],"pix":"11961000001"}}'),
  ('51000000-0000-0000-0000-00000000000b', 'outra-100', 'Outra do 100', 'ativo', 'America/Sao_Paulo', '{}');
insert into public.assinaturas (salao_id, plano, status, vence_em) values
  ('51000000-0000-0000-0000-00000000000a', 'individual', 'ativa', current_date + 20),
  ('51000000-0000-0000-0000-00000000000b', 'individual', 'ativa', current_date + 20)
on conflict (salao_id) do update set plano = excluded.plano, status = excluded.status, vence_em = excluded.vence_em;
insert into public.vinculos (perfil_id, salao_id, papel, status) values
  ('a1000000-0000-0000-0000-00000000000a', '51000000-0000-0000-0000-00000000000a', 'dono', 'ativo'),
  ('a1000000-0000-0000-0000-00000000000b', '51000000-0000-0000-0000-00000000000a', 'recepcao', 'ativo'),
  ('a1000000-0000-0000-0000-00000000000c', '51000000-0000-0000-0000-00000000000b', 'dono', 'ativo');
insert into public.produtos (id, salao_id, nome, preco, ativo, venda_online, preco_visivel) values
  ('51010000-0000-0000-0000-0000000000b1', '51000000-0000-0000-0000-00000000000a', 'X-Tudo', 30, true, true, true);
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
-- Em plpgsql: o select do id roda depois do pedido, e enxerga a linha nova.
create or replace function t_pedir(p_pagamento text) returns uuid language plpgsql as $$
declare r jsonb; v uuid;
begin
  r := t_como(null, format('select public.fazer_pedido(%L, %L::jsonb)', 'lanche-100',
       jsonb_build_object('nome', 'Joana Lima', 'telefone', '11977002' || lpad((random() * 999)::int::text, 3, '0'),
         'entrega', 'entrega', 'pagamento', p_pagamento,
         'endereco', jsonb_build_object('rua', 'Rua das Flores', 'numero', '45', 'bairro', 'Centro'),
         'itens', jsonb_build_array(jsonb_build_object('produto', '51010000-0000-0000-0000-0000000000b1', 'quantidade', 2)))::text));
  select id into v from public.pedidos where salao_id = '51000000-0000-0000-0000-00000000000a' and numero = (r ->> 'numero')::int;
  return v;
end $$;
create or replace function t_marcar(p_quem text, p_pedido uuid, p_recebido boolean default true) returns jsonb language sql as $$
  select t_como(case when p_quem is null then null else ('a1000000-0000-0000-0000-00000000000' || p_quem)::uuid end,
    format('select public.marcar_pix_recebido(%L::uuid, %L::boolean)', p_pedido, p_recebido))
$$;
create or replace function t_mudar(p_pedido uuid, p_status text, p_motivo text default null) returns jsonb language sql as $$
  select t_como('a1000000-0000-0000-0000-00000000000a',
    format('select public.mudar_status_pedido(%L::uuid, %L, %L)', p_pedido, p_status, p_motivo))
$$;
create or replace function t_loja(p_pedido uuid) returns jsonb language sql as $$
  select x from jsonb_array_elements(t_como('a1000000-0000-0000-0000-00000000000a',
    $q$select public.pedidos_da_loja('51000000-0000-0000-0000-00000000000a')$q$)) x
   where x->>'id' = p_pedido::text
$$;
create or replace function t_meu(p_pedido uuid) returns jsonb language sql as $$
  select t_como(null, format('select public.meu_pedido(%L::uuid)', (select token from public.pedidos where id = p_pedido)))
$$;

\echo ''
\echo '1. A casa marca o Pix que caiu'
select t_pedir('pix') as p1 \gset
select t_texto('o pedido nasce sem pago, no painel e para o cliente',
  coalesce(t_loja(:'p1')->>'pagoEm', 'null') || ' · ' || coalesce(t_meu(:'p1')->>'pagoEm', 'null'), 'null · null');
select t_marcar('b', :'p1') as r1 \gset
select t_texto('a recepção marca: ok, com a hora', (:'r1'::jsonb->>'ok') || ' · ' || ((:'r1'::jsonb->>'pagoEm') is not null), 'true · true');
select t_texto('gravado: pago_em, e continua sem ser Pix online',
  (select (pago_em is not null) || ' · ' || pago_online || ' · ' || pagamento from public.pedidos where id = :'p1'), 'true · false · pix');
select t_verdade('o painel lê o pago (pagoEm), sem pagoOnline',
  t_loja(:'p1')->>'pagoEm' is not null and t_loja(:'p1')->>'pagoOnline' = 'false');
select t_verdade('o cliente lê o pago no acompanhamento', t_meu(:'p1')->>'pagoEm' is not null);
select pago_em as hora1 from public.pedidos where id = :'p1' \gset
select pg_sleep(0.05);
select t_marcar('a', :'p1') as r2 \gset
select t_texto('marcar de novo não muda a hora', (select pago_em::text from public.pedidos where id = :'p1'), :'hora1');

\echo ''
\echo '2. Desfazer'
select t_marcar('a', :'p1', false) as r3 \gset
select t_texto('volta a "Pix": sem pago, no painel e para o cliente',
  (:'r3'::jsonb->>'ok') || ' · ' || coalesce(t_loja(:'p1')->>'pagoEm', 'null') || ' · ' || coalesce(t_meu(:'p1')->>'pagoEm', 'null'),
  'true · null · null');

\echo ''
\echo '3. Só a equipe da casa'
select t_texto('o cliente (anônimo) não marca', erro_de(format($$select t_marcar(null, %L::uuid)$$, :'p1')),
  'permission denied for function marcar_pix_recebido');
select t_texto('o dono de outra casa não marca', erro_de(format($$select t_marcar('c', %L::uuid)$$, :'p1')),
  'Sem permissão neste estabelecimento.');
select t_texto('pedido que não existe: sem permissão (não conta que não existe)',
  erro_de($$select t_marcar('a', '00000000-0000-0000-0000-000000000000'::uuid)$$), 'Sem permissão neste estabelecimento.');
select t_verdade('e nada mudou', (select pago_em is null from public.pedidos where id = :'p1'));

\echo ''
\echo '4. Só no Pix pela chave'
select t_pedir('dinheiro') as p2 \gset
select t_texto('no dinheiro, não', erro_de(format($$select t_marcar('a', %L::uuid)$$, :'p2')), 'Este pedido não é no Pix.');
update public.pedidos set pago_online = true, pago_em = now() where id = :'p2';
update public.pedidos set pagamento = 'pix' where id = :'p2';
select t_texto('no Pix online, não (nem marcar)', erro_de(format($$select t_marcar('a', %L::uuid)$$, :'p2')),
  'Este é Pix online: quem confirma é o Mercado Pago.');
select t_texto('nem desfazer', erro_de(format($$select t_marcar('a', %L::uuid, false)$$, :'p2')),
  'Este é Pix online: quem confirma é o Mercado Pago.');
select t_verdade('e o Pix online continua pago', (select pago_em is not null from public.pedidos where id = :'p2'));
select t_pedir('pix') as p3 \gset
select t_mudar(:'p3', 'cancelado', 'Cliente desistiu') as x \gset
select t_texto('no pedido cancelado, não', erro_de(format($$select t_marcar('a', %L::uuid)$$, :'p3')), 'Este pedido foi cancelado.');

\echo ''
\echo '5. O entregador vê que já está pago'
select t_pedir('pix') as p4 \gset
select t_pedir('pix') as p5 \gset
select t_mudar(:'p4', 'em_preparo') as x \gset
select t_mudar(:'p5', 'em_preparo') as x \gset
update public.pedidos set entregador = 'Beto' where id in (:'p4', :'p5');
select t_mudar(:'p4', 'saiu') as x \gset
select t_mudar(:'p5', 'saiu') as x \gset
select t_marcar('b', :'p4') as x \gset
insert into public.entregador_links (salao_id, nome) values ('51000000-0000-0000-0000-00000000000a', 'Beto');
select token as tk from public.entregador_links where nome = 'Beto' and salao_id = '51000000-0000-0000-0000-00000000000a' \gset
select t_texto('o pedido marcado vem "pago"; o outro, não',
  (select string_agg((x->>'id' = :'p4') || ':' || (x->>'pago'), ' ' order by x->>'id' = :'p4' desc)
     from jsonb_array_elements(t_como(null, format('select public.entregas_do_entregador(%L::uuid)', :'tk'))->'caminho') x),
  'true:true false:false');
select t_texto('e o entregador ainda recebe a localização (o 97 continua valendo)',
  (position('localizacao' in pg_get_functiondef('public.entregas_do_entregador(uuid)'::regprocedure)) > 0)::text, 'true');
select t_marcar('b', :'p4') as x \gset
select t_mudar(:'p4', 'entregue') as x \gset
select t_texto('entregue, ainda dá para marcar e desfazer (o cliente pagou depois)',
  (t_marcar('a', :'p4', false)->>'ok') || ' · ' || (t_marcar('a', :'p4')->>'ok'), 'true · true');

\echo ''
\echo 'Pix recebido: tudo certo.'
