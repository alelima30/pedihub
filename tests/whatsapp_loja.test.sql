-- ===========================================================================
-- PediHub — o WhatsApp da lanchonete, conectado pela Meta (101)
--
-- "O que eu quero é conectar o WhatsApp da lanchonete."
--   1. sem conexão, nada muda: o painel lê "não conectado", o "pedido novo"
--      entra na fila como antes, e a fila da casa não pega nada;
--   2. conectada (o servidor grava): o painel lê o número e o estado, nunca o
--      token;
--   3. as portas: o anônimo e outra casa não leem; a recepção lê mas não
--      liga nem desliga aviso; o painel não chama as funções do servidor;
--   4. a fila da casa: o "pedido aceito" sai pela fila DELA (com o número e o
--      token dela), a fila central não pega, e o que saiu não conta na
--      franquia do plano;
--   5. "pedido novo" não vai para a casa conectada (o próprio número);
--   6. o aviso que a casa desliga nem entra na fila;
--   7. sem cartão: a casa para, e nem a fila central pega o aviso dela;
--      "Conferir de novo" religa;
--   8. o que saiu de cada pedido, para o cartão do pedido;
--   9. desconectar.
-- ===========================================================================
\set ON_ERROR_STOP on

insert into auth.users (id) values ('a1010000-0000-0000-0000-00000000000a'), ('a1010000-0000-0000-0000-00000000000b'),
  ('a1010000-0000-0000-0000-00000000000c');
insert into public.perfis (id, nome, telefone) values
  ('a1010000-0000-0000-0000-00000000000a', 'Dona Lu', '+5511962000001'),
  ('a1010000-0000-0000-0000-00000000000b', 'Caixa Bia', '+5511962000002'),
  ('a1010000-0000-0000-0000-00000000000c', 'Dono de Outra', '+5511962000003')
on conflict (id) do update set nome = excluded.nome, telefone = excluded.telefone;
insert into public.saloes (id, slug, nome, status, fuso, whatsapp, cfg) values
  ('51010000-0000-0000-0000-00000000000a', 'lanche-101', 'Lanche do 101', 'ativo', 'America/Sao_Paulo', '(11) 98111-3310',
   '{"pedidos":{"taxas":[{"bairro":"Centro","taxa":5}]},"pagamentos":{"formas":["pix","dinheiro"],"pix":"11962000001"}}'),
  ('51010000-0000-0000-0000-00000000000b', 'outra-101', 'Outra do 101', 'ativo', 'America/Sao_Paulo', null, '{}');
insert into public.assinaturas (salao_id, plano, status, vence_em) values
  ('51010000-0000-0000-0000-00000000000a', 'individual', 'ativa', current_date + 20),
  ('51010000-0000-0000-0000-00000000000b', 'individual', 'ativa', current_date + 20)
on conflict (salao_id) do update set plano = excluded.plano, status = excluded.status, vence_em = excluded.vence_em;
insert into public.vinculos (perfil_id, salao_id, papel, status) values
  ('a1010000-0000-0000-0000-00000000000a', '51010000-0000-0000-0000-00000000000a', 'dono', 'ativo'),
  ('a1010000-0000-0000-0000-00000000000b', '51010000-0000-0000-0000-00000000000a', 'recepcao', 'ativo'),
  ('a1010000-0000-0000-0000-00000000000c', '51010000-0000-0000-0000-00000000000b', 'dono', 'ativo');
insert into public.produtos (id, salao_id, nome, preco, ativo, venda_online, preco_visivel) values
  ('51011000-0000-0000-0000-0000000000b1', '51010000-0000-0000-0000-00000000000a', 'X-Tudo', 30, true, true, true);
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
create or replace function t_quem(p text) returns uuid language sql as $$
  select case when p is null then null else ('a1010000-0000-0000-0000-00000000000' || p)::uuid end
$$;
create or replace function t_pedir(p_entrega text default 'retirada') returns uuid language plpgsql as $$
declare r jsonb; v uuid;
begin
  r := t_como(null, format('select public.fazer_pedido(%L, %L::jsonb)', 'lanche-101',
       jsonb_build_object('nome', 'Joana Lima', 'telefone', '11977002' || lpad((random() * 999)::int::text, 3, '0'),
         'entrega', p_entrega, 'pagamento', 'dinheiro',
         'endereco', jsonb_build_object('rua', 'Rua das Flores', 'numero', '45', 'bairro', 'Centro'),
         'itens', jsonb_build_array(jsonb_build_object('produto', '51011000-0000-0000-0000-0000000000b1', 'quantidade', 2)))::text));
  select id into v from public.pedidos where salao_id = '51010000-0000-0000-0000-00000000000a' and numero = (r ->> 'numero')::int;
  return v;
end $$;
create or replace function t_mudar(p_pedido uuid, p_status text) returns jsonb language sql as $$
  select t_como(t_quem('a'), format('select public.mudar_status_pedido(%L::uuid, %L)', p_pedido, p_status))
$$;
create or replace function t_tem(p_pedido uuid, p_tipo text) returns boolean language sql as $$
  select exists (select 1 from public.notificacoes where pedido_id = p_pedido and tipo = p_tipo)
$$;
-- A fila da casa, como o worker chama: devolve o que tomou (sem o token, para o teste não imprimir segredo).
create or replace function t_fila_loja() returns jsonb language plpgsql as $$
declare r jsonb;
begin
  set local role service_role;
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'tipo', x.tipo, 'phone', x.phone_id,
           'temToken', x.token is not null, 'modelo', x.modelo, 'nvars', jsonb_array_length(x.variaveis))), '[]'::jsonb)
    into r from public.notificacao_proxima_loja(10) x;
  reset role;
  return r;
end $$;
create or replace function t_fila_central() returns jsonb language plpgsql as $$
declare r jsonb;
begin
  set local role service_role;
  select coalesce(jsonb_agg(x.id), '[]'::jsonb) into r from public.notificacao_proxima(50) x
   where x.salao_id = '51010000-0000-0000-0000-00000000000a';
  reset role;
  return r;
end $$;
-- A fila central de verdade toma o que pega; devolve à fila para não sujar o resto do teste.
create or replace function t_devolver() returns void language sql as $$
  update public.notificacoes set status = 'pendente', proxima_em = null
   where salao_id = '51010000-0000-0000-0000-00000000000a' and status = 'enviando' and not pela_loja
$$;
create or replace function t_conectar() returns void language plpgsql as $$
begin
  perform t_servidor($q$select to_jsonb(public.whatsapp_loja_gravar('51010000-0000-0000-0000-00000000000a',
    '102030405060', '908070605040', '+55 11 98111-3310', 'Lanche do 101', 'EAAtokendaloja', true, null,
    '{"pedihub_pedido_confirmado":"PENDING"}'::jsonb)::text)$q$);
end $$;

\echo ''
\echo '1. Sem conexão, nada muda'
select t_texto('o painel lê "não conectado"',
  t_como(t_quem('a'), $$select public.whatsapp_da_loja('51010000-0000-0000-0000-00000000000a')$$)::text, '{"conectado": false}');
select t_pedir() as p0 \gset
select t_verdade('o "pedido novo" entra na fila como antes', t_tem(:'p0', 'pedido_novo'));
select t_mudar(:'p0', 'em_preparo') as x \gset
select t_verdade('o "pedido aceito" entra na fila', t_tem(:'p0', 'pedido_confirmado'));
select t_texto('a fila da casa não pega nada', t_fila_loja()::text, '[]');
select t_texto('o cartão do pedido: nada (casa sem conexão)',
  t_como(t_quem('a'), $$select public.whatsapp_avisos_dos_pedidos('51010000-0000-0000-0000-00000000000a')$$)::text, '[]');
update public.notificacoes set status = 'cancelado' where pedido_id = :'p0';

\echo ''
\echo '2. Conectada'
select t_conectar();
select t_como(t_quem('a'), $$select public.whatsapp_da_loja('51010000-0000-0000-0000-00000000000a')$$) as w \gset
select t_texto('o painel lê o número, o nome e o estado',
  (:'w'::jsonb->>'conectado') || ' · ' || (:'w'::jsonb->>'telefone') || ' · ' || (:'w'::jsonb->>'nome') || ' · ' || (:'w'::jsonb->>'estado'),
  'true · +55 11 98111-3310 · Lanche do 101 · ligado');
select t_verdade('e nunca o token', position('EAAtoken' in :'w') = 0 and not (:'w'::jsonb ? 'token'));
select t_texto('os quatro avisos nascem ligados',
  (select string_agg(k || '=' || (:'w'::jsonb->'avisos'->>k), ' ' order by k) from jsonb_object_keys(:'w'::jsonb->'avisos') k),
  'pedido_a_caminho=true pedido_cancelado=true pedido_confirmado=true pedido_pronto=true');
select t_texto('a recepção também lê', t_como(t_quem('b'), $$select public.whatsapp_da_loja('51010000-0000-0000-0000-00000000000a')$$)->>'estado', 'ligado');

\echo ''
\echo '3. As portas'
select t_texto('o anônimo não lê', erro_de($$select t_como(null, 'select public.whatsapp_da_loja(''51010000-0000-0000-0000-00000000000a'')')$$),
  'permission denied for function whatsapp_da_loja');
select t_texto('outra casa não lê', erro_de($$select t_como(t_quem('c'), 'select public.whatsapp_da_loja(''51010000-0000-0000-0000-00000000000a'')')$$),
  'Sem permissão neste restaurante.');
select t_texto('a recepção não desliga aviso', erro_de($$select t_como(t_quem('b'), 'select public.whatsapp_avisos_gravar(''51010000-0000-0000-0000-00000000000a'', ''{"pedido_pronto":false}'')')$$),
  'Só o dono ou quem administra conecta o WhatsApp.');
select t_texto('a recepção não conecta', erro_de($$select t_como(t_quem('b'), 'select to_jsonb(public.whatsapp_posso_conectar(''51010000-0000-0000-0000-00000000000a''))')$$),
  'Só o dono ou quem administra conecta o WhatsApp.');
select t_texto('o dono conecta', t_como(t_quem('a'), $$select to_jsonb(public.whatsapp_posso_conectar('51010000-0000-0000-0000-00000000000a'))$$)::text, 'true');
select t_texto('o painel não lê o token (função do servidor)', erro_de($$select t_como(t_quem('a'), 'select public.whatsapp_loja_ler(''51010000-0000-0000-0000-00000000000a'')')$$),
  'permission denied for function whatsapp_loja_ler');
select t_texto('o painel não toma a fila da casa', erro_de($$select t_como(t_quem('a'), 'select to_jsonb(count(*)) from public.notificacao_proxima_loja(1)')$$),
  'permission denied for function notificacao_proxima_loja');
select t_texto('o painel não grava a conexão', erro_de($$select t_como(t_quem('a'), 'select to_jsonb(public.whatsapp_loja_desligar(''51010000-0000-0000-0000-00000000000a'')::text)')$$),
  'permission denied for function whatsapp_loja_desligar');
select t_texto('a tabela não abre para o painel', erro_de($$select t_como(t_quem('a'), 'select to_jsonb(count(*)) from public.whatsapp_lojas')$$),
  'permission denied for table whatsapp_lojas');

\echo ''
\echo '4. A fila da casa'
select t_pedir() as p1 \gset
select t_verdade('5. "pedido novo" não vai para a casa conectada', not t_tem(:'p1', 'pedido_novo'));
select t_mudar(:'p1', 'em_preparo') as x \gset
select t_verdade('o "pedido aceito" entra na fila', t_tem(:'p1', 'pedido_confirmado'));
select t_texto('a fila central não pega', t_fila_central()::text, '[]');
select t_devolver();
select t_fila_loja() as f \gset
select t_texto('a fila da casa pega, com o número dela, o token e o modelo',
  (select string_agg((x->>'tipo') || ' · ' || (x->>'phone') || ' · ' || (x->>'temToken') || ' · ' || (x->>'modelo') || ' · ' || (x->>'nvars'), ' | ')
     from jsonb_array_elements(:'f'::jsonb) x),
  'pedido_confirmado · 908070605040 · true · pedihub_pedido_confirmado · 5');
select t_texto('marcada "enviando", pela loja',
  (select status || ' · ' || pela_loja from public.notificacoes where pedido_id = :'p1' and tipo = 'pedido_confirmado'), 'enviando · true');
select t_texto('tomada uma vez só', t_fila_loja()::text, '[]');
select t_servidor(format($q$select to_jsonb(public.notificacao_resultado(%L::uuid, true, 'wamid.LOJA1', null, null)::text)$q$,
  :'f'::jsonb->0->>'id')) as x \gset
select t_texto('o resultado é o de sempre: enviado',
  (select status from public.notificacoes where pedido_id = :'p1' and tipo = 'pedido_confirmado'), 'enviado');
select t_texto('o painel conta 1 no mês', t_como(t_quem('a'), $$select public.whatsapp_da_loja('51010000-0000-0000-0000-00000000000a')$$)->>'noMes', '1');
select t_texto('e não conta na franquia do plano', (select public.mensagens_no_mes('51010000-0000-0000-0000-00000000000a'))::text, '0');
select t_verdade('a franquia não segura a casa conectada', public.pode_enviar_tipo('51010000-0000-0000-0000-00000000000a', 'pedido_pronto'));
select t_servidor($q$select to_jsonb(public.notificacao_status('wamid.LOJA1', 'lido')::text)$q$) as x \gset
select t_texto('o aviso de lido da Meta vale igual',
  (select status from public.notificacoes where pedido_id = :'p1' and tipo = 'pedido_confirmado'), 'lido');

\echo ''
\echo '6. O aviso que a casa desliga'
select t_como(t_quem('a'), $$select public.whatsapp_avisos_gravar('51010000-0000-0000-0000-00000000000a', '{"pedido_pronto":false,"pedido_novo":true,"invasor":"x"}')$$) as av \gset
select t_texto('o dono desliga o "pronto"; o que não é aviso da casa fica de fora',
  (select string_agg(k || '=' || (:'av'::jsonb->>k), ' ' order by k) from jsonb_object_keys(:'av'::jsonb) k),
  'pedido_a_caminho=true pedido_cancelado=true pedido_confirmado=true pedido_pronto=false');
select t_mudar(:'p1', 'pronto') as x \gset
select t_verdade('pronto para retirada: nem entra na fila', not t_tem(:'p1', 'pedido_pronto'));
select t_como(t_quem('a'), $$select public.whatsapp_avisos_gravar('51010000-0000-0000-0000-00000000000a', '{"pedido_pronto":true}')$$) as x \gset

\echo ''
\echo '7. Sem cartão'
select t_pedir() as p2 \gset
select t_servidor($q$select to_jsonb(public.whatsapp_loja_estado('51010000-0000-0000-0000-00000000000a', 'sem_cartao', 'Falta o cartão na Meta.')::text)$q$) as x \gset
select t_mudar(:'p2', 'em_preparo') as x \gset
select t_texto('a casa para: a fila dela não pega', t_fila_loja()::text, '[]');
select t_texto('e nem a fila central (nunca sai do número central)', t_fila_central()::text, '[]');
select t_devolver();
select t_texto('o painel lê "sem_cartao", com o motivo',
  (select (x->>'estado') || ' · ' || (x->>'erro') from (select t_como(t_quem('a'), $$select public.whatsapp_da_loja('51010000-0000-0000-0000-00000000000a')$$) x) y),
  'sem_cartao · Falta o cartão na Meta.');
select t_servidor($q$select to_jsonb(public.whatsapp_loja_modelos('51010000-0000-0000-0000-00000000000a', '{"pedihub_pedido_confirmado":"APPROVED"}', true)::text)$q$) as x \gset
select t_texto('"Conferir de novo" religa, e o aviso que esperava sai',
  (select string_agg(x->>'tipo', ',') from jsonb_array_elements(t_fila_loja()) x), 'pedido_confirmado');
select t_texto('os modelos conferidos', t_como(t_quem('a'), $$select public.whatsapp_da_loja('51010000-0000-0000-0000-00000000000a')$$)->'modelos'->>'pedihub_pedido_confirmado', 'APPROVED');

\echo ''
\echo '8. O que saiu de cada pedido'
select t_como(t_quem('b'), $$select public.whatsapp_avisos_dos_pedidos('51010000-0000-0000-0000-00000000000a')$$) as ap \gset
select t_texto('o "aceito" do primeiro pedido: lido',
  (select x->>'status' from jsonb_array_elements(:'ap'::jsonb) x where x->>'pedido' = :'p1' and x->>'tipo' = 'pedido_confirmado'), 'lido');
select t_texto('o do segundo: enviando',
  (select x->>'status' from jsonb_array_elements(:'ap'::jsonb) x where x->>'pedido' = :'p2'), 'enviando');
select t_texto('o cancelado de antes de conectar não aparece',
  (select count(*) from jsonb_array_elements(:'ap'::jsonb) x where x->>'pedido' = :'p0')::text, '0');
select t_texto('outra casa não lê', erro_de($$select t_como(t_quem('c'), 'select public.whatsapp_avisos_dos_pedidos(''51010000-0000-0000-0000-00000000000a'')')$$),
  'Sem permissão neste restaurante.');

\echo ''
\echo '9. Desconectar'
select t_servidor($q$select to_jsonb(public.whatsapp_loja_desligar('51010000-0000-0000-0000-00000000000a')::text)$q$) as x \gset
select t_texto('o painel volta a "não conectado"',
  t_como(t_quem('a'), $$select public.whatsapp_da_loja('51010000-0000-0000-0000-00000000000a')$$)::text, '{"conectado": false}');
select t_verdade('o token saiu do banco', not exists (select 1 from public.whatsapp_lojas where salao_id = '51010000-0000-0000-0000-00000000000a'));
select t_pedir() as p3 \gset
select t_verdade('e o "pedido novo" volta a entrar na fila', t_tem(:'p3', 'pedido_novo'));

\echo ''
\echo 'WhatsApp da lanchonete: tudo certo.'
