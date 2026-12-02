-- ===========================================================================
-- PediHub — o que saiu grátis e o que foi cobrado, em cada pedido (92)
--
-- O açaí de 500 ml do print do dono: 5 grátis, e foram escolhidos Leite
-- condensado, Farinha láctea, 2x Paçoca, Aveia, Neston e Sucrilhos (7). O 91
-- cobrava R$ 4 a mais, certo, mas o pedido não dizia QUAIS eram os pagos.
--   1. o preço vem com cada escolha: quantidade, preço, grátis e cobrado — as
--      5 primeiras na ordem do cardápio grátis, Neston e Sucrilhos cobrados;
--   2. o pedido grava o detalhe (pelo link e pelo balcão), e o painel
--      (pedidos_da_loja) e o cliente (meu_pedido, 94) recebem;
--   3. o relatório de adicionais soma, pela venda (pedido entregue);
--   4. só a gestão vê o relatório.
-- ===========================================================================
\set ON_ERROR_STOP on

insert into auth.users (id) values ('a9200000-0000-0000-0000-00000000000a'), ('a9200000-0000-0000-0000-00000000000b');
insert into public.perfis (id, nome, telefone) values
  ('a9200000-0000-0000-0000-00000000000a', 'Dono Açaí 92', '+5511969200001'),
  ('a9200000-0000-0000-0000-00000000000b', 'Atendente 92', '+5511969200002') on conflict (id) do nothing;
insert into public.saloes (id, slug, nome, status, fuso) values
  ('59200000-0000-0000-0000-00000000000a', 'acai-92', 'Açaí do 92', 'ativo', 'America/Sao_Paulo');
insert into public.assinaturas (salao_id, plano, status, vence_em) values
  ('59200000-0000-0000-0000-00000000000a', 'individual', 'ativa', current_date + 20)
on conflict (salao_id) do update set plano = excluded.plano, status = excluded.status, vence_em = excluded.vence_em;
insert into public.vinculos (perfil_id, salao_id, papel, status) values
  ('a9200000-0000-0000-0000-00000000000a', '59200000-0000-0000-0000-00000000000a', 'dono', 'ativo'),
  ('a9200000-0000-0000-0000-00000000000b', '59200000-0000-0000-0000-00000000000a', 'recepcao', 'ativo');
insert into public.produtos (id, salao_id, nome, preco, ativo, venda_online, preco_visivel) values
  ('59210000-0000-0000-0000-0000000000b1', '59200000-0000-0000-0000-00000000000a', 'AÇAÍ 500 ML', 24, true, true, true);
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
-- Os adicionais na ordem do cardápio: c1 Leite condensado, c2 Farinha láctea,
-- c3 Paçoca, c4 Aveia, c5 Neston, c6 Sucrilhos (R$ 2 cada); f1 Nutella (Premium).
select t_como('a9200000-0000-0000-0000-00000000000a', format(
  'select public.salvar_opcoes_do_produto(%L, %L::jsonb, 5)', '59210000-0000-0000-0000-0000000000b1', $j$[
  {"id":"59220000-0000-0000-0000-0000000000a1","nome":"Adicionais","min":0,"max":20,"repetir":true,"contaGratis":true,"opcoes":[
     {"id":"59230000-0000-0000-0000-0000000000c1","nome":"Leite condensado","preco":"2"},
     {"id":"59230000-0000-0000-0000-0000000000c2","nome":"Farinha láctea","preco":"2"},
     {"id":"59230000-0000-0000-0000-0000000000c3","nome":"Paçoca","preco":"2"},
     {"id":"59230000-0000-0000-0000-0000000000c4","nome":"Aveia","preco":"2"},
     {"id":"59230000-0000-0000-0000-0000000000c5","nome":"Neston","preco":"2"},
     {"id":"59230000-0000-0000-0000-0000000000c6","nome":"Sucrilhos","preco":"2"}]},
  {"id":"59220000-0000-0000-0000-0000000000a2","nome":"Premium","min":0,"max":5,"repetir":true,"contaGratis":false,"opcoes":[
     {"id":"59230000-0000-0000-0000-0000000000f1","nome":"Nutella","preco":"8"}]}]$j$));
create or replace function t_ids(variadic p text[]) returns jsonb language sql as $$
  select jsonb_agg('59230000-0000-0000-0000-0000000000' || x) from unnest(p) x
$$;
-- "Leite condensado=0/1 ..." : cobrado/gratis de cada escolha, num texto só.
create or replace function t_resumo(p_opcoes jsonb) returns text language sql as $$
  select string_agg(it ->> 'nome' || ' ' || (it ->> 'qtd') || 'x grátis ' || (it ->> 'gratis')
                    || ' cobrado ' || coalesce(it ->> 'cobrado', '-'), '; ' order by g.n, i.n)
    from jsonb_array_elements(p_opcoes) with ordinality g(v, n),
         jsonb_array_elements(g.v -> 'itens') with ordinality i(it, n)
$$;

\echo ''
\echo '1. O preço vem com o grátis e o cobrado de cada escolha'
select t_texto('o açaí do print: R$ 28 (24 + 2 adicionais cobrados)',
  (select r ->> 'preco' from public.preco_com_opcoes('59210000-0000-0000-0000-0000000000b1', 24,
     t_ids('c1', 'c2', 'c3', 'c3', 'c4', 'c5', 'c6')) r), '28.00');
select t_texto('as 5 primeiras na ordem do cardápio saem de graça; Neston e Sucrilhos, cobrados',
  t_resumo((select r -> 'opcoes' from public.preco_com_opcoes('59210000-0000-0000-0000-0000000000b1', 24,
     t_ids('c1', 'c2', 'c3', 'c3', 'c4', 'c5', 'c6')) r)),
  'Leite condensado 1x grátis 1 cobrado 0.00; Farinha láctea 1x grátis 1 cobrado 0.00; Paçoca 2x grátis 2 cobrado 0.00; '
  || 'Aveia 1x grátis 1 cobrado 0.00; Neston 1x grátis 0 cobrado 2.00; Sucrilhos 1x grátis 0 cobrado 2.00');
select t_texto('o grupo diz quantos grátis o item tem, e o Premium (fora da conta) não',
  (select string_agg(g ->> 'grupo' || '=' || coalesce(g ->> 'gratisDoItem', '-'), ' ')
     from jsonb_array_elements((select r -> 'opcoes' from public.preco_com_opcoes('59210000-0000-0000-0000-0000000000b1', 24,
       t_ids('c1', 'f1')) r)) g),
  'Adicionais=5 Premium=-');
select t_texto('o Premium é cobrado inteiro: 2x Nutella, R$ 16',
  (select r -> 'opcoes' -> 1 -> 'itens' -> 0 ->> 'cobrado' from public.preco_com_opcoes('59210000-0000-0000-0000-0000000000b1', 24,
     t_ids('c1', 'f1', 'f1')) r), '16.00');
select t_texto('e o resumo do item: base e desconto dos grátis',
  (select (r ->> 'base') || ' / ' || (r -> 'gratis' ->> 'desconto') from public.preco_com_opcoes('59210000-0000-0000-0000-0000000000b1', 24,
     t_ids('c1', 'c2', 'c3', 'c3', 'c4', 'c5', 'c6')) r), '24 / 10.00');

\echo ''
\echo '2. O pedido grava, e o painel recebe'
select t_como(null, format('select public.fazer_pedido(%L, %L::jsonb)', 'acai-92',
  json_build_object('nome', 'Paiva', 'telefone', '11963659620', 'entrega', 'retirada', 'pagamento', 'pix',
    'itens', json_build_array(json_build_object('produto', '59210000-0000-0000-0000-0000000000b1', 'quantidade', 2,
      'opcoes', t_ids('c1', 'c2', 'c3', 'c3', 'c4', 'c5', 'c6', 'f1'))))::text));
select t_texto('pedido_itens.opcoes guarda o detalhe',
  t_resumo((select i.opcoes from public.pedido_itens i join public.pedidos p on p.id = i.pedido_id
             where p.salao_id = '59200000-0000-0000-0000-00000000000a' limit 1)),
  'Leite condensado 1x grátis 1 cobrado 0.00; Farinha láctea 1x grátis 1 cobrado 0.00; Paçoca 2x grátis 2 cobrado 0.00; '
  || 'Aveia 1x grátis 1 cobrado 0.00; Neston 1x grátis 0 cobrado 2.00; Sucrilhos 1x grátis 0 cobrado 2.00; '
  || 'Nutella 1x grátis 0 cobrado 8.00');
select t_texto('o painel (a atendente) recebe a lista no item',
  (select it -> 'opcoes' -> 0 -> 'itens' -> 4 ->> 'nome'
     from jsonb_array_elements(t_como('a9200000-0000-0000-0000-00000000000b',
       $q$select public.pedidos_da_loja('59200000-0000-0000-0000-00000000000a', 24)$q$)) p,
          jsonb_array_elements(p -> 'itens') it limit 1),
  'Neston');
select t_texto('e o cliente, no acompanhamento (meu_pedido, sem login), também (94)',
  t_resumo((select t_como(null, format('select public.meu_pedido(%L::uuid)', p.token)) -> 'itens' -> 0 -> 'opcoes'
              from public.pedidos p where p.salao_id = '59200000-0000-0000-0000-00000000000a'
               and coalesce(p.origem, 'link') = 'link' limit 1)),
  'Leite condensado 1x grátis 1 cobrado 0.00; Farinha láctea 1x grátis 1 cobrado 0.00; Paçoca 2x grátis 2 cobrado 0.00; '
  || 'Aveia 1x grátis 1 cobrado 0.00; Neston 1x grátis 0 cobrado 2.00; Sucrilhos 1x grátis 0 cobrado 2.00; '
  || 'Nutella 1x grátis 0 cobrado 8.00');
select t_como('a9200000-0000-0000-0000-00000000000a', format('select public.lancar_pedido(%L, %L::jsonb)',
  '59200000-0000-0000-0000-00000000000a',
  json_build_object('origem', 'balcao', 'nome', 'Balcão', 'telefone', '11963659621', 'entrega', 'retirada',
    'pagamento', 'dinheiro', 'itens', json_build_array(json_build_object('produto', '59210000-0000-0000-0000-0000000000b1',
      'quantidade', 1, 'opcoes', t_ids('c6', 'c6', 'c6', 'c6', 'c6', 'c6'))))::text));
select t_texto('o pedido lançado no balcão também (todo caminho passa pelo mesmo preço): 6x Sucrilhos, 5 grátis e 1 cobrado',
  t_resumo((select i.opcoes from public.pedido_itens i join public.pedidos p on p.id = i.pedido_id
             where p.salao_id = '59200000-0000-0000-0000-00000000000a' and p.origem = 'balcao' limit 1)),
  'Sucrilhos 6x grátis 5 cobrado 2.00');

\echo ''
\echo '3. O relatório de adicionais'
update public.pedidos set status = 'entregue', entregue_em = now()
 where salao_id = '59200000-0000-0000-0000-00000000000a';
select t_texto('soma pelos dois açaís: paçoca 4 (4 grátis), Neston 2 cobrados (R$ 4), Nutella 2 (R$ 16)',
  (select string_agg(x ->> 'nome' || ' ' || (x ->> 'qtd') || ' g' || (x ->> 'gratis') || ' c' || (x ->> 'cobrados')
                     || ' R$' || (x ->> 'valor'), '; ' order by x ->> 'nome')
     from jsonb_array_elements(t_como('a9200000-0000-0000-0000-00000000000a', format(
       'select public.relatorio_adicionais(%L, %L, %L)', '59200000-0000-0000-0000-00000000000a',
       current_date - 1, current_date + 1))) x
    where x ->> 'nome' in ('Paçoca', 'Neston', 'Nutella')),
  'Neston 2 g0 c2 R$4.00; Nutella 2 g0 c2 R$16.00; Paçoca 4 g4 c0 R$0.00');
select t_texto('fora do período, nada',
  (select jsonb_array_length(t_como('a9200000-0000-0000-0000-00000000000a', format(
     'select public.relatorio_adicionais(%L, %L, %L)', '59200000-0000-0000-0000-00000000000a',
     current_date - 30, current_date - 20))))::text, '0');

\echo ''
\echo '4. Só a gestão vê o relatório'
select t_texto('a atendente não',
  erro_de($$select t_como('a9200000-0000-0000-0000-00000000000b', format(
    'select public.relatorio_adicionais(%L, %L, %L)', '59200000-0000-0000-0000-00000000000a', current_date, current_date))$$),
  'Sem permissão neste restaurante.');
