-- ===========================================================================
-- PediHub — "2x leite em pó" e os grátis que, passado o limite, cobram (91)
--
-- O açaí da Paivas, do jeito que o dono pediu depois do 90: cada adicional
-- custa R$ 2, os 4 primeiros (somando adicionais, calda e banana) saem de
-- graça, do 5º em diante cobra; dá para pedir o mesmo adicional duas vezes; o
-- Premium é cobrado à parte.
--   1. o "pode repetir" vai e volta pelo salvar, e só fica em grupo que soma e
--      deixa mais de um;
--   2. 2x leite em pó + paçoca + calda = 4 unidades: tudo grátis, e o texto
--      diz "2x";
--   3. a 5ª unidade (a banana) cobra R$ 2; o Premium cobra sempre;
--   4. repetido num grupo que não repete vale uma vez; o máximo do grupo conta
--      as unidades;
--   5. preços diferentes: os grátis são os mais caros; R$ 0 continua sem
--      poder passar do limite e gasta os grátis primeiro;
--   6. o pedido de verdade grava "2x" e cobra o mesmo.
-- ===========================================================================
\set ON_ERROR_STOP on

insert into auth.users (id) values ('a9100000-0000-0000-0000-00000000000a');
insert into public.perfis (id, nome, telefone) values
  ('a9100000-0000-0000-0000-00000000000a', 'Dono Açaí 91', '+5511969100001') on conflict (id) do nothing;
insert into public.saloes (id, slug, nome, status, fuso) values
  ('59100000-0000-0000-0000-00000000000a', 'acai-91', 'Açaí do 91', 'ativo', 'America/Sao_Paulo');
insert into public.assinaturas (salao_id, plano, status, vence_em) values
  ('59100000-0000-0000-0000-00000000000a', 'individual', 'ativa', current_date + 20)
on conflict (salao_id) do update set plano = excluded.plano, status = excluded.status, vence_em = excluded.vence_em;
insert into public.vinculos (perfil_id, salao_id, papel, status) values
  ('a9100000-0000-0000-0000-00000000000a', '59100000-0000-0000-0000-00000000000a', 'dono', 'ativo');
insert into public.produtos (id, salao_id, nome, preco, ativo, venda_online, preco_visivel) values
  ('59110000-0000-0000-0000-0000000000b1', '59100000-0000-0000-0000-00000000000a', 'Açaí 300 ml', 16, true, true, true);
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
-- O açaí: Adicionais (R$ 2, repete, conta), Calda (R$ 2, 1, conta), Frutas
-- (banana R$ 2, repete até 2, conta), Premium (pago, repete, NÃO conta) e um
-- grupo de meio a meio que pede "repetir" e não pode.
create or replace function t_salvar(p_total text) returns jsonb language sql as $$
  select t_como('a9100000-0000-0000-0000-00000000000a', format(
    'select public.salvar_opcoes_do_produto(%L, %L::jsonb%s)', '59110000-0000-0000-0000-0000000000b1', $j$[
    {"id":"59120000-0000-0000-0000-0000000000a1","nome":"Adicionais","min":0,"max":20,"repetir":true,"contaGratis":true,"opcoes":[
       {"id":"59130000-0000-0000-0000-0000000000c1","nome":"Leite em pó","preco":"2"},
       {"id":"59130000-0000-0000-0000-0000000000c2","nome":"Paçoca","preco":"2"},
       {"id":"59130000-0000-0000-0000-0000000000c3","nome":"Leite ninho","preco":"4"},
       {"id":"59130000-0000-0000-0000-0000000000c4","nome":"Granulado","preco":"0"}]},
    {"id":"59120000-0000-0000-0000-0000000000a2","nome":"Calda","min":0,"max":1,"repetir":true,"contaGratis":true,"opcoes":[
       {"id":"59130000-0000-0000-0000-0000000000d1","nome":"Chocolate","preco":"2"}]},
    {"id":"59120000-0000-0000-0000-0000000000a3","nome":"Frutas","min":0,"max":2,"repetir":true,"contaGratis":true,"opcoes":[
       {"id":"59130000-0000-0000-0000-0000000000e1","nome":"Banana","preco":"2"}]},
    {"id":"59120000-0000-0000-0000-0000000000a4","nome":"Premium","min":0,"max":11,"repetir":true,"contaGratis":false,"opcoes":[
       {"id":"59130000-0000-0000-0000-0000000000f1","nome":"Nutella","preco":"8"},
       {"id":"59130000-0000-0000-0000-0000000000f2","nome":"Manga","preco":"3"}]},
    {"id":"59120000-0000-0000-0000-0000000000a5","nome":"Copo","min":0,"max":2,"regra":"maior","repetir":true,"contaGratis":false,"opcoes":[
       {"id":"59130000-0000-0000-0000-0000000000b1","nome":"Copo comum","preco":"0"},
       {"id":"59130000-0000-0000-0000-0000000000b2","nome":"Copo térmico","preco":"1"}]}]$j$,
    coalesce(', ' || p_total, '')))
$$;
create or replace function t_preco(p_ids text) returns jsonb language sql as $$
  select public.preco_com_opcoes('59110000-0000-0000-0000-0000000000b1', 16, p_ids::jsonb)
$$;
-- ids curtos: c1 = leite em pó, c2 = paçoca, c3 = leite ninho, c4 = granulado,
-- d1 = calda, e1 = banana, f1 = nutella, f2 = manga.
create or replace function t_ids(variadic p text[]) returns text language sql as $$
  select jsonb_agg('59130000-0000-0000-0000-0000000000' || x)::text from unnest(p) x
$$;

\echo ''
\echo '1. O "pode repetir"'
select t_salvar('4');
select t_texto('vai e volta: Adicionais, Frutas e Premium repetem; a Calda (só 1) e o meio a meio, não',
  (select string_agg((g ->> 'nome') || '=' || (g ->> 'repetir'), ' ' order by g ->> 'nome')
     from jsonb_array_elements(t_como('a9100000-0000-0000-0000-00000000000a',
       $q$select public.opcoes_do_produto('59110000-0000-0000-0000-0000000000b1')$q$)) g),
  'Adicionais=true Calda=false Copo=false Frutas=true Premium=true');

\echo ''
\echo '2. Quatro unidades: tudo grátis'
select t_texto('2x leite em pó + paçoca + calda: R$ 16, o preço do açaí',
  (select r ->> 'preco' from t_preco(t_ids('c1', 'c1', 'c2', 'd1')) r), '16.00');
select t_texto('e o texto diz "2x"',
  (select r ->> 'texto' from t_preco(t_ids('c1', 'c1', 'c2', 'd1')) r),
  'Adicionais: 2x Leite em pó, Paçoca · Calda: Chocolate');
select t_texto('a lista que vai para o pedido também',
  (select (r -> 'opcoes' -> 0 -> 'opcoes')::text from t_preco(t_ids('c1', 'c1', 'c2', 'd1')) r),
  '["2x Leite em pó", "Paçoca"]');

\echo ''
\echo '3. Passou de 4, cobra'
select t_texto('a 5ª unidade (banana) cobra R$ 2: R$ 18',
  (select r ->> 'preco' from t_preco(t_ids('c1', 'c1', 'c2', 'd1', 'e1')) r), '18.00');
select t_texto('3x leite em pó + 2x paçoca + calda + banana = 7 unidades: 3 cobradas, R$ 22',
  (select r ->> 'preco' from t_preco(t_ids('c1', 'c1', 'c1', 'c2', 'c2', 'd1', 'e1')) r), '22.00');
select t_texto('o Premium cobra sempre, mesmo com grátis sobrando: 1 adicional + nutella = R$ 24',
  (select r ->> 'preco' from t_preco(t_ids('c1', 'f1')) r), '24.00');
select t_texto('2x nutella + manga = R$ 35',
  (select r ->> 'preco' from t_preco(t_ids('f1', 'f1', 'f2')) r), '35.00');

\echo ''
\echo '4. Repetido onde não repete, e o máximo'
select t_texto('a calda repetida (grupo de 1) vale uma vez: R$ 16, sem erro',
  (select r ->> 'preco' from t_preco(t_ids('d1', 'd1')) r), '16.00');
select t_texto('o máximo conta as unidades: 3 bananas num grupo de até 2 é recusado',
  erro_de($$select t_preco(t_ids('e1', 'e1', 'e1'))$$), 'Em "Frutas", escolha no máximo 2.');

\echo ''
\echo '5. Preços diferentes, e o R$ 0'
select t_texto('ninho (R$ 4) + 4x leite em pó = 5 unidades: grátis os mais caros, cobra um de R$ 2 → R$ 18',
  (select r ->> 'preco' from t_preco(t_ids('c3', 'c1', 'c1', 'c1', 'c1')) r), '18.00');
select t_texto('5x granulado (R$ 0) num item de 4: recusado, dizendo quanto tirar',
  erro_de($$select t_preco(t_ids('c4', 'c4', 'c4', 'c4', 'c4'))$$),
  'Neste item são até 4 itens grátis no total, e foram escolhidos 5. Tire 1.');
select t_texto('4x granulado + leite em pó: os de R$ 0 gastam os grátis, e o leite em pó cobra → R$ 18',
  (select r ->> 'preco' from t_preco(t_ids('c4', 'c4', 'c4', 'c4', 'c1')) r), '18.00');
select t_salvar('0');
select t_texto('sem limite no item, tudo cobra o preço: 2x leite em pó = R$ 20',
  (select r ->> 'preco' from t_preco(t_ids('c1', 'c1')) r), '20.00');

\echo ''
\echo '6. O pedido de verdade'
select t_salvar('4');
select t_como(null, format('select public.fazer_pedido(%L, %L::jsonb)', 'acai-91',
  json_build_object('nome', 'Bia', 'telefone', '11969100010', 'entrega', 'retirada', 'pagamento', 'pix',
    'itens', json_build_array(json_build_object('produto', '59110000-0000-0000-0000-0000000000b1', 'quantidade', 1,
      'opcoes', (t_ids('c1', 'c1', 'c2', 'd1', 'e1'))::json)))::text));
select t_texto('o item gravado diz "2x Leite em pó"',
  (select i.nome from public.pedido_itens i join public.pedidos p on p.id = i.pedido_id
    where p.salao_id = '59100000-0000-0000-0000-00000000000a' order by p.criado_em desc limit 1),
  'Açaí 300 ml — Adicionais: 2x Leite em pó, Paçoca · Calda: Chocolate · Frutas: Banana');
select t_texto('e cobra R$ 18 (a 5ª unidade)',
  (select i.preco::text from public.pedido_itens i join public.pedidos p on p.id = i.pedido_id
    where p.salao_id = '59100000-0000-0000-0000-00000000000a' order by p.criado_em desc limit 1),
  '18.00');
