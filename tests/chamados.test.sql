-- ===========================================================================
-- PediHub — o suporte por chamado (96)
--
-- "No suporte, em vez de WhatsApp, pode ser outra coisa?" O chamado:
--   1. o restaurante abre (com a tela e o aparelho), e a conversa começa;
--   2. quem vê: a gestão vê todos; o resto da equipe, só os seus; outro
--      restaurante e quem não é da casa, nada;
--   3. a plataforma vê todos, lê, responde e fecha; o modo suporte não abre
--      chamado em nome do restaurante;
--   4. a resposta acende o sino de quem não leu, e toca no celular de quem abriu;
--   5. o restaurante responde de novo (reabre) e dá por resolvido;
--   6. os limites: textos, assunto e o freio de 10 chamados por dia.
-- ===========================================================================
\set ON_ERROR_STOP on
insert into auth.users (id) values ('a9600000-0000-0000-0000-00000000000a'),
  ('a9600000-0000-0000-0000-00000000000b'), ('a9600000-0000-0000-0000-00000000000c'),
  ('a9600000-0000-0000-0000-00000000000d'), ('a9600000-0000-0000-0000-00000000000e');
insert into public.perfis (id, nome, telefone, super_admin) values
  ('a9600000-0000-0000-0000-00000000000a', 'Dona 96', '+5511969600001', false),
  ('a9600000-0000-0000-0000-00000000000b', 'Caixa 96', '+5511969600002', false),
  ('a9600000-0000-0000-0000-00000000000c', 'Garçom 96', '+5511969600003', false),
  ('a9600000-0000-0000-0000-00000000000d', 'Dono de Fora', '+5511969600004', false),
  ('a9600000-0000-0000-0000-00000000000e', 'Plataforma 96', '+5511969600005', true)
on conflict (id) do update set nome = excluded.nome, telefone = excluded.telefone, super_admin = excluded.super_admin;
insert into public.saloes (id, slug, nome, status) values
  ('59600000-0000-0000-0000-00000000000a', 'lanche-96', 'Lanche do 96', 'ativo'),
  ('59600000-0000-0000-0000-00000000000b', 'pizza-96', 'Pizza de Fora', 'ativo');
insert into public.vinculos (perfil_id, salao_id, papel, status) values
  ('a9600000-0000-0000-0000-00000000000a', '59600000-0000-0000-0000-00000000000a', 'dono', 'ativo'),
  ('a9600000-0000-0000-0000-00000000000b', '59600000-0000-0000-0000-00000000000a', 'recepcao', 'ativo'),
  ('a9600000-0000-0000-0000-00000000000c', '59600000-0000-0000-0000-00000000000a', 'profissional', 'ativo'),
  ('a9600000-0000-0000-0000-00000000000d', '59600000-0000-0000-0000-00000000000b', 'dono', 'ativo');
-- O caixa ligou os avisos no celular.
insert into public.push_aparelhos (salao_id, perfil_id, endpoint, p256dh, auth, rotulo) values
  ('59600000-0000-0000-0000-00000000000a', 'a9600000-0000-0000-0000-00000000000b',
   'https://push.exemplo/caixa96', repeat('k', 40), repeat('a', 16), 'Celular · Chrome');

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
-- Quem, pela letra: a dona, b caixa, c garçom, d dono de fora, e plataforma.
create or replace function t_q(p text) returns uuid language sql as $$
  select ('a9600000-0000-0000-0000-00000000000' || p)::uuid $$;
create or replace function t_erro(p_quem text, p_sql text) returns text language plpgsql as $$
begin
  perform t_como(t_q(p_quem), p_sql);
  return null;
exception when others then
  return sqlerrm;
end $$;
create temp table t_ids (nome text primary key, id uuid);
grant all on t_ids to authenticated, anon;

\echo ''
\echo '1. O restaurante abre o chamado'
insert into t_ids select 'caixa', (t_como(t_q('b'), $q$select public.abrir_chamado(
  '59600000-0000-0000-0000-00000000000a', '  A impressora não imprime  ',
  'Liguei a impressora e o pedido não sai.', 'Pedidos', 'Celular Android · Chrome')$q$) ->> 'id')::uuid;
insert into t_ids select 'garcom', (t_como(t_q('c'), $q$select public.abrir_chamado(
  '59600000-0000-0000-0000-00000000000a', 'Mesa não fecha', 'A conta da mesa 3 não fecha.', 'Mesas', null)$q$) ->> 'id')::uuid;
select t_verdade('o caixa abriu o chamado dele', (select id from t_ids where nome = 'caixa') is not null);
select t_texto('o assunto fica sem os espaços das pontas',
  (select assunto from public.chamados where id = (select id from t_ids where nome = 'caixa')), 'A impressora não imprime');
select t_texto('e guarda a tela e o aparelho',
  (select tela || ' | ' || aparelho from public.chamados where id = (select id from t_ids where nome = 'caixa')),
  'Pedidos | Celular Android · Chrome');
select t_texto('começa esperando o suporte',
  (select status from public.chamados where id = (select id from t_ids where nome = 'caixa')), 'aberto');
select t_texto('a primeira mensagem é do restaurante, com o nome de quem escreveu',
  (select de || ' · ' || autor_nome || ' · ' || texto from public.chamado_mensagens
    where chamado_id = (select id from t_ids where nome = 'caixa')),
  'restaurante · Caixa 96 · Liguei a impressora e o pedido não sai.');
select t_verdade('cada chamado ganha um número',
  (select count(distinct numero) from public.chamados where salao_id = '59600000-0000-0000-0000-00000000000a') = 2);

\echo ''
\echo '2. Quem vê o quê'
select t_igual('a dona vê os 2 chamados da casa',
  jsonb_array_length(t_como(t_q('a'), $q$select public.chamados_do_restaurante('59600000-0000-0000-0000-00000000000a')$q$)), 2);
select t_igual('o caixa vê só o dele',
  jsonb_array_length(t_como(t_q('b'), $q$select public.chamados_do_restaurante('59600000-0000-0000-0000-00000000000a')$q$)), 1);
select t_texto('e é o da impressora',
  t_como(t_q('b'), $q$select public.chamados_do_restaurante('59600000-0000-0000-0000-00000000000a')$q$) -> 0 ->> 'assunto',
  'A impressora não imprime');
select t_texto('o garçom não abre o chamado do caixa',
  t_erro('c', format('select public.ver_chamado(%L)', (select id from t_ids where nome = 'caixa'))),
  'Este chamado não é seu, ou não existe mais.');
select t_texto('o dono de outro restaurante não lista os chamados desta casa',
  t_erro('d', $q$select public.chamados_do_restaurante('59600000-0000-0000-0000-00000000000a')$q$),
  'Só a equipe do restaurante vê os chamados dele.');
select t_texto('nem abre um deles',
  t_erro('d', format('select public.ver_chamado(%L)', (select id from t_ids where nome = 'caixa'))),
  'Este chamado não é seu, ou não existe mais.');
select t_texto('nem escreve nele',
  t_erro('d', format('select public.responder_chamado(%L, %L)', (select id from t_ids where nome = 'caixa'), 'oi')),
  'Este chamado não é seu, ou não existe mais.');
select t_texto('nem abre chamado em nome desta casa',
  t_erro('d', $q$select public.abrir_chamado('59600000-0000-0000-0000-00000000000a', 'Teste', 'Teste de fora')$q$),
  'Só a equipe do restaurante abre chamado. No modo suporte, responda pelo painel da plataforma.');
select t_verdade('sem login, nada', recusado($q$select t_como(null,
  'select public.chamados_do_restaurante(''59600000-0000-0000-0000-00000000000a'')')$q$));
select t_verdade('as tabelas não se leem direto', recusado($q$select t_como(t_q('a'),
  'select to_jsonb(count(*)) from public.chamados')$q$));
select t_verdade('nem as mensagens', recusado($q$select t_como(t_q('a'),
  'select to_jsonb(count(*)) from public.chamado_mensagens')$q$));
select t_texto('quem não é da plataforma não lista os chamados de todos',
  t_erro('a', 'select public.chamados_plataforma()'), 'Só a plataforma vê os chamados de suporte.');
select t_texto('nem responde como suporte',
  t_erro('a', format('select public.responder_chamado_plataforma(%L, %L)', (select id from t_ids where nome = 'caixa'), 'oi')),
  'Só a plataforma responde os chamados.');

\echo ''
\echo '3. A plataforma lê, responde e fecha'
select t_igual('a plataforma vê os 2 chamados',
  jsonb_array_length(t_como(t_q('e'), 'select public.chamados_plataforma()')), 2);
select t_verdade('com o restaurante e a mensagem nova marcada',
  (select bool_and((x ->> 'novo')::boolean and x ->> 'salao' = 'Lanche do 96')
     from jsonb_array_elements(t_como(t_q('e'), 'select public.chamados_plataforma()')) x));
select t_texto('o modo suporte não abre chamado em nome do restaurante',
  t_erro('e', $q$select public.abrir_chamado('59600000-0000-0000-0000-00000000000a', 'Teste', 'Pela plataforma')$q$),
  'Só a equipe do restaurante abre chamado. No modo suporte, responda pelo painel da plataforma.');
select t_igual('ao abrir, a conversa vem inteira',
  jsonb_array_length(t_como(t_q('e'), format('select public.ver_chamado_plataforma(%L)',
    (select id from t_ids where nome = 'caixa'))) -> 'mensagens'), 1);
select t_falso('e deixa de ser novidade para o suporte',
  (select (x ->> 'novo')::boolean from jsonb_array_elements(t_como(t_q('e'), 'select public.chamados_plataforma()')) x
    where (x ->> 'id')::uuid = (select id from t_ids where nome = 'caixa')));
select t_texto('o suporte responde',
  t_como(t_q('e'), format('select public.responder_chamado_plataforma(%L, %L)',
    (select id from t_ids where nome = 'caixa'), 'Confira se a impressora está como padrão no Windows.')) ->> 'status',
  'respondido');
select t_texto('a resposta sai como "Suporte PediHub"',
  (select autor_nome from public.chamado_mensagens
    where chamado_id = (select id from t_ids where nome = 'caixa') and de = 'suporte'), 'Suporte PediHub');
select t_igual('e toca no celular de quem abriu (o caixa ligou os avisos)',
  (select count(*) from public.push_fila where salao_id = '59600000-0000-0000-0000-00000000000a'
      and titulo = 'O suporte respondeu' and corpo like 'Chamado #%: A impressora não imprime'), 1);

\echo ''
\echo '4. O sino de quem não leu'
select t_igual('o sino do caixa acende com a resposta',
  (t_como(t_q('b'), $q$select to_jsonb(public.chamados_no_sino('59600000-0000-0000-0000-00000000000a'))$q$))::int, 1);
select t_igual('o da dona também (ela vê todos os chamados)',
  (t_como(t_q('a'), $q$select to_jsonb(public.chamados_no_sino('59600000-0000-0000-0000-00000000000a'))$q$))::int, 1);
select t_igual('o do garçom não (o chamado não é dele)',
  (t_como(t_q('c'), $q$select to_jsonb(public.chamados_no_sino('59600000-0000-0000-0000-00000000000a'))$q$))::int, 0);
select t_igual('o de quem é de fora, zero, sem erro',
  (t_como(t_q('d'), $q$select to_jsonb(public.chamados_no_sino('59600000-0000-0000-0000-00000000000a'))$q$))::int, 0);
select t_verdade('na lista do caixa, o chamado vem com "resposta nova"',
  (t_como(t_q('b'), $q$select public.chamados_do_restaurante('59600000-0000-0000-0000-00000000000a')$q$) -> 0 ->> 'novo')::boolean);
select t_igual('o caixa abre e lê as 2 mensagens',
  jsonb_array_length(t_como(t_q('b'), format('select public.ver_chamado(%L)',
    (select id from t_ids where nome = 'caixa'))) -> 'mensagens'), 2);
select t_igual('e o sino dele apaga',
  (t_como(t_q('b'), $q$select to_jsonb(public.chamados_no_sino('59600000-0000-0000-0000-00000000000a'))$q$))::int, 0);
select t_igual('o da dona continua aceso até ela ler',
  (t_como(t_q('a'), $q$select to_jsonb(public.chamados_no_sino('59600000-0000-0000-0000-00000000000a'))$q$))::int, 1);

\echo ''
\echo '5. O restaurante responde, reabre e dá por resolvido'
select t_texto('o caixa escreve de novo: volta a esperar o suporte',
  t_como(t_q('b'), format('select public.responder_chamado(%L, %L)',
    (select id from t_ids where nome = 'caixa'), 'Ainda não saiu.')) ->> 'status', 'aberto');
select t_verdade('e a plataforma vê a mensagem nova',
  (select (x ->> 'novo')::boolean from jsonb_array_elements(t_como(t_q('e'), 'select public.chamados_plataforma()')) x
    where (x ->> 'id')::uuid = (select id from t_ids where nome = 'caixa')));
select t_texto('o suporte responde e já fecha',
  t_como(t_q('e'), format('select public.responder_chamado_plataforma(%L, %L, true)',
    (select id from t_ids where nome = 'caixa'), 'Resolvido pelo acesso remoto.')) ->> 'status', 'fechado');
select t_texto('o restaurante escreve num fechado: reabre',
  t_como(t_q('b'), format('select public.responder_chamado(%L, %L)',
    (select id from t_ids where nome = 'caixa'), 'Voltou a falhar.')) ->> 'status', 'aberto');
select t_verdade('e o fechado_em é limpo',
  (select fechado_em is null from public.chamados where id = (select id from t_ids where nome = 'caixa')));
select t_texto('o caixa dá por resolvido',
  t_como(t_q('b'), format('select public.fechar_chamado(%L)', (select id from t_ids where nome = 'caixa'))) ->> 'status',
  'fechado');
select t_texto('a dona fecha o do garçom (a gestão pode)',
  t_como(t_q('a'), format('select public.fechar_chamado(%L)', (select id from t_ids where nome = 'garcom'))) ->> 'status',
  'fechado');
select t_texto('a plataforma fecha um chamado sem responder',
  t_como(t_q('e'), format('select public.fechar_chamado_plataforma(%L)', (select id from t_ids where nome = 'garcom'))) ->> 'status',
  'fechado');
select t_igual('a conversa do caixa tem as 5 mensagens, na ordem',
  (select count(*) from public.chamado_mensagens where chamado_id = (select id from t_ids where nome = 'caixa')), 5);

\echo ''
\echo '6. Os limites'
select t_texto('assunto curto demais',
  t_erro('a', $q$select public.abrir_chamado('59600000-0000-0000-0000-00000000000a', 'oi', 'Um texto qualquer')$q$),
  'Escreva o assunto em poucas palavras (de 3 a 120 letras).');
select t_texto('sem contar o que aconteceu',
  t_erro('a', $q$select public.abrir_chamado('59600000-0000-0000-0000-00000000000a', 'Dúvida', '  ')$q$),
  'Conte o que aconteceu (até 4.000 letras).');
select t_texto('texto grande demais',
  t_erro('a', format('select public.abrir_chamado(%L, %L, %L)', '59600000-0000-0000-0000-00000000000a', 'Dúvida', repeat('x', 4001))),
  'Conte o que aconteceu (até 4.000 letras).');
select t_texto('resposta vazia',
  t_erro('b', format('select public.responder_chamado(%L, %L)', (select id from t_ids where nome = 'caixa'), '   ')),
  'Escreva a mensagem (até 4.000 letras).');
insert into t_ids select 'tela', (t_como(t_q('a'), format('select public.abrir_chamado(%L, %L, %L, %L)',
  '59600000-0000-0000-0000-00000000000a', 'Tela longa', 'Teste da tela', repeat('t', 300))) ->> 'id')::uuid;
select t_texto('a tela gigante é cortada, não recusada',
  (select length(tela)::text from public.chamados where id = (select id from t_ids where nome = 'tela')), '80');
do $$ begin
  for i in 1..7 loop
    perform t_como('a9600000-0000-0000-0000-00000000000a'::uuid, format('select public.abrir_chamado(%L, %L, %L)',
      '59600000-0000-0000-0000-00000000000a', 'Chamado ' || i, 'Teste do freio'));
  end loop;
end $$;
select t_texto('o 11º chamado do dia é freado',
  t_erro('a', $q$select public.abrir_chamado('59600000-0000-0000-0000-00000000000a', 'Mais um', 'Teste do freio')$q$),
  'Muitos chamados abertos hoje. Escreva no chamado que já está aberto.');
select t_verdade('o outro restaurante não é afetado pelo freio deste',
  (t_como(t_q('d'), $q$select public.abrir_chamado('59600000-0000-0000-0000-00000000000b', 'Dúvida', 'Do outro')$q$) ->> 'ok')::boolean);
