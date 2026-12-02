-- ===========================================================================
-- PediHub — cancelar pedido com regra (93)
--
-- "Normalmente os estabelecimentos não têm o botão cancelar? A lanchonete
-- perde com isso?" O botão fica; quem perde é a casa quando ele é mal usado
-- (o cliente pagou em dinheiro, levou o lanche, e o pedido some do caixa).
--   1. o motivo é obrigatório, e pedido NÃO aceito qualquer um da equipe cancela;
--   2. pedido aceito: quem atende precisa da senha do gerente;
--   3. a senha: só a gestão cria, nada óbvio, e ninguém lê a tabela;
--   4. senha certa cancela e guarda de quem era; senha errada não; 5 erradas travam;
--   5. o dono cancela sem senha; quem saiu da equipe perde a senha;
--   6. o aviso no celular da gestão e o lembrete do Pix online pago;
--   7. o painel mostra quem cancelou e quem autorizou;
--   8. o cliente só cancela pelo link antes do aceite;
--   9. o relatório dos cancelamentos, só para a gestão.
-- ===========================================================================
\set ON_ERROR_STOP on

insert into auth.users (id) values ('a9300000-0000-0000-0000-00000000000a'), ('a9300000-0000-0000-0000-00000000000b'),
  ('a9300000-0000-0000-0000-00000000000c'), ('a9300000-0000-0000-0000-00000000000d');
insert into public.perfis (id, nome, telefone) values
  ('a9300000-0000-0000-0000-00000000000a', 'Paiva', '+5511969300001'),
  ('a9300000-0000-0000-0000-00000000000b', 'Gerente Rita', '+5511969300002'),
  ('a9300000-0000-0000-0000-00000000000c', 'Caixa Ana', '+5511969300003'),
  ('a9300000-0000-0000-0000-00000000000d', 'Garçom Beto', '+5511969300004')
on conflict (id) do update set nome = excluded.nome, telefone = excluded.telefone;
insert into public.saloes (id, slug, nome, status, fuso) values
  ('59300000-0000-0000-0000-00000000000a', 'lanche-93', 'Lanche do 93', 'ativo', 'America/Sao_Paulo');
insert into public.assinaturas (salao_id, plano, status, vence_em) values
  ('59300000-0000-0000-0000-00000000000a', 'individual', 'ativa', current_date + 20)
on conflict (salao_id) do update set plano = excluded.plano, status = excluded.status, vence_em = excluded.vence_em;
insert into public.vinculos (perfil_id, salao_id, papel, status) values
  ('a9300000-0000-0000-0000-00000000000a', '59300000-0000-0000-0000-00000000000a', 'dono', 'ativo'),
  ('a9300000-0000-0000-0000-00000000000b', '59300000-0000-0000-0000-00000000000a', 'admin', 'ativo'),
  ('a9300000-0000-0000-0000-00000000000c', '59300000-0000-0000-0000-00000000000a', 'recepcao', 'ativo'),
  ('a9300000-0000-0000-0000-00000000000d', '59300000-0000-0000-0000-00000000000a', 'profissional', 'ativo');
insert into public.produtos (id, salao_id, nome, preco, ativo, venda_online, preco_visivel) values
  ('59310000-0000-0000-0000-0000000000b1', '59300000-0000-0000-0000-00000000000a', 'X-Burger', 30, true, true, true);
-- O celular do dono e o da gerente, com o aviso ligado.
insert into public.push_aparelhos (salao_id, perfil_id, endpoint, p256dh, auth) values
  ('59300000-0000-0000-0000-00000000000a', 'a9300000-0000-0000-0000-00000000000a', 'https://push.exemplo/dono',
   repeat('p', 40), repeat('a', 16)),
  ('59300000-0000-0000-0000-00000000000a', 'a9300000-0000-0000-0000-00000000000b', 'https://push.exemplo/rita',
   repeat('p', 40), repeat('a', 16));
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
-- Um pedido novo pelo link; devolve o id.
create or replace function t_pedido(p_nome text) returns uuid language plpgsql as $$
declare r jsonb;
begin
  r := t_como(null, format('select public.fazer_pedido(%L, %L::jsonb)', 'lanche-93',
    json_build_object('nome', p_nome, 'telefone', '11963659' || lpad((random() * 999)::int::text, 3, '0'),
      'entrega', 'retirada', 'pagamento', 'dinheiro',
      'itens', json_build_array(json_build_object('produto', '59310000-0000-0000-0000-0000000000b1', 'quantidade', 1)))::text));
  return (select id from public.pedidos where salao_id = '59300000-0000-0000-0000-00000000000a' and numero = (r ->> 'numero')::int);
end $$;
create or replace function t_mudar(p_quem text, p_pedido uuid, p_status text, p_motivo text default null, p_senha text default null)
returns jsonb language sql as $$
  select t_como(('a9300000-0000-0000-0000-00000000000' || p_quem)::uuid,
    format('select public.mudar_status_pedido(%L::uuid, %L, %L, %L)', p_pedido, p_status, p_motivo, p_senha))
$$;
create or replace function t_st(p_pedido uuid) returns text language sql as $$
  select status from public.pedidos where id = p_pedido
$$;

\echo ''
\echo '1. O motivo é obrigatório; o pedido ainda não aceito, a equipe cancela'
select t_pedido('Cliente 1') as p1 \gset
select t_texto('sem motivo, não cancela',
  erro_de(format($$select t_mudar('c', %L::uuid, 'cancelado')$$, :'p1')), 'Escreva o motivo do cancelamento.');
select t_texto('e o pedido continua lá', t_st(:'p1'), 'recebido');
select t_texto('com motivo, o caixa cancela o pedido que ainda não foi aceito',
  t_mudar('c', :'p1', 'cancelado', 'Cliente desistiu') ->> 'ok', 'true');
select t_texto('e fica guardado quem cancelou, em que etapa, sem autorização (não precisava)',
  (select (select nome from public.perfis where id = cancelado_perfil) || ' · ' || cancelado_etapa || ' · '
          || coalesce(cancelado_autorizou::text, 'ninguém') from public.pedidos where id = :'p1'),
  'Caixa Ana · recebido · ninguém');

\echo ''
\echo '2. Pedido aceito: quem atende precisa da senha do gerente'
select t_pedido('Cliente 2') as p2 \gset
select t_mudar('a', :'p2', 'em_preparo');
select t_texto('o caixa, sem senha: a resposta pede a senha',
  t_mudar('c', :'p2', 'cancelado', 'Cliente desistiu') ->> 'precisa', 'senha');
select t_texto('o garçom também', t_mudar('d', :'p2', 'cancelado', 'Cliente desistiu') ->> 'precisa', 'senha');
select t_texto('e o pedido continua na cozinha', t_st(:'p2'), 'em_preparo');

\echo ''
\echo '3. A senha do gerente'
select t_texto('o caixa não cria senha de gerente',
  erro_de($$select t_como('a9300000-0000-0000-0000-00000000000c',
    $q$select public.definir_senha_gerente('59300000-0000-0000-0000-00000000000a', '4826')$q$)$$),
  'Só o dono ou quem administra tem senha de gerente.');
select t_texto('1234 é óbvia demais',
  erro_de($$select t_como('a9300000-0000-0000-0000-00000000000b',
    $q$select public.definir_senha_gerente('59300000-0000-0000-0000-00000000000a', '1234')$q$)$$),
  'Escolha uma senha menos óbvia (nada de 1111 ou 1234).');
select t_texto('1111 também',
  erro_de($$select t_como('a9300000-0000-0000-0000-00000000000b',
    $q$select public.definir_senha_gerente('59300000-0000-0000-0000-00000000000a', '1111')$q$)$$),
  'Escolha uma senha menos óbvia (nada de 1111 ou 1234).');
select t_texto('só números, de 4 a 8',
  erro_de($$select t_como('a9300000-0000-0000-0000-00000000000b',
    $q$select public.definir_senha_gerente('59300000-0000-0000-0000-00000000000a', 'ab12')$q$)$$),
  'A senha do gerente tem de 4 a 8 números.');
select t_texto('antes, ninguém da gestão tem senha',
  t_como('a9300000-0000-0000-0000-00000000000c',
    $q$select public.senha_gerente_status('59300000-0000-0000-0000-00000000000a')$q$) ->> 'alguma', 'false');
select t_como('a9300000-0000-0000-0000-00000000000b',
  $q$select public.definir_senha_gerente('59300000-0000-0000-0000-00000000000a', '4826')$q$);
select t_texto('a gerente cria a dela: o caixa fica sabendo que existe uma (e só isso)',
  t_como('a9300000-0000-0000-0000-00000000000c',
    $q$select public.senha_gerente_status('59300000-0000-0000-0000-00000000000a')$q$)::text,
  '{"minha": false, "alguma": true}');
select t_verdade('guardada com sal, nunca o número',
  (select hash <> '4826' and length(hash) = 64 and sal <> '' from public.senhas_gerente
    where perfil_id = 'a9300000-0000-0000-0000-00000000000b'));
select t_verdade('e ninguém logado lê a tabela das senhas',
  erro_de($$select t_como('a9300000-0000-0000-0000-00000000000a',
    $q$select jsonb_agg(s) from public.senhas_gerente s$q$)$$) like '%permission denied%');

\echo ''
\echo '4. Senha certa cancela; senha errada não; 5 erradas travam'
select t_texto('senha errada: não cancela, e diz quantas tentativas restam',
  (select (r ->> 'erro') || ' / ' || (r ->> 'restam') from (select t_mudar('c', :'p2', 'cancelado', 'Cliente desistiu', '9999') r) x),
  'senha / 4');
select t_texto('o pedido continua na cozinha', t_st(:'p2'), 'em_preparo');
select t_texto('senha da gerente: cancela', t_mudar('c', :'p2', 'cancelado', 'Acabou um item: pão', '4826') ->> 'ok', 'true');
select t_texto('e o pedido guarda quem cancelou, de quem era a senha e a etapa',
  (select (select nome from public.perfis where id = cancelado_perfil) || ' · '
          || (select nome from public.perfis where id = cancelado_autorizou) || ' · ' || cancelado_etapa || ' · ' || motivo
     from public.pedidos where id = :'p2'),
  'Caixa Ana · Gerente Rita · em_preparo · Acabou um item: pão');
select t_pedido('Cliente 3') as p3 \gset
select t_mudar('a', :'p3', 'em_preparo');
select t_mudar('d', :'p3', 'cancelado', 'Trote', s) from (values ('1000'), ('2000'), ('3000'), ('4000')) v(s);
select t_texto('a quinta errada trava',
  t_mudar('d', :'p3', 'cancelado', 'Trote', '5000') ->> 'travado', 'true');
select t_texto('e travado, nem a senha certa passa (15 minutos)',
  t_mudar('d', :'p3', 'cancelado', 'Trote', '4826') ->> 'erro', 'senha');
select t_texto('a trava é da pessoa: o caixa continua podendo',
  t_mudar('c', :'p3', 'cancelado', 'Trote', '4826') ->> 'ok', 'true');

\echo ''
\echo '5. O dono cancela sem senha; quem sai da equipe perde a senha'
select t_pedido('Cliente 4') as p4 \gset
select t_mudar('a', :'p4', 'em_preparo');
select t_texto('o dono cancela o pedido aceito sem senha',
  t_mudar('a', :'p4', 'cancelado', 'Cliente desistiu') ->> 'ok', 'true');
select t_texto('e a autorização é dele mesmo',
  (select (cancelado_autorizou = cancelado_perfil)::text from public.pedidos where id = :'p4'), 'true');
update public.vinculos set status = 'bloqueado'
 where perfil_id = 'a9300000-0000-0000-0000-00000000000b' and salao_id = '59300000-0000-0000-0000-00000000000a';
select t_pedido('Cliente 5') as p5 \gset
select t_mudar('a', :'p5', 'em_preparo');
select t_texto('a gerente saiu da equipe: a senha dela não vale mais',
  t_mudar('c', :'p5', 'cancelado', 'Cliente desistiu', '4826') ->> 'erro', 'senha');
update public.vinculos set status = 'ativo'
 where perfil_id = 'a9300000-0000-0000-0000-00000000000b' and salao_id = '59300000-0000-0000-0000-00000000000a';

\echo ''
\echo '6. O aviso no celular da gestão e o Pix online pago'
select t_texto('cancelado depois do aceite: o dono recebe o aviso (a gerente que autorizou também; o caixa não tem)',
  (select string_agg(a.perfil_id::text || ' ' || f.titulo, '; ' order by a.perfil_id)
     from public.push_fila f join public.push_aparelhos a on a.id = f.aparelho_id
    where f.chave like 'cancelado:' || :'p2' || '%'),
  'a9300000-0000-0000-0000-00000000000a Pedido cancelado; a9300000-0000-0000-0000-00000000000b Pedido cancelado');
select t_texto('o aviso diz o pedido, o valor, quem cancelou, a senha de quem e o motivo',
  (select f.corpo from public.push_fila f join public.push_aparelhos a on a.id = f.aparelho_id
    where f.chave like 'cancelado:' || :'p2' || '%' and a.perfil_id = 'a9300000-0000-0000-0000-00000000000a'),
  '#' || (select numero from public.pedidos where id = :'p2') || ' · R$ 30,00 · por Caixa Ana (senha de Gerente Rita) · Acabou um item: pão');
select t_texto('o que o próprio dono cancela não avisa a ele mesmo',
  (select count(*) from public.push_fila f join public.push_aparelhos a on a.id = f.aparelho_id
    where f.chave like 'cancelado:' || :'p4' || '%' and a.perfil_id = 'a9300000-0000-0000-0000-00000000000a')::text, '0');
select t_texto('cancelado antes do aceite não avisa ninguém',
  (select count(*) from public.push_fila where chave like 'cancelado:' || :'p1' || '%')::text, '0');
select t_pedido('Cliente 6') as p6 \gset
update public.pedidos set pago_online = true, pago_em = now() where id = :'p6';
select t_mudar('a', :'p6', 'em_preparo');
select t_texto('Pix online já pago: a resposta lembra de devolver',
  t_mudar('a', :'p6', 'cancelado', 'Fora da área de entrega') ->> 'devolverPix', 'true');

\echo ''
\echo '7. O painel mostra quem cancelou e quem autorizou'
select t_texto('no pedido do caixa com a senha da gerente',
  (select p ->> 'canceladoPorNome' || ' / ' || (p ->> 'autorizadoPorNome') || ' / ' || (p ->> 'canceladoEtapa')
     from jsonb_array_elements(t_como('a9300000-0000-0000-0000-00000000000c',
       $q$select public.pedidos_da_loja('59300000-0000-0000-0000-00000000000a', 24)$q$)) p
    where p ->> 'id' = :'p2'),
  'Caixa Ana / Gerente Rita / em_preparo');
select t_texto('no do dono, sem "autorizado por" (foi ele mesmo)',
  (select coalesce(p ->> 'autorizadoPorNome', '-')
     from jsonb_array_elements(t_como('a9300000-0000-0000-0000-00000000000c',
       $q$select public.pedidos_da_loja('59300000-0000-0000-0000-00000000000a', 24)$q$)) p
    where p ->> 'id' = :'p4'),
  '-');

\echo ''
\echo '8. O cliente pelo link: só antes do aceite'
select t_pedido('Cliente 7') as p7 \gset
select t_mudar('a', :'p7', 'em_preparo');
select t_texto('aceito, o link não cancela mais',
  t_como(null, format('select to_jsonb(public.cancelar_meu_pedido(%L::uuid))',
    (select token from public.pedidos where id = :'p7')))::text, 'false');
select t_pedido('Cliente 8') as p8 \gset
select t_texto('antes do aceite, cancela',
  t_como(null, format('select to_jsonb(public.cancelar_meu_pedido(%L::uuid))',
    (select token from public.pedidos where id = :'p8')))::text, 'true');

\echo ''
\echo '9. O relatório dos cancelamentos'
select t_texto('quantos, quanto, quantos depois do aceite, pelo cliente e Pix a devolver',
  (select format('%s pedidos, R$ %s; %s depois do aceite (R$ %s); %s pelo cliente; %s Pix',
                 r ->> 'qtd', r ->> 'valor', r ->> 'depoisDoAceite', r ->> 'valorDepoisDoAceite',
                 r ->> 'peloCliente', r ->> 'pixDevolver')
     from (select t_como('a9300000-0000-0000-0000-00000000000a', format(
       'select public.relatorio_cancelamentos(%L, %L, %L)', '59300000-0000-0000-0000-00000000000a',
       current_date - 1, current_date + 1)) r) x),
  '6 pedidos, R$ 180.00; 4 depois do aceite (R$ 120.00); 1 pelo cliente; 1 Pix');
select t_texto('por motivo (o que vem antes dos dois-pontos)',
  (select string_agg((m ->> 'motivo') || ' ' || (m ->> 'qtd'), '; ')
     from jsonb_array_elements((select t_como('a9300000-0000-0000-0000-00000000000a', format(
       'select public.relatorio_cancelamentos(%L, %L, %L)', '59300000-0000-0000-0000-00000000000a',
       current_date - 1, current_date + 1))) -> 'porMotivo') m),
  'Cliente desistiu 2; Acabou um item 1; Fora da área de entrega 1; O cliente cancelou pelo link 1; Trote 1');
select t_texto('por pessoa, com quantos foram depois do aceite',
  (select string_agg((m ->> 'nome') || ' ' || (m ->> 'qtd') || '/' || (m ->> 'depois'), '; ')
     from jsonb_array_elements((select t_como('a9300000-0000-0000-0000-00000000000a', format(
       'select public.relatorio_cancelamentos(%L, %L, %L)', '59300000-0000-0000-0000-00000000000a',
       current_date - 1, current_date + 1))) -> 'porPessoa') m),
  'Caixa Ana 3/2; Paiva 2/2; O cliente, pelo link 1/0');
select t_texto('o caixa não vê o relatório',
  erro_de($$select t_como('a9300000-0000-0000-0000-00000000000c', format(
    'select public.relatorio_cancelamentos(%L, %L, %L)', '59300000-0000-0000-0000-00000000000a', current_date, current_date))$$),
  'Sem permissão neste restaurante.');
