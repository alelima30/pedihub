-- ===========================================================================
-- PediHub — o aviso do WhatsApp da lanchonete com o pedido completo (102)
--
-- "Funcionou, porém vem resumido... tem que ter todas as informações: que
-- lanche, valores e todos os detalhes, como o pedido. E demorou para chegar."
--   1. o "pedido aceito" completo: itens com opções, observação e valor, o
--      endereço, o pagamento com troco, o total com a taxa, a previsão e o
--      código do pedido para o botão;
--   2. nenhum valor com quebra de linha (a Meta recusa);
--   3. muitos itens: para antes do tamanho que a Meta aceita e diz quantos
--      faltam;
--   4. saiu para entrega: o entregador junto do endereço;
--   5. retirada, mesa, Pix pago e Pix por pagar (com a chave);
--   6. a fila da casa entrega o completo E o curto de reserva, a conta e os
--      modelos que a casa tem;
--   7. o filtro por casa (o envio na hora, pelo painel): só a fila dela;
--   8. as portas: o painel não chama as funções do servidor.
-- ===========================================================================
\set ON_ERROR_STOP on

insert into auth.users (id) values ('a1020000-0000-0000-0000-00000000000a'), ('a1020000-0000-0000-0000-00000000000c');
insert into public.perfis (id, nome, telefone) values
  ('a1020000-0000-0000-0000-00000000000a', 'Dono Zé', '+5511962100001'),
  ('a1020000-0000-0000-0000-00000000000c', 'Dono de Outra', '+5511962100003')
on conflict (id) do update set nome = excluded.nome, telefone = excluded.telefone;
insert into public.saloes (id, slug, nome, status, fuso, whatsapp, endereco, cfg) values
  ('51020000-0000-0000-0000-00000000000a', 'lanche-102', 'Lanchonete do Zé', 'ativo', 'America/Sao_Paulo', '(11) 98111-3310',
   '{"logradouro":"Rua Principal","numero":"45","bairro":"Centro"}',
   '{"pedidos":{"tempo":"30 a 40 min","taxas":[{"bairro":"Cidade Nova","taxa":5}]},"pagamentos":{"formas":["pix","dinheiro"],"pix":"11962100001"}}'),
  ('51020000-0000-0000-0000-00000000000b', 'outra-102', 'Outra do 102', 'ativo', 'America/Sao_Paulo', null, '{}',
   '{"pedidos":{"taxas":[{"bairro":"Centro","taxa":3}]},"pagamentos":{"formas":["dinheiro"]}}');
insert into public.assinaturas (salao_id, plano, status, vence_em) values
  ('51020000-0000-0000-0000-00000000000a', 'individual', 'ativa', current_date + 20),
  ('51020000-0000-0000-0000-00000000000b', 'individual', 'ativa', current_date + 20)
on conflict (salao_id) do update set plano = excluded.plano, status = excluded.status, vence_em = excluded.vence_em;
insert into public.vinculos (perfil_id, salao_id, papel, status) values
  ('a1020000-0000-0000-0000-00000000000a', '51020000-0000-0000-0000-00000000000a', 'dono', 'ativo'),
  ('a1020000-0000-0000-0000-00000000000c', '51020000-0000-0000-0000-00000000000b', 'dono', 'ativo');
insert into public.produtos (id, salao_id, nome, preco, ativo, venda_online, preco_visivel) values
  ('51021000-0000-0000-0000-0000000000b1', '51020000-0000-0000-0000-00000000000a', 'X-Salada', 22, true, true, true),
  ('51021000-0000-0000-0000-0000000000b2', '51020000-0000-0000-0000-00000000000b', 'X-Tudo', 30, true, true, true);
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
create or replace function t_servidor(p_sql text) returns jsonb language plpgsql as $$
declare r jsonb;
begin
  set local role service_role;
  execute p_sql into r;
  reset role;
  return r;
end $$;
create or replace function t_pedir(p_slug text, p_produto uuid, p_entrega text, p_bairro text) returns uuid language plpgsql as $$
declare r jsonb; v uuid;
begin
  r := t_como(null, format('select public.fazer_pedido(%L, %L::jsonb)', p_slug,
       jsonb_build_object('nome', 'Alessandro Lima', 'telefone', '11977102' || lpad((random() * 999)::int::text, 3, '0'),
         'entrega', p_entrega, 'pagamento', 'dinheiro',
         'endereco', jsonb_build_object('rua', 'Rua das Flores', 'numero', '120', 'bairro', p_bairro),
         'itens', jsonb_build_array(jsonb_build_object('produto', p_produto, 'quantidade', 1)))::text));
  select p.id into v from public.pedidos p join public.saloes s on s.id = p.salao_id
   where s.slug = p_slug and p.numero = (r ->> 'numero')::int;
  return v;
end $$;
create or replace function t_aviso(p_pedido uuid, p_tipo text) returns jsonb language sql as $$
  select t_servidor(format('select public.aviso_completo(%L::uuid, %L)', p_pedido, p_tipo))
$$;
create or replace function t_var(p_pedido uuid, p_tipo text, p_i int) returns text language sql as $$
  select t_aviso(p_pedido, p_tipo)->'variaveis'->>p_i
$$;
create or replace function t_conectar(p_salao uuid) returns void language plpgsql as $$
begin
  perform t_servidor(format($q$select to_jsonb(public.whatsapp_loja_gravar(%L::uuid,
    '102030405060', '908070605040', '+55 11 98111-3310', 'Grs', 'EAAtokendaloja', true, null,
    '{"pedihub_pedido_confirmado":"APPROVED"}'::jsonb)::text)$q$, p_salao));
end $$;
-- A fila da casa, como o worker chama (sem imprimir o token).
create or replace function t_fila(p_salao uuid default null) returns jsonb language plpgsql as $$
declare r jsonb;
begin
  set local role service_role;
  select coalesce(jsonb_agg(jsonb_build_object('tipo', x.tipo, 'salao', x.salao_id, 'modelo', x.modelo,
           'nvars', jsonb_array_length(x.variaveis), 'waba', x.waba_id, 'modelos', x.modelos,
           'completo', x.completo, 'temToken', x.token is not null)), '[]'::jsonb)
    into r from public.notificacao_proxima_loja(10, p_salao) x;
  reset role;
  return r;
end $$;

\echo ''
\echo '1. O "pedido aceito" completo'
select t_pedir('lanche-102', '51021000-0000-0000-0000-0000000000b1', 'entrega', 'Cidade Nova') as p1 \gset
-- Como o cliente montou: um item com opção e observação, outro com dois grupos, troco e observação do pedido.
update public.pedido_itens set nome = 'X-Salada', observacao = 'sem cebola' where pedido_id = :'p1';
insert into public.pedido_itens (pedido_id, nome, preco, quantidade, ordem) values
  (:'p1', 'Milk-shake — Sabor: Morango', 18, 1, 5),
  (:'p1', 'X-Tudo · Adicionais: bacon, ovo · Ponto: bem passado', 17, 2, 6);
update public.pedidos set troco_para = 100, observacao = 'tocar a campainha',
       endereco = endereco || '{"complemento":"ap 3"}' where id = :'p1';
select t_aviso(:'p1', 'pedido_confirmado') as a1 \gset
select t_texto('o modelo completo, com 8 valores', (:'a1'::jsonb->>'modelo') || ' · ' || jsonb_array_length(:'a1'::jsonb->'variaveis'),
  'pedihub_pedido_completo · 8');
select t_texto('{{1}} o primeiro nome do cliente', t_var(:'p1', 'pedido_confirmado', 0), 'Alessandro');
select t_texto('{{3}} a lanchonete', t_var(:'p1', 'pedido_confirmado', 2), 'Lanchonete do Zé');
select t_texto('{{4}} os itens: opção, observação e valor de cada um, e a observação do pedido',
  t_var(:'p1', 'pedido_confirmado', 3),
  '1x X-Salada, obs.: sem cebola (R$ 22,00) · 1x Milk-shake, Sabor: Morango (R$ 18,00) · 2x X-Tudo, Adicionais: bacon, ovo; Ponto: bem passado (R$ 34,00) · Obs. do pedido: tocar a campainha');
select t_texto('{{5}} o endereço da entrega', t_var(:'p1', 'pedido_confirmado', 4),
  'Entrega: Rua das Flores, 120 · ap 3 · Cidade Nova');
select t_texto('{{6}} o pagamento com o troco', t_var(:'p1', 'pedido_confirmado', 5), 'Dinheiro, troco para R$ 100,00');
select t_texto('{{7}} o total com a taxa de entrega', t_var(:'p1', 'pedido_confirmado', 6),
  public.reais((select total from public.pedidos where id = :'p1')) || ' (com R$ 5,00 de entrega)');
select t_texto('{{8}} a previsão da casa', t_var(:'p1', 'pedido_confirmado', 7), '30 a 40 min');
select t_texto('o botão leva o código do pedido', :'a1'::jsonb->>'botao', (select token::text from public.pedidos where id = :'p1'));

\echo ''
\echo '2. Nenhum valor com quebra de linha, tab ou espaço demais (a Meta recusa)'
update public.pedido_itens set observacao = E'sem cebola\n\ne sem    tomate' where pedido_id = :'p1' and nome = 'X-Salada';
select t_verdade('a observação com quebra de linha vira uma linha só',
  not exists (select 1 from jsonb_array_elements_text(t_aviso(:'p1', 'pedido_confirmado')->'variaveis') v
               where v ~ E'[\\n\\t]' or v ~ ' {5,}' or btrim(v) = ''));
select t_verdade('e continua lá', position('sem cebola e sem tomate' in t_var(:'p1', 'pedido_confirmado', 3)) > 0);

\echo ''
\echo '3. Muitos itens'
insert into public.pedido_itens (pedido_id, nome, preco, quantidade, ordem)
  select :'p1', 'Lanche especial da casa número ' || g || ' com bastante coisa', 25, 1, 10 + g from generate_series(1, 30) g;
select t_verdade('para antes do tamanho que a Meta aceita', length(t_var(:'p1', 'pedido_confirmado', 3)) <= 700);
select t_verdade('e diz quantos faltam', t_var(:'p1', 'pedido_confirmado', 3) ~ 'e mais \d+ itens \(veja no botão\)');
select t_verdade('a observação do pedido continua no fim', t_var(:'p1', 'pedido_confirmado', 3) ~ 'Obs. do pedido: tocar a campainha$');
delete from public.pedido_itens where pedido_id = :'p1' and ordem > 10;

\echo ''
\echo '4. Saiu para entrega'
update public.pedidos set entregador = 'João' where id = :'p1';
select t_aviso(:'p1', 'pedido_a_caminho') as a2 \gset
select t_texto('o modelo de saída, com 6 valores', (:'a2'::jsonb->>'modelo') || ' · ' || jsonb_array_length(:'a2'::jsonb->'variaveis'),
  'pedihub_pedido_saiu · 6');
select t_texto('o endereço com o entregador', t_var(:'p1', 'pedido_a_caminho', 3),
  'Entrega: Rua das Flores, 120 · ap 3 · Cidade Nova · entregador João');
select t_texto('o total sem o detalhe, e o pagamento',
  t_var(:'p1', 'pedido_a_caminho', 4) || ' | ' || t_var(:'p1', 'pedido_a_caminho', 5),
  public.reais((select total from public.pedidos where id = :'p1')) || ' | Dinheiro, troco para R$ 100,00');
select t_verdade('com o botão', (:'a2'::jsonb->>'botao') is not null);

\echo ''
\echo '5. Retirada, mesa e o Pix'
select t_pedir('lanche-102', '51021000-0000-0000-0000-0000000000b1', 'retirada', null) as p2 \gset
select t_texto('pronto para retirar: onde buscar, sem botão',
  (t_aviso(:'p2', 'pedido_pronto')->>'modelo') || ' · ' || t_var(:'p2', 'pedido_pronto', 3) || ' · ' || coalesce(t_aviso(:'p2', 'pedido_pronto')->>'botao', 'sem botão'),
  'pedihub_pedido_retirar · Retirar em: Rua Principal, 45 · Centro · sem botão');
select t_texto('no aceite: "Retirada"', t_var(:'p2', 'pedido_confirmado', 4), 'Retirada: Rua Principal, 45 · Centro');
select t_texto('retirada não tem taxa no total', t_var(:'p2', 'pedido_confirmado', 6), 'R$ 22,00');
update public.pedidos set pagamento = 'pix' where id = :'p2';
select t_texto('Pix por pagar: com a chave da casa', t_var(:'p2', 'pedido_confirmado', 5), 'Pix, chave: 11962100001');
update public.pedidos set pago_em = now() where id = :'p2';
select t_texto('Pix pago: "já pago", sem a chave', t_var(:'p2', 'pedido_confirmado', 5), 'Pix, já pago');
update public.pedidos set tipo_entrega = 'mesa', mesa = '4' where id = :'p2';
select t_texto('mesa', t_var(:'p2', 'pedido_confirmado', 4), 'Mesa 4');
update public.saloes set endereco = to_jsonb('Av. Brasil, 900 - Centro'::text) where id = '51020000-0000-0000-0000-00000000000a';
update public.pedidos set tipo_entrega = 'retirada' where id = :'p2';
select t_texto('o endereço da casa no formato antigo (uma linha só)', t_var(:'p2', 'pedido_pronto', 3), 'Retirar em: Av. Brasil, 900 - Centro');
select t_texto('o cancelado continua o de antes (sem completo)', coalesce(t_aviso(:'p2', 'pedido_cancelado')::text, 'null'), 'null');

\echo ''
\echo '6. A fila da casa: o completo e o curto de reserva'
select t_conectar('51020000-0000-0000-0000-00000000000a');
select t_pedir('lanche-102', '51021000-0000-0000-0000-0000000000b1', 'entrega', 'Cidade Nova') as p3 \gset
select t_como('a1020000-0000-0000-0000-00000000000a',
  format('select public.mudar_status_pedido(%L::uuid, %L)', :'p3', 'em_preparo')) as x \gset
select t_fila() as f \gset
select t_texto('uma só, da casa, com o token',
  jsonb_array_length(:'f'::jsonb) || ' · ' || (:'f'::jsonb->0->>'tipo') || ' · ' || (:'f'::jsonb->0->>'temToken'),
  '1 · pedido_confirmado · true');
select t_texto('o curto de reserva continua lá', (:'f'::jsonb->0->>'modelo') || ' · ' || (:'f'::jsonb->0->>'nvars'),
  'pedihub_pedido_confirmado · 5');
select t_texto('e o completo junto', (:'f'::jsonb->0->'completo'->>'modelo') || ' · ' || jsonb_array_length(:'f'::jsonb->0->'completo'->'variaveis'),
  'pedihub_pedido_completo · 8');
select t_texto('a conta e os modelos que a casa tem (para criar os que faltam)',
  (:'f'::jsonb->0->>'waba') || ' · ' || (:'f'::jsonb->0->'modelos'->>'pedihub_pedido_confirmado'), '102030405060 · APPROVED');

\echo ''
\echo '7. O envio na hora: só a fila da casa que pediu'
select t_conectar('51020000-0000-0000-0000-00000000000b');
select t_pedir('outra-102', '51021000-0000-0000-0000-0000000000b2', 'entrega', 'Centro') as p4 \gset
select t_como('a1020000-0000-0000-0000-00000000000c',
  format('select public.mudar_status_pedido(%L::uuid, %L)', :'p4', 'em_preparo')) as x \gset
select t_pedir('lanche-102', '51021000-0000-0000-0000-0000000000b1', 'entrega', 'Cidade Nova') as p5 \gset
select t_como('a1020000-0000-0000-0000-00000000000a',
  format('select public.mudar_status_pedido(%L::uuid, %L)', :'p5', 'em_preparo')) as x \gset
select t_fila('51020000-0000-0000-0000-00000000000a') as f2 \gset
select t_texto('o painel do Zé leva só o aviso do Zé',
  (select string_agg(x->>'salao', ',') from jsonb_array_elements(:'f2'::jsonb) x), '51020000-0000-0000-0000-00000000000a');
select t_texto('o da outra casa fica para o despertador',
  (select status from public.notificacoes where pedido_id = :'p4' and tipo = 'pedido_confirmado'), 'pendente');
select t_texto('e o despertador (sem casa) leva', (select string_agg(x->>'salao', ',') from jsonb_array_elements(t_fila()) x),
  '51020000-0000-0000-0000-00000000000b');

\echo ''
\echo '8. As portas'
select t_texto('o painel não monta o aviso (função do servidor)',
  erro_de($q$select t_como('a1020000-0000-0000-0000-00000000000a', 'select public.aviso_completo(gen_random_uuid(), ''pedido_confirmado'')')$q$),
  'permission denied for function aviso_completo');
select t_texto('nem toma a fila da casa',
  erro_de($q$select t_como('a1020000-0000-0000-0000-00000000000a', 'select to_jsonb(count(*)) from public.notificacao_proxima_loja(1, ''51020000-0000-0000-0000-00000000000a'')')$q$),
  'permission denied for function notificacao_proxima_loja');
select t_texto('o anônimo também não', erro_de($q$select t_como(null, 'select to_jsonb(public.itens_do_aviso(gen_random_uuid()))')$q$),
  'permission denied for function itens_do_aviso');
select t_texto('uma versão só da fila da casa (a do 101 saiu)',
  (select count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'notificacao_proxima_loja'), '1');

\echo ''
\echo 'WhatsApp da lanchonete com o pedido completo: tudo certo.'
