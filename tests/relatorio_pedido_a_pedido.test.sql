-- ===========================================================================
-- PediHub — o relatório pedido a pedido e o resumo de cada cliente (95)
--
-- "No relatório precisamos conseguir filtrar e exportar como eu quiser."
--   1. a lista do período, pelo dia em que o pedido foi FEITO, no fuso da casa;
--   2. fora o que não é pedido de verdade (Pix online que não caiu);
--   3. cada pedido com os itens e a categoria de cada um;
--   4. só dono e quem administra; datas conferidas;
--   5. o resumo de cada ficha de Clientes, pelo WhatsApp; o "gastou" só para a gestão.
-- ===========================================================================
\set ON_ERROR_STOP on
insert into auth.users (id) values ('a9500000-0000-0000-0000-00000000000a'),
  ('a9500000-0000-0000-0000-00000000000b'), ('a9500000-0000-0000-0000-00000000000c');
insert into public.perfis (id, nome, telefone) values
  ('a9500000-0000-0000-0000-00000000000a', 'Dono 95', '+5511969500001'),
  ('a9500000-0000-0000-0000-00000000000b', 'Caixa 95', '+5511969500002'),
  ('a9500000-0000-0000-0000-00000000000c', 'Garçom 95', '+5511969500003')
on conflict (id) do update set nome = excluded.nome, telefone = excluded.telefone;
insert into public.saloes (id, slug, nome, status, fuso) values
  ('59500000-0000-0000-0000-00000000000a', 'lanche-95', 'Lanche do 95', 'ativo', 'America/Sao_Paulo');
-- Um plano pago: sem ele, o limite de itens do cardápio (módulos) recusa o X-Burger.
insert into public.assinaturas (salao_id, plano, status, vence_em) values
  ('59500000-0000-0000-0000-00000000000a', 'individual', 'ativa', current_date + 20)
on conflict (salao_id) do update set plano = excluded.plano, status = excluded.status, vence_em = excluded.vence_em;
insert into public.vinculos (perfil_id, salao_id, papel, status) values
  ('a9500000-0000-0000-0000-00000000000a', '59500000-0000-0000-0000-00000000000a', 'dono', 'ativo'),
  ('a9500000-0000-0000-0000-00000000000b', '59500000-0000-0000-0000-00000000000a', 'recepcao', 'ativo'),
  ('a9500000-0000-0000-0000-00000000000c', '59500000-0000-0000-0000-00000000000a', 'profissional', 'ativo');
insert into public.produtos (id, salao_id, nome, preco, ativo, venda_online, categoria) values
  ('59510000-0000-0000-0000-0000000000b1', '59500000-0000-0000-0000-00000000000a', 'X-Burger', 20, true, true, 'Lanches'),
  ('59510000-0000-0000-0000-0000000000b2', '59500000-0000-0000-0000-00000000000a', 'Coca lata', 5, true, true, 'Bebidas');
insert into public.clientes (id, salao_id, nome, telefone) values
  ('59520000-0000-0000-0000-0000000000c1', '59500000-0000-0000-0000-00000000000a', 'Ana', '11988880001'),
  ('59520000-0000-0000-0000-0000000000c2', '59500000-0000-0000-0000-00000000000a', 'Bia', '11988880002'),
  ('59520000-0000-0000-0000-0000000000c3', '59500000-0000-0000-0000-00000000000a', 'Caio', '11988880003');

-- São Paulo é UTC-3: 01:30Z do dia 11 ainda é dia 10 lá; 03:30Z já é dia 11.
insert into public.pedidos (id, salao_id, numero, nome, telefone, tipo_entrega, bairro, subtotal, taxa_entrega,
                            total, pagamento, status, criado_em, pago_online, pago_em) values
  ('59530000-0000-0000-0000-000000000001', '59500000-0000-0000-0000-00000000000a', 1, 'Ana', '11988880001', 'entrega', 'Centro',
   45, 5, 50, 'pix', 'entregue', '2026-03-10 18:00Z', false, null),
  ('59530000-0000-0000-0000-000000000002', '59500000-0000-0000-0000-00000000000a', 2, 'Ana', '11988880001', 'retirada', null,
   30, 0, 30, 'dinheiro', 'cancelado', '2026-03-10 19:00Z', false, null),
  ('59530000-0000-0000-0000-000000000003', '59500000-0000-0000-0000-00000000000a', 3, 'Bia', '11988880002', 'retirada', null,
   25, 0, 25, 'credito', 'entregue', '2026-03-11 01:30Z', false, null),
  ('59530000-0000-0000-0000-000000000004', '59500000-0000-0000-0000-00000000000a', 4, 'Ana', '11988880001', 'entrega', 'Centro',
   35, 5, 40, 'pix', 'entregue', '2026-03-11 03:30Z', false, null),
  ('59530000-0000-0000-0000-000000000005', '59500000-0000-0000-0000-00000000000a', 5, 'Caio', '11988880003', 'retirada', null,
   20, 0, 20, 'pix', 'aguardando_pagamento', '2026-03-10 20:00Z', true, null),
  ('59530000-0000-0000-0000-000000000006', '59500000-0000-0000-0000-00000000000a', 6, 'Caio', '11988880003', 'retirada', null,
   20, 0, 20, 'pix', 'recebido', '2026-03-10 20:30Z', true, null);
insert into public.pedido_itens (pedido_id, produto_id, nome, preco, quantidade, ordem) values
  ('59530000-0000-0000-0000-000000000001', '59510000-0000-0000-0000-0000000000b1', 'X-Burger', 20, 2, 1),
  ('59530000-0000-0000-0000-000000000001', '59510000-0000-0000-0000-0000000000b2', 'Coca lata', 5, 1, 2),
  ('59530000-0000-0000-0000-000000000003', null, 'Lanche da casa', 25, 1, 1);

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
create or replace function t_periodo(p_quem text, p_de date, p_ate date) returns jsonb language sql as $$
  select t_como(('a9500000-0000-0000-0000-00000000000' || p_quem)::uuid,
    format('select public.pedidos_do_periodo(%L, %L, %L)', '59500000-0000-0000-0000-00000000000a', p_de, p_ate))
$$;

\echo ''
\echo '1. A lista do período, pelo dia em que o pedido foi feito, no fuso da casa'
select t_texto('dia 10: os pedidos 1, 2 e 3 (o 3 foi feito às 22:30 de lá)',
  (select string_agg(p ->> 'numero', ',') from jsonb_array_elements(t_periodo('a', '2026-03-10', '2026-03-10') -> 'lista') p),
  '1,2,3');
select t_texto('dia 10 e 11: os quatro, na ordem em que foram feitos',
  (select string_agg(p ->> 'numero', ',') from jsonb_array_elements(t_periodo('a', '2026-03-10', '2026-03-11') -> 'lista') p),
  '1,2,3,4');
select t_texto('e o total conta o mesmo',
  t_periodo('a', '2026-03-10', '2026-03-11') ->> 'total', '4');

\echo ''
\echo '2. O que não é pedido de verdade fica de fora'
select t_texto('o Pix online esperando e o que não caiu não entram',
  (select count(*)::text from jsonb_array_elements(t_periodo('a', '2026-03-10', '2026-03-10') -> 'lista') p
    where (p ->> 'numero') in ('5', '6')), '0');

\echo ''
\echo '3. Cada pedido com o que a planilha precisa'
select t_texto('o pedido 1: entrega, Centro, Pix, entregue, R$ 50 com R$ 5 de taxa',
  (select format('%s %s %s %s %s %s', p ->> 'entrega', p ->> 'bairro', p ->> 'pagamento', p ->> 'status',
                 p ->> 'total', p ->> 'taxa')
     from jsonb_array_elements(t_periodo('a', '2026-03-10', '2026-03-10') -> 'lista') p where p ->> 'numero' = '1'),
  'entrega Centro pix entregue 50.00 5.00');
select t_texto('com os itens, a quantidade, o preço e a categoria',
  (select string_agg(format('%sx %s %s (%s)', i ->> 'qtd', i ->> 'nome', i ->> 'preco', coalesce(i ->> 'categoria', '-')), '; ')
     from jsonb_array_elements(t_periodo('a', '2026-03-10', '2026-03-10') -> 'lista') p,
          jsonb_array_elements(p -> 'itens') i
    where p ->> 'numero' in ('1', '3')),
  '2x X-Burger 20.00 (Lanches); 1x Coca lata 5.00 (Bebidas); 1x Lanche da casa 25.00 (-)');

update public.pedidos set cancelado_por = 'casa', cancelado_perfil = 'a9500000-0000-0000-0000-00000000000b',
       motivo = 'Cliente desistiu: ligou', cancelado_em = '2026-03-10 19:10Z'
 where id = '59530000-0000-0000-0000-000000000002';
select t_texto('o cancelado diz quem cancelou, pelo nome, e o motivo',
  (select format('%s | %s', p ->> 'canceladoPor', p ->> 'motivo')
     from jsonb_array_elements(t_periodo('a', '2026-03-10', '2026-03-10') -> 'lista') p where p ->> 'numero' = '2'),
  'Caixa 95 | Cliente desistiu: ligou');
select t_texto('e o entregue não leva quem cancelou',
  (select coalesce(p ->> 'canceladoPor', 'ninguém')
     from jsonb_array_elements(t_periodo('a', '2026-03-10', '2026-03-10') -> 'lista') p where p ->> 'numero' = '1'),
  'ninguém');

\echo ''
\echo '4. Só a gestão; e as datas conferidas'
select t_texto('o caixa não lê a lista',
  erro_de($$select t_periodo('b', '2026-03-10', '2026-03-10')$$), 'Sem permissão neste restaurante.');
select t_texto('nem o garçom',
  erro_de($$select t_periodo('c', '2026-03-10', '2026-03-10')$$), 'Sem permissão neste restaurante.');
select t_texto('nem quem não entrou',
  (erro_de($$select t_como(null, format('select public.pedidos_do_periodo(%L, %L, %L)',
    '59500000-0000-0000-0000-00000000000a', '2026-03-10', '2026-03-10'))$$) is not null)::text, 'true');
select t_texto('até antes de de: recusa',
  erro_de($$select t_periodo('a', '2026-03-11', '2026-03-10')$$), 'Confira as datas do período.');
select t_texto('mais de 13 meses: recusa',
  erro_de($$select t_periodo('a', '2025-01-01', '2026-03-10')$$), 'Escolha um período de até 13 meses.');

\echo ''
\echo '5. O resumo de cada cliente'
select t_texto('Ana: 2 pedidos (o cancelado não conta) e R$ 90 gastos; Bia: 1 e R$ 25',
  (select format('Ana %s %s; Bia %s %s',
                 r -> '59520000-0000-0000-0000-0000000000c1' ->> 'pedidos', r -> '59520000-0000-0000-0000-0000000000c1' ->> 'gasto',
                 r -> '59520000-0000-0000-0000-0000000000c2' ->> 'pedidos', r -> '59520000-0000-0000-0000-0000000000c2' ->> 'gasto')
     from (select t_como('a9500000-0000-0000-0000-00000000000a',
       format('select public.resumo_dos_clientes(%L)', '59500000-0000-0000-0000-00000000000a')) r) x),
  'Ana 2 90.00; Bia 1 25.00');
select t_texto('o último pedido da Ana é o 4',
  (select (r -> '59520000-0000-0000-0000-0000000000c1' ->> 'ultimo')::timestamptz = '2026-03-11 03:30Z'
     from (select t_como('a9500000-0000-0000-0000-00000000000a',
       format('select public.resumo_dos_clientes(%L)', '59500000-0000-0000-0000-00000000000a')) r) x)::text,
  'true');
select t_texto('o Caio, sem pedido de verdade, não aparece',
  (select (r ? '59520000-0000-0000-0000-0000000000c3')::text
     from (select t_como('a9500000-0000-0000-0000-00000000000a',
       format('select public.resumo_dos_clientes(%L)', '59500000-0000-0000-0000-00000000000a')) r) x),
  'false');
select t_texto('o caixa vê quantos pedidos, mas não quanto gastou',
  (select format('%s %s', r -> '59520000-0000-0000-0000-0000000000c1' ->> 'pedidos',
                 coalesce(r -> '59520000-0000-0000-0000-0000000000c1' ->> 'gasto', 'sem gasto'))
     from (select t_como('a9500000-0000-0000-0000-00000000000b',
       format('select public.resumo_dos_clientes(%L)', '59500000-0000-0000-0000-00000000000a')) r) x),
  '2 sem gasto');
select t_texto('e quem é de fora não lê nada',
  (erro_de($$select t_como(null, format('select public.resumo_dos_clientes(%L)', '59500000-0000-0000-0000-00000000000a'))$$)
    is not null)::text, 'true');
