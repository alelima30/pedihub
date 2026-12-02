-- ===========================================================================
-- PediHub — os planos por porte (88_planos_por_porte)
--
-- "E se for uma lanchonete de 1.000 pedidos por dia? O plano tem que ser
-- correto para todo tipo de restaurante." Instala os planos do restaurante
-- (66 e 88) por cima dos do salão e confere:
--
--   1. a vitrine: Grátis, Teste, Essencial R$ 129,90, Avançado R$ 249,90, Grande
--      R$ 449,90 e Rede R$ 849,90; o Profissional fora da venda; e o PRECOS.sql
--      diz o mesmo preço (senão a próxima colagem volta o antigo);
--   2. as faixas (1.000, 3.000, 10.000 e a Rede sem faixa), e os planos pagos
--      iguais em tudo o mais; o WhatsApp automático fora de todos;
--   3. a faixa NÃO trava: 1.100 pedidos no mês do Essencial entram todos;
--   4. dois meses seguidos acima pedem o plano maior; um mês só, não;
--   5. a venda abaixo da faixa pedida é recusada, com a frase que explica;
--      a faixa certa passa;
--   6. o painel lê a faixa, os pedidos do mês e o plano pedido — só quem cuida
--      do plano.
-- ===========================================================================
\set ON_ERROR_STOP on
\ir ../supabase/66_planos_pedihub.sql
\ir ../supabase/88_planos_por_porte.sql

insert into auth.users (id) values
  ('a8800000-0000-0000-0000-00000000000a'),   -- dona da Lanchonete A
  ('c8800000-0000-0000-0000-00000000000c');   -- de fora
insert into public.perfis (id, nome, telefone) values
  ('a8800000-0000-0000-0000-00000000000a', 'Rita', '+5511970008801'),
  ('c8800000-0000-0000-0000-00000000000c', 'Fulano', '+5511970008809')
on conflict (id) do nothing;
insert into public.saloes (id, slug, nome, status, fuso, tipo) values
  ('58800000-0000-0000-0000-00000000000a', 'porte-a', 'Lanchonete A', 'ativo', 'America/Sao_Paulo', 'restaurante'),
  ('58800000-0000-0000-0000-00000000000b', 'porte-b', 'Lanchonete B', 'ativo', 'America/Sao_Paulo', 'restaurante'),
  ('58800000-0000-0000-0000-00000000000c', 'porte-c', 'Lanchonete C', 'ativo', 'America/Sao_Paulo', 'restaurante');
insert into public.assinaturas (salao_id, plano, status, vence_em) values
  ('58800000-0000-0000-0000-00000000000a', 'individual', 'ativa', current_date + 20),
  ('58800000-0000-0000-0000-00000000000b', 'individual', 'ativa', current_date + 20),
  ('58800000-0000-0000-0000-00000000000c', 'individual', 'ativa', current_date + 20)
on conflict (salao_id) do update set plano = excluded.plano, status = excluded.status,
                                     vence_em = excluded.vence_em;
insert into public.vinculos (perfil_id, salao_id, papel, status) values
  ('a8800000-0000-0000-0000-00000000000a', '58800000-0000-0000-0000-00000000000a', 'dono', 'ativo');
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

-- `n` pedidos de um restaurante, `meses` meses atrás (0 = este mês), no dia 5
-- (ou hoje, no mês corrente) do calendário de São Paulo. `base` deixa os
-- números sem repetir.
create or replace function t_pedidos(p_salao uuid, n int, meses int, base int) returns void language sql as $$
  insert into public.pedidos (salao_id, numero, nome, telefone, tipo_entrega,
                              subtotal, taxa_entrega, total, pagamento, criado_em)
  select p_salao, base + g, 'Cliente', '5511966000000', 'retirada', 20, 0, 20, 'pix',
         case when meses = 0 then now()
              else ((date_trunc('month', now() at time zone 'America/Sao_Paulo')
                     - make_interval(months => meses) + interval '4 days 12 hours')
                    at time zone 'America/Sao_Paulo') end
    from generate_series(1, n) g
$$;

\echo ''
\echo '1. A vitrine'
select t_texto('os planos à venda, na ordem',
  (select string_agg(nome || ' ' || preco_mes, ' | ' order by ordem, codigo) from public.planos where ativo),
  'Grátis 0.00 | Teste grátis 0.00 | Essencial 129.90 | Avançado 249.90 | Grande 449.90 | Rede 849.90');
select t_falso('o Profissional saiu da venda',
  (select ativo from public.planos where codigo = 'time'));
\o /dev/null
\ir ../supabase/PRECOS.sql
\o
select t_texto('o PRECOS.sql diz o mesmo preço do 66 e do 88',
  (select string_agg(nome || ' ' || preco_mes, ' | ' order by ordem, codigo) from public.planos where ativo),
  'Grátis 0.00 | Teste grátis 0.00 | Essencial 129.90 | Avançado 249.90 | Grande 449.90 | Rede 849.90');

\echo ''
\echo '2. As faixas, e o resto igual'
select t_texto('as faixas de pedidos por mês',
  (select string_agg(nome || ' ' || coalesce(recursos ->> 'pedidos_faixa', 'sem faixa'), ' | ' order by ordem)
     from public.planos where ativo and preco_mes > 0),
  'Essencial 1000 | Avançado 3000 | Grande 10000 | Rede sem faixa');
select t_igual('Avançado, Grande e Rede: iguais ao Essencial em tudo, menos a faixa',
  (select count(*) from public.planos p, jsonb_each((select recursos from public.planos where codigo = 'individual')) e
    where p.codigo in ('duo', 'equipe', 'salao') and e.key <> 'pedidos_faixa'
      and e.value is distinct from p.recursos -> e.key), 0);
select t_igual('o WhatsApp automático fora de todos os planos pagos (vira pacote)',
  (select count(*) from public.planos where ativo and preco_mes > 0
     and (coalesce((recursos ->> 'mensagens_mes')::int, 0) > 0
          or coalesce((recursos ->> 'lembrete_whatsapp')::boolean, false))), 0);
select t_verdade('o Essencial com os limites do antigo Profissional (1.000 itens, 20.000 clientes)',
  (select (recursos ->> 'max_produtos')::int = 1000 and (recursos ->> 'max_clientes')::int = 20000
     from public.planos where codigo = 'individual'));

\echo ''
\echo '3. A faixa não trava pedido'
select t_pedidos('58800000-0000-0000-0000-00000000000a', 1100, 0, 0);
select t_igual('1.100 pedidos no mês do Essencial (faixa de 1.000): todos entraram',
  public.pedidos_do_mes('58800000-0000-0000-0000-00000000000a', 0), 1100);

\echo ''
\echo '4. Dois meses seguidos acima pedem o plano maior'
-- A: 1.200 no mês passado e 1.100 no retrasado → Avançado.
select t_pedidos('58800000-0000-0000-0000-00000000000a', 1200, 1, 10000);
select t_pedidos('58800000-0000-0000-0000-00000000000a', 1100, 2, 20000);
select t_texto('A passou dos 1.000 dois meses seguidos: o Avançado',
  public.plano_exigido_pela_faixa('58800000-0000-0000-0000-00000000000a'), 'duo');
-- B: 1.200 no mês passado, 900 no retrasado → um mês só, continua o Essencial.
select t_pedidos('58800000-0000-0000-0000-00000000000b', 1200, 1, 0);
select t_pedidos('58800000-0000-0000-0000-00000000000b', 900, 2, 10000);
select t_texto('B passou só um mês: continua o Essencial',
  public.plano_exigido_pela_faixa('58800000-0000-0000-0000-00000000000b'), 'individual');
-- C: 3.500 e 3.200 → o Grande.
select t_pedidos('58800000-0000-0000-0000-00000000000c', 3500, 1, 0);
select t_pedidos('58800000-0000-0000-0000-00000000000c', 3200, 2, 10000);
select t_texto('C passou dos 3.000 dois meses seguidos: o Grande',
  public.plano_exigido_pela_faixa('58800000-0000-0000-0000-00000000000c'), 'equipe');
-- Cancelado não conta.
update public.pedidos set status = 'cancelado'
 where salao_id = '58800000-0000-0000-0000-00000000000b' and numero <= 300;
select t_igual('pedido cancelado não conta na faixa',
  public.pedidos_do_mes('58800000-0000-0000-0000-00000000000b', 1), 900);

\echo ''
\echo '5. A venda respeita a faixa'
select t_texto('A não renova no Essencial: a frase diz por quê e qual é o plano',
  erro_de($$select public.exigir_plano_a_venda('58800000-0000-0000-0000-00000000000a', 'individual')$$),
  'Nos dois últimos meses o restaurante passou de 1.000 pedidos, a faixa do Essencial. A renovação é no plano Avançado.');
select t_texto('A renova no Avançado',
  erro_de($$select public.exigir_plano_a_venda('58800000-0000-0000-0000-00000000000a', 'duo')$$), null);
select t_texto('e pode ir direto para um maior',
  erro_de($$select public.exigir_plano_a_venda('58800000-0000-0000-0000-00000000000a', 'equipe')$$), null);
select t_texto('C não renova no Avançado (pede o Grande)',
  erro_de($$select public.exigir_plano_a_venda('58800000-0000-0000-0000-00000000000c', 'duo')$$),
  'Nos dois últimos meses o restaurante passou de 3.000 pedidos, a faixa do Avançado. A renovação é no plano Grande.');
select t_texto('B (um mês só acima) renova no Essencial',
  erro_de($$select public.exigir_plano_a_venda('58800000-0000-0000-0000-00000000000b', 'individual')$$), null);
select t_texto('o Profissional não se vende mais a quem não está nele',
  erro_de($$select public.exigir_plano_a_venda('58800000-0000-0000-0000-00000000000b', 'time')$$),
  'Este plano não está mais à venda. Escolha um dos planos da tela.');

\echo ''
\echo '6. O painel lê a faixa'
select t_texto('a dona vê os pedidos do mês e a faixa do plano',
  (select (r ->> 'noMes') || ' de ' || (r ->> 'faixa')
     from t_como('a8800000-0000-0000-0000-00000000000a',
                 $q$select public.faixa_de_pedidos('58800000-0000-0000-0000-00000000000a')$q$) r),
  '1100 de 1000');
select t_texto('e o plano que a faixa pede, com a faixa dele',
  (select (r ->> 'exigidoNome') || ' ' || (r ->> 'exigidoFaixa') || ' ' || (r ->> 'exigidoPreco')
     from t_como('a8800000-0000-0000-0000-00000000000a',
                 $q$select public.faixa_de_pedidos('58800000-0000-0000-0000-00000000000a')$q$) r),
  'Avançado 3000 249.90');
select t_verdade('quem é de fora não lê',
  erro_de($$select t_como('c8800000-0000-0000-0000-00000000000c',
                          'select public.faixa_de_pedidos(''58800000-0000-0000-0000-00000000000a'')')$$) is not null);
select t_verdade('nem quem não entrou',
  erro_de($$select t_como(null, 'select public.faixa_de_pedidos(''58800000-0000-0000-0000-00000000000a'')')$$) is not null);

\echo ''
\echo '7. Quem está num plano fora da venda continua lendo o seu'
update public.assinaturas set plano = 'time' where salao_id = '58800000-0000-0000-0000-00000000000a';
select t_texto('a dona do restaurante no Profissional lê o plano dela',
  (select r ->> 'nome' from t_como('a8800000-0000-0000-0000-00000000000a',
     $q$select to_jsonb(p) from public.planos p where codigo = 'time'$q$) r), 'Profissional');
select t_verdade('quem é de fora não lê o Profissional (fora da venda)',
  (select r from t_como('c8800000-0000-0000-0000-00000000000c',
     $q$select to_jsonb(p) from public.planos p where codigo = 'time'$q$) r) is null);
select t_verdade('nem o visitante',
  (select r from t_como(null, $q$select to_jsonb(p) from public.planos p where codigo = 'time'$q$) r) is null);
select t_texto('e a vitrine continua aberta ao visitante',
  (select r ->> 'nome' from t_como(null, $q$select to_jsonb(p) from public.planos p where codigo = 'duo'$q$) r), 'Avançado');
