-- ===========================================================================
-- PediHub — "4 itens grátis no total", somando os grupos (90_gratis_no_total)
--
-- O açaí da Paivas: "Adicionais grátis" (15 opções a R$ 0, até 4), "Calda"
-- (R$ 0, até 1), "Frutas" (banana R$ 0, kiwi R$ 6) e "Retirar" (R$ 0, que NÃO
-- é brinde). O dono: "são 4 grátis no total, contando a calda e a banana".
--   1. sem limite no item, vale como antes (cada grupo com o seu máximo);
--   2. com 4 no total: 3 da lista + calda = 4 passa; 3 + calda + banana = 5
--      é recusado, com a frase que diz quanto tirar;
--   3. a opção paga (kiwi) não gasta grátis; o grupo fora da conta (Retirar)
--      também não;
--   4. o limite vai e volta pelo salvar (e o painel antigo, sem o campo, não
--      apaga o limite); fora de 1 a 50 é recusado;
--   5. o pedido de verdade (pelo link) respeita o mesmo limite.
-- ===========================================================================
\set ON_ERROR_STOP on

insert into auth.users (id) values ('a9000000-0000-0000-0000-00000000000a');
insert into public.perfis (id, nome, telefone) values
  ('a9000000-0000-0000-0000-00000000000a', 'Dono Açaí', '+5511969000001') on conflict (id) do nothing;
insert into public.saloes (id, slug, nome, status, fuso) values
  ('59000000-0000-0000-0000-00000000000a', 'acai-90', 'Açaí do 90', 'ativo', 'America/Sao_Paulo');
insert into public.assinaturas (salao_id, plano, status, vence_em) values
  ('59000000-0000-0000-0000-00000000000a', 'individual', 'ativa', current_date + 20)
on conflict (salao_id) do update set plano = excluded.plano, status = excluded.status, vence_em = excluded.vence_em;
insert into public.vinculos (perfil_id, salao_id, papel, status) values
  ('a9000000-0000-0000-0000-00000000000a', '59000000-0000-0000-0000-00000000000a', 'dono', 'ativo');
insert into public.produtos (id, salao_id, nome, preco, ativo, venda_online, preco_visivel) values
  ('59010000-0000-0000-0000-0000000000b1', '59000000-0000-0000-0000-00000000000a', 'Açaí 300 ml', 15, true, true, true);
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
create or replace function t_salvar(p_total text) returns jsonb language sql as $$
  select t_como('a9000000-0000-0000-0000-00000000000a', format(
    'select public.salvar_opcoes_do_produto(%L, %L::jsonb%s)', '59010000-0000-0000-0000-0000000000b1', $j$[
    {"id":"59020000-0000-0000-0000-0000000000a1","nome":"Adicionais grátis","min":0,"max":4,"opcoes":[
       {"id":"59030000-0000-0000-0000-0000000000c1","nome":"Leite condensado","preco":"0"},
       {"id":"59030000-0000-0000-0000-0000000000c2","nome":"Paçoca","preco":"0"},
       {"id":"59030000-0000-0000-0000-0000000000c3","nome":"Granola","preco":"0"},
       {"id":"59030000-0000-0000-0000-0000000000c4","nome":"Leite em pó","preco":"0"}]},
    {"id":"59020000-0000-0000-0000-0000000000a2","nome":"Calda","min":0,"max":1,"opcoes":[
       {"id":"59030000-0000-0000-0000-0000000000d1","nome":"Chocolate","preco":"0"}]},
    {"id":"59020000-0000-0000-0000-0000000000a3","nome":"Frutas","min":0,"max":4,"opcoes":[
       {"id":"59030000-0000-0000-0000-0000000000e1","nome":"Banana","preco":"0"},
       {"id":"59030000-0000-0000-0000-0000000000e2","nome":"Kiwi","preco":"6"}]},
    {"id":"59020000-0000-0000-0000-0000000000a4","nome":"Retirar","min":0,"max":3,"contaGratis":false,"opcoes":[
       {"id":"59030000-0000-0000-0000-0000000000f1","nome":"Sem granola","preco":"0"}]}]$j$,
    coalesce(', ' || p_total, '')))
$$;
create or replace function t_preco(p_ids text) returns jsonb language sql as $$
  select public.preco_com_opcoes('59010000-0000-0000-0000-0000000000b1', 15, p_ids::jsonb)
$$;

\echo ''
\echo '1. Sem limite no item: como antes'
select t_salvar(null);
select t_texto('3 da lista + calda + banana passam (cada grupo no seu máximo)',
  erro_de($$select t_preco('["59030000-0000-0000-0000-0000000000c1","59030000-0000-0000-0000-0000000000c2","59030000-0000-0000-0000-0000000000c3","59030000-0000-0000-0000-0000000000d1","59030000-0000-0000-0000-0000000000e1"]')$$), null);
select t_verdade('e os grupos saem com "entra na conta" ligado (o Retirar, desligado)',
  (select string_agg((g ->> 'nome') || '=' || (g ->> 'contaGratis'), ' ' order by g ->> 'nome')
     from jsonb_array_elements(t_como('a9000000-0000-0000-0000-00000000000a',
       $q$select public.opcoes_do_produto('59010000-0000-0000-0000-0000000000b1')$q$)) g)
  = 'Adicionais grátis=true Calda=true Frutas=true Retirar=false');

\echo ''
\echo '2. Com 4 grátis no total'
select t_salvar('4');
select t_texto('o limite sai junto dos grupos',
  (select g ->> 'gratisTotal' from jsonb_array_elements(t_como('a9000000-0000-0000-0000-00000000000a',
     $q$select public.opcoes_do_produto('59010000-0000-0000-0000-0000000000b1')$q$)) g limit 1), '4');
select t_texto('3 da lista + calda = 4: passa',
  erro_de($$select t_preco('["59030000-0000-0000-0000-0000000000c1","59030000-0000-0000-0000-0000000000c2","59030000-0000-0000-0000-0000000000c3","59030000-0000-0000-0000-0000000000d1"]')$$), null);
select t_texto('3 da lista + calda + banana = 5: recusado, dizendo quanto tirar',
  erro_de($$select t_preco('["59030000-0000-0000-0000-0000000000c1","59030000-0000-0000-0000-0000000000c2","59030000-0000-0000-0000-0000000000c3","59030000-0000-0000-0000-0000000000d1","59030000-0000-0000-0000-0000000000e1"]')$$),
  'Neste item são até 4 itens grátis no total, e foram escolhidos 5. Tire 1.');

\echo ''
\echo '3. O que não gasta grátis'
select t_texto('o kiwi (pago) não conta: 3 + calda + kiwi passa, a R$ 21',
  (select r ->> 'preco' from t_preco('["59030000-0000-0000-0000-0000000000c1","59030000-0000-0000-0000-0000000000c2","59030000-0000-0000-0000-0000000000c3","59030000-0000-0000-0000-0000000000d1","59030000-0000-0000-0000-0000000000e2"]') r),
  '21.00');
select t_texto('o "Retirar" (fora da conta) também não: 4 grátis + sem granola passa',
  erro_de($$select t_preco('["59030000-0000-0000-0000-0000000000c1","59030000-0000-0000-0000-0000000000c2","59030000-0000-0000-0000-0000000000c3","59030000-0000-0000-0000-0000000000d1","59030000-0000-0000-0000-0000000000f1"]')$$), null);

\echo ''
\echo '4. O limite pelo salvar'
select t_como('a9000000-0000-0000-0000-00000000000a', format(
  'select public.salvar_opcoes_do_produto(%L, %L::jsonb)', '59010000-0000-0000-0000-0000000000b1',
  (select jsonb_agg(g - 'gratisTotal') from jsonb_array_elements(t_como('a9000000-0000-0000-0000-00000000000a',
     $q$select public.opcoes_do_produto('59010000-0000-0000-0000-0000000000b1')$q$)) g)));
select t_igual('salvar sem o campo (o painel antigo) não apaga o limite',
  (select gratis_total from public.produtos where id = '59010000-0000-0000-0000-0000000000b1')::bigint, 4);
select t_texto('51 é recusado',
  erro_de($$select t_salvar('51')$$), 'O limite de itens grátis vai de 1 a 50 (ou vazio, sem limite).');
select t_salvar('0');
select t_verdade('0 tira o limite', (select gratis_total is null from public.produtos where id = '59010000-0000-0000-0000-0000000000b1'));

\echo ''
\echo '5. O pedido de verdade respeita o limite'
select t_salvar('4');
select t_texto('pelo link, 5 grátis num item de 4 é recusado',
  erro_de($$select t_como(null, format('select public.fazer_pedido(%L, %L::jsonb)', 'acai-90',
    json_build_object('nome', 'Bia', 'telefone', '11969000010', 'entrega', 'retirada', 'pagamento', 'pix',
      'itens', json_build_array(json_build_object('produto', '59010000-0000-0000-0000-0000000000b1', 'quantidade', 1,
        'opcoes', json_build_array('59030000-0000-0000-0000-0000000000c1','59030000-0000-0000-0000-0000000000c2',
          '59030000-0000-0000-0000-0000000000c3','59030000-0000-0000-0000-0000000000d1','59030000-0000-0000-0000-0000000000e1'))))::text))$$),
  'Açaí 300 ml: Neste item são até 4 itens grátis no total, e foram escolhidos 5. Tire 1.');
