-- ===========================================================================
-- PediHub — bairro fora da lista, com a taxa a combinar (97)
--
-- "Se o cliente precisar pedir um lanche e não tem o bairro dele cadastrado,
-- que é longe, como é que eu faço?"
--   1. a lista vale como antes: bairro da lista paga a taxa dele, e bairro de
--      fora, sem o cliente marcar, é recusado;
--   2. marcado "meu bairro não está na lista": o pedido entra com a taxa a
--      combinar (zero por enquanto), com o bairro que o cliente escreveu;
--   3. a localização do celular é guardada (e lixo é ignorado);
--   4. Pix online não; a casa pode desligar a opção;
--   5. sem a taxa dita, o pedido não é aceito (cancelar pode);
--   6. definir_taxa_pedido(): só a equipe da casa, antes de aceitar, refaz o
--      total e avisa o troco curto;
--   7. o painel, o acompanhamento do cliente, o WhatsApp e o aviso no
--      celular contam que a taxa está a combinar;
--   8. a localização em toda entrega (Meu negócio): pedir é o padrão,
--      exigir recusa entrega do link sem ela (balcão e retirada não), e o
--      entregador recebe o ponto.
-- ===========================================================================
\set ON_ERROR_STOP on

insert into auth.users (id) values ('a9700000-0000-0000-0000-00000000000a'), ('a9700000-0000-0000-0000-00000000000b'),
  ('a9700000-0000-0000-0000-00000000000c');
insert into public.perfis (id, nome, telefone) values
  ('a9700000-0000-0000-0000-00000000000a', 'Dona Lu', '+5511969700001'),
  ('a9700000-0000-0000-0000-00000000000b', 'Caixa Bia', '+5511969700002'),
  ('a9700000-0000-0000-0000-00000000000c', 'Dono de Outra', '+5511969700003')
on conflict (id) do update set nome = excluded.nome, telefone = excluded.telefone;
insert into public.saloes (id, slug, nome, status, fuso, cfg) values
  ('59700000-0000-0000-0000-00000000000a', 'lanche-97', 'Lanche do 97', 'ativo', 'America/Sao_Paulo',
   '{"pedidos":{"taxas":[{"bairro":"Centro","taxa":5},{"bairro":"Jardim das Flores","taxa":8}],"pixOnline":true}}'),
  ('59700000-0000-0000-0000-00000000000b', 'outra-97', 'Outra do 97', 'ativo', 'America/Sao_Paulo', '{}');
insert into public.assinaturas (salao_id, plano, status, vence_em) values
  ('59700000-0000-0000-0000-00000000000a', 'individual', 'ativa', current_date + 20),
  ('59700000-0000-0000-0000-00000000000b', 'individual', 'ativa', current_date + 20)
on conflict (salao_id) do update set plano = excluded.plano, status = excluded.status, vence_em = excluded.vence_em;
insert into public.vinculos (perfil_id, salao_id, papel, status) values
  ('a9700000-0000-0000-0000-00000000000a', '59700000-0000-0000-0000-00000000000a', 'dono', 'ativo'),
  ('a9700000-0000-0000-0000-00000000000b', '59700000-0000-0000-0000-00000000000a', 'recepcao', 'ativo'),
  ('a9700000-0000-0000-0000-00000000000c', '59700000-0000-0000-0000-00000000000b', 'dono', 'ativo');
insert into public.produtos (id, salao_id, nome, preco, ativo, venda_online, preco_visivel) values
  ('59710000-0000-0000-0000-0000000000b1', '59700000-0000-0000-0000-00000000000a', 'X-Burger', 30, true, true, true);
insert into public.push_aparelhos (salao_id, perfil_id, endpoint, p256dh, auth) values
  ('59700000-0000-0000-0000-00000000000a', 'a9700000-0000-0000-0000-00000000000a', 'https://push.exemplo/lu',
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
-- Um pedido de entrega pelo link, no bairro dado; o resto do pedido em p_mais.
create or replace function t_pedir(p_bairro text, p_mais jsonb default '{}') returns jsonb language sql as $$
  select t_como(null, format('select public.fazer_pedido(%L, %L::jsonb)', 'lanche-97',
    (jsonb_build_object('nome', 'Cliente Longe', 'telefone', '11963659' || lpad((random() * 999)::int::text, 3, '0'),
      'entrega', 'entrega', 'pagamento', 'dinheiro',
      'endereco', jsonb_build_object('rua', 'Estrada do Sítio', 'numero', '900', 'bairro', p_bairro),
      'itens', jsonb_build_array(jsonb_build_object('produto', '59710000-0000-0000-0000-0000000000b1', 'quantidade', 1)))
     || p_mais)::text))
$$;
create or replace function t_id(r jsonb) returns uuid language sql as $$
  select id from public.pedidos where salao_id = '59700000-0000-0000-0000-00000000000a' and numero = (r ->> 'numero')::int
$$;
create or replace function t_taxa(p_quem text, p_pedido uuid, p_taxa numeric) returns jsonb language sql as $$
  select t_como(case when p_quem is null then null else ('a9700000-0000-0000-0000-00000000000' || p_quem)::uuid end,
    format('select public.definir_taxa_pedido(%L::uuid, %s)', p_pedido, p_taxa))
$$;
create or replace function t_mudar(p_quem text, p_pedido uuid, p_status text, p_motivo text default null)
returns jsonb language sql as $$
  select t_como(('a9700000-0000-0000-0000-00000000000' || p_quem)::uuid,
    format('select public.mudar_status_pedido(%L::uuid, %L, %L)', p_pedido, p_status, p_motivo))
$$;
create or replace function t_loja(p_pedido uuid) returns jsonb language sql as $$
  select x from jsonb_array_elements(t_como('a9700000-0000-0000-0000-00000000000a',
    $q$select public.pedidos_da_loja('59700000-0000-0000-0000-00000000000a')$q$)) x
   where x->>'id' = p_pedido::text
$$;
create or replace function t_meu(p_pedido uuid) returns jsonb language sql as $$
  select t_como(null, format('select public.meu_pedido(%L::uuid)', (select token from public.pedidos where id = p_pedido)))
$$;

\echo ''
\echo '1. A lista de bairros vale como antes'
select t_pedir('Centro') as r \gset
select t_texto('bairro da lista: a taxa dele, sem nada a combinar',
  (select taxa_entrega || ' · ' || total || ' · ' || taxa_a_combinar from public.pedidos where id = t_id(:'r')),
  '5.00 · 35.00 · false');
select t_texto('bairro de fora, sem o cliente marcar: recusado, como sempre',
  erro_de($$select t_pedir('Vila Longe')$$), 'O Lanche do 97 não entrega no bairro Vila Longe.');
select t_texto('a opção vem ligada para toda casa (o link fica sabendo)',
  (t_como(null, $$select public.pedidos_da_casa('lanche-97')$$)->>'foraDaLista'), 'true');

\echo ''
\echo '2. "Meu bairro não está na lista": entra com a taxa a combinar'
select t_pedir('Vila Longe', '{"foraDaLista":true}') as r1 \gset
select t_id(:'r1') as p1 \gset
select t_texto('a resposta do link conta que a taxa está a combinar',
  (:'r1'::jsonb ->> 'taxaACombinar') || ' · ' || (:'r1'::jsonb ->> 'taxa') || ' · ' || (:'r1'::jsonb ->> 'total'), 'true · 0.00 · 30.00');
select t_texto('gravado: o bairro que o cliente escreveu, taxa zero e o total só dos itens',
  (select bairro || ' · ' || taxa_entrega || ' · ' || total || ' · ' || taxa_a_combinar || ' · ' || status
     from public.pedidos where id = :'p1'), 'Vila Longe · 0.00 · 30.00 · true · recebido');
select t_pedir('centro', '{"foraDaLista":true}') as r2 \gset
select t_texto('marcou, mas o bairro está na lista ("centro"): vale a taxa da lista',
  (select bairro || ' · ' || taxa_entrega || ' · ' || taxa_a_combinar from public.pedidos where id = t_id(:'r2')),
  'Centro · 5.00 · false');

\echo ''
\echo '3. A localização do celular'
select t_pedir('Sítio Alegre', '{"foraDaLista":true,"local":{"lat":-23.5505199,"lng":-46.6333094,"precisao":18.4}}') as r3 \gset
select t_texto('guardada com 6 casas e a precisão em metros',
  (select localizacao::text from public.pedidos where id = t_id(:'r3')), '{"lat": -23.550520, "lng": -46.633309, "precisao": 18}');
select t_pedir('Sítio Alegre', '{"foraDaLista":true,"local":{"lat":"abc","lng":"<b>"}}') as r4 \gset
select t_texto('lixo no lugar da localização: ignorado, e o pedido entra',
  (select coalesce(localizacao::text, 'sem') || ' · ' || status from public.pedidos where id = t_id(:'r4')), 'sem · recebido');
select t_pedir('Sítio Alegre', '{"foraDaLista":true,"local":{"lat":95,"lng":10}}') as r5 \gset
select t_texto('fora do mapa (latitude 95): ignorada',
  (select coalesce(localizacao::text, 'sem') from public.pedidos where id = t_id(:'r5')), 'sem');

\echo ''
\echo '4. Pix online não; e a casa pode desligar'
select t_texto('Pix online com a taxa a combinar: recusado',
  erro_de($$select t_pedir('Vila Longe', '{"foraDaLista":true,"pagamento":"pix_online"}')$$),
  'Com a taxa de entrega a combinar, o Pix online não dá. Escolha pagar na entrega.');
update public.saloes set cfg = jsonb_set(cfg, '{pedidos,foraDaLista}', 'false') where id = '59700000-0000-0000-0000-00000000000a';
select t_texto('desligada: o bairro de fora volta a ser recusado, mesmo marcado',
  erro_de($$select t_pedir('Vila Longe', '{"foraDaLista":true}')$$), 'O Lanche do 97 não entrega no bairro Vila Longe.');
select t_texto('e o link fica sabendo',
  (t_como(null, $$select public.pedidos_da_casa('lanche-97')$$)->>'foraDaLista'), 'false');
update public.saloes set cfg = jsonb_set(cfg, '{pedidos,foraDaLista}', 'true') where id = '59700000-0000-0000-0000-00000000000a';

\echo ''
\echo '5. Sem a taxa, não aceita'
select t_texto('aceitar sem dizer a taxa: recusado',
  erro_de(format($$select t_mudar('b', %L::uuid, 'em_preparo')$$, :'p1')),
  'Antes de aceitar, diga a taxa de entrega deste pedido (o bairro não está na lista).');
select t_texto('e o pedido continua esperando', (select status from public.pedidos where id = :'p1'), 'recebido');
select t_mudar('b', t_id(:'r4'), 'cancelado', 'Fora da área de entrega') as c \gset
select t_texto('cancelar pode, sem a taxa', (select status from public.pedidos where id = t_id(:'r4')), 'cancelado');

\echo ''
\echo '6. A casa diz a taxa'
select t_texto('o cliente (anônimo) nem chega a chamar a função',
  erro_de(format($$select t_taxa(null, %L::uuid, 1)$$, :'p1')), 'permission denied for function definir_taxa_pedido');
select t_texto('o dono de outra casa também não',
  erro_de(format($$select t_taxa('c', %L::uuid, 1)$$, :'p1')), 'Sem permissão neste estabelecimento.');
select t_texto('taxa negativa: recusada',
  erro_de(format($$select t_taxa('b', %L::uuid, -2)$$, :'p1')), 'Confira a taxa de entrega.');
select t_texto('pedido de bairro da lista não tem taxa a combinar',
  erro_de(format($$select t_taxa('b', %L::uuid, 9)$$, t_id(:'r'))), 'Este pedido já tem a taxa do bairro.');
select t_taxa('b', :'p1', 12) as d1 \gset
select t_texto('quem atende diz R$ 12: o total é refeito no banco',
  (:'d1'::jsonb ->> 'total') || ' · ' || (select taxa_entrega || ' · ' || total from public.pedidos where id = :'p1'),
  '42.00 · 12.00 · 42.00');
select t_taxa('a', :'p1', 9.5) as d2 \gset
select t_texto('antes de aceitar, dá para corrigir (R$ 9,50)',
  (select taxa_entrega || ' · ' || total from public.pedidos where id = :'p1'), '9.50 · 39.50');
select t_mudar('b', :'p1', 'em_preparo') as m \gset
select t_texto('com a taxa dita, aceita', (select status from public.pedidos where id = :'p1'), 'em_preparo');
select t_texto('depois de aceito, a taxa não muda mais',
  erro_de(format($$select t_taxa('a', %L::uuid, 20)$$, :'p1')), 'A taxa é combinada antes de aceitar o pedido.');
select t_pedir('Morro Alto', '{"foraDaLista":true,"troco":"40"}') as r6 \gset
select t_texto('o cliente pediu troco para R$ 40 e o total ficou R$ 45: a resposta avisa',
  (t_taxa('b', t_id(:'r6'), 15) ->> 'trocoBaixo'), 'true');

\echo ''
\echo '7. O painel, o cliente, o WhatsApp e o celular sabem'
select t_pedir('Chácara Boa', '{"foraDaLista":true,"local":{"lat":-23.6,"lng":-46.7,"precisao":30}}') as r7 \gset
select t_id(:'r7') as p7 \gset
select t_texto('o painel: taxa a combinar e onde o cliente está',
  (select (x->>'taxaACombinar') || ' · ' || (x->>'taxaCombinada') || ' · ' || (x->'local'->>'lat') from t_loja(:'p7') x),
  'true · false · -23.600000');
select t_texto('o acompanhamento do cliente: a combinar',
  (select (x->>'taxaACombinar') || ' · ' || (x->>'total') from t_meu(:'p7') x), 'true · 30.00');
select t_texto('o WhatsApp da casa: o total diz que falta a taxa',
  public.texto_pedido(:'p7', 'pedido_novo'),
  'Novo pedido no Lanche do 97: #' || (:'r7'::jsonb ->> 'numero') || ', de Cliente. Total R$ 30,00 + taxa de entrega a combinar, entrega no bairro Chácara Boa.');
select t_texto('o aviso no celular da dona também',
  (select f.corpo from public.push_fila f where f.chave like 'pedido:' || :'p7' || '%' limit 1),
  'Cliente Longe · R$ 30,00 · entrega, taxa a combinar');
select t_taxa('b', :'p7', 7) as d7 \gset
select t_texto('dita a taxa: o painel mostra combinada',
  (select (x->>'taxaACombinar') || ' · ' || (x->>'taxaCombinada') || ' · ' || (x->>'taxa') from t_loja(:'p7') x),
  'false · true · 7.00');
select t_texto('e o cliente vê a taxa e o total novo',
  (select (x->>'taxaACombinar') || ' · ' || (x->>'taxaCombinada') || ' · ' || (x->>'taxa') || ' · ' || (x->>'total') from t_meu(:'p7') x),
  'false · true · 7.00 · 37.00');
select t_texto('o "pedido confirmado" sai com o total certo',
  (public.texto_pedido(:'p7', 'pedido_confirmado') like '%(R$ 37,00)%')::text, 'true');

\echo ''
\echo '8. A localização em toda entrega (Meu negócio)'
select t_texto('o padrão é pedir a localização em toda entrega (o link fica sabendo)',
  (t_como(null, $$select public.pedidos_da_casa('lanche-97')$$)->>'localizacao'), 'pedir');
update public.saloes set cfg = jsonb_set(cfg, '{pedidos,localizacao}', '"qualquer"') where id = '59700000-0000-0000-0000-00000000000a';
select t_texto('valor estranho vale o padrão',
  (t_como(null, $$select public.pedidos_da_casa('lanche-97')$$)->>'localizacao'), 'pedir');
select t_pedir('Centro', '{"local":{"lat":-23.51,"lng":-46.61,"precisao":12}}') as r8 \gset
select t_texto('bairro da lista também guarda a localização',
  (select localizacao::text from public.pedidos where id = t_id(:'r8')), '{"lat": -23.510000, "lng": -46.610000, "precisao": 12}');
select t_pedir('Centro') as r9 \gset
select t_texto('pedir: sem a localização, o pedido entra assim mesmo',
  (select coalesce(localizacao::text, 'sem') from public.pedidos where id = t_id(:'r9')), 'sem');
update public.saloes set cfg = jsonb_set(cfg, '{pedidos,localizacao}', '"exigir"') where id = '59700000-0000-0000-0000-00000000000a';
select t_texto('exigir: o link fica sabendo',
  (t_como(null, $$select public.pedidos_da_casa('lanche-97')$$)->>'localizacao'), 'exigir');
select t_texto('exigir: entrega do link sem a localização é recusada',
  erro_de($$select t_pedir('Centro')$$),
  'Para entregar, o Lanche do 97 pede a sua localização. Toque em "Usar minha localização" e confirme de novo.');
select t_texto('localização com lixo conta como sem',
  (erro_de($$select t_pedir('Centro', '{"local":{"lat":"x","lng":2}}')$$) like 'Para entregar%')::text, 'true');
select t_pedir('Centro', '{"local":{"lat":-23.52,"lng":-46.62}}') as r10 \gset
select t_texto('com a localização, entra', (select status from public.pedidos where id = t_id(:'r10')), 'recebido');
select t_texto('retirada não pede localização',
  (t_como(null, $$select public.fazer_pedido('lanche-97', '{"nome":"Rita","telefone":"11963650111","entrega":"retirada",
     "pagamento":"dinheiro","itens":[{"produto":"59710000-0000-0000-0000-0000000000b1","quantidade":1}]}'::jsonb)$$) ? 'numero')::text, 'true');
select t_texto('o balcão também não (quem digita é a equipe)',
  (t_como('a9700000-0000-0000-0000-00000000000b', $$select public.lancar_pedido('59700000-0000-0000-0000-00000000000a',
     '{"nome":"Seu Zé","telefone":"11963650222","entrega":"entrega","pagamento":"dinheiro",
       "endereco":{"rua":"Rua A","numero":"1","bairro":"Centro"},
       "itens":[{"produto":"59710000-0000-0000-0000-0000000000b1","quantidade":1}]}'::jsonb)$$) ? 'numero')::text, 'true');
update public.saloes set cfg = jsonb_set(cfg, '{pedidos,localizacao}', '"fora"') where id = '59700000-0000-0000-0000-00000000000a';
select t_texto('só no bairro fora da lista: sem exigir, entra sem localização',
  (t_pedir('Centro') ? 'numero')::text, 'true');

\echo ''
\echo '9. O entregador recebe o ponto'
update public.saloes set cfg = jsonb_set(cfg, '{pedidos,entregadores}', '["Beto"]') where id = '59700000-0000-0000-0000-00000000000a';
select t_mudar('a', t_id(:'r10'), 'em_preparo') as x1 \gset
update public.pedidos set entregador = 'Beto' where id = t_id(:'r10');
select t_mudar('a', t_id(:'r10'), 'saiu') as x2 \gset
insert into public.entregador_links (salao_id, nome) values ('59700000-0000-0000-0000-00000000000a', 'Beto');
select token as tk from public.entregador_links where nome = 'Beto' and salao_id = '59700000-0000-0000-0000-00000000000a' \gset
select t_texto('no link do entregador, a localização do cliente',
  (select x->'local'->>'lat' || ',' || (x->'local'->>'lng')
     from jsonb_array_elements(t_como(null, format('select public.entregas_do_entregador(%L::uuid)', :'tk'))->'caminho') x
    where x->>'id' = t_id(:'r10')::text), '-23.520000,-46.620000');

