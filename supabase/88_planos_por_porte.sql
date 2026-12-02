-- ===========================================================================
-- 88_planos_por_porte.sql — os planos pelo tamanho da operação
--
-- "E se for uma lanchonete de 1.000 pedidos por dia? Tem que pensar em todo
-- tipo de restaurante e de pedidos, por isso o plano tem que ser correto."
-- (29/11/2026). Um plano só, a R$ 97, servia igual para quem faz 300 pedidos
-- por mês e para quem faz 30.000. Agora o plano é pelo PORTE:
--
--   Grátis     R$ 0     até 50 pedidos por mês (passou, o link para: 66)
--   Essencial  R$ 129,90 até 1.000 pedidos por mês   (uns 33 por dia; era R$ 97 até 02/12/2026)
--   Avançado   R$ 249,90 até 3.000                   (uns 100 por dia)
--   Grande     R$ 449,90 até 10.000                  (uns 330 por dia)
--   Rede       R$ 849,90 acima disso (a partir de; sob medida pelo preço especial)
--
-- Todos os planos pagos têm TODOS os recursos — o Avançado, o Grande e a Rede
-- são o Essencial copiado, só com a faixa maior. O WhatsApp automático sai do
-- plano e vira pacote de mensagens à parte (cada aviso custa na Meta); até a
-- Meta estar ligada, ele aparece como "em breve" (`WHATSAPP_AUTOMATICO_PRONTO`,
-- no app.html). O Profissional (`time`) sai da venda — quem já está nele
-- continua renovando (76).
--
-- ── A FAIXA NÃO TRAVA PEDIDO ──────────────────────────────────────────────
-- `pedidos_faixa` é uma chave nova, de propósito diferente da `pedidos_mes`
-- do Grátis: a do Grátis recusa o pedido (66); a faixa NUNCA recusa. Pedido
-- recusado de quem paga é cliente com fome e restaurante perdendo venda.
--
-- Passou da faixa DOIS MESES SEGUIDOS (os dois últimos meses fechados, no fuso
-- do restaurante), a renovação seguinte é no plano da faixa certa: o painel
-- avisa, e o banco recusa renovar abaixo dela (`exigir_plano_a_venda`, que o
-- Pix e o cartão já chamam). Um mês só acima (uma promoção, um feriado) não
-- muda nada.
--
-- Os códigos são os que o sistema já tinha (`individual`, `duo`, `equipe`,
-- `salao`): a cobrança, o cartão, os módulos adicionais e o painel da
-- plataforma já sabem lidar com eles.
--
-- Pode rodar mais de uma vez. Preço muda aqui E no PRECOS.sql, os dois
-- juntos (o planos_porte.test.sql confere).
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) OS PLANOS
-- ---------------------------------------------------------------------------
-- O Essencial é o Profissional sem o WhatsApp automático e sem o Crediário
-- (módulo à parte) — a mesma conta do 66, repetida aqui para este arquivo
-- bastar sozinho num banco que ainda não recebeu o 66 novo.
update public.planos e
   set recursos = e.recursos || (t.recursos - 'mensagens_mes' - 'lembrete_whatsapp' - 'crediario')
                  || jsonb_build_object('mensagens_mes', 0, 'lembrete_whatsapp', false)
  from public.planos t
 where e.codigo = 'individual' and t.codigo = 'time';

update public.planos set
  nome = 'Essencial', preco_mes = 129.90, ordem = 2, ativo = true,
  recursos = recursos || jsonb_build_object('pedidos_faixa', 1000)
 where codigo = 'individual';

-- O Avançado, o Grande e a Rede: o Essencial inteiro, com a faixa maior (a
-- Rede, sem faixa). Copiado, para nunca um plano maior ter menos recurso.
update public.planos p set
  nome = v.nome, preco_mes = v.preco, ordem = v.ordem, ativo = true,
  recursos = (e.recursos - 'pedidos_faixa')
             || case when v.faixa is null then '{}'::jsonb
                     else jsonb_build_object('pedidos_faixa', v.faixa) end
  from (values ('duo',    'Avançado', 249.90, 3, 3000),
               ('equipe', 'Grande',   449.90, 4, 10000),
               ('salao',  'Rede',     849.90, 5, null::int)) as v(codigo, nome, preco, ordem, faixa),
       public.planos e
 where p.codigo = v.codigo and e.codigo = 'individual';

-- A Rede não tem faixa: tira a chave, caso tenha sobrado de outra colagem.
update public.planos set recursos = recursos - 'pedidos_faixa' where codigo = 'salao';

-- O Profissional sai da venda: o WhatsApp automático vira pacote à parte.
update public.planos set ativo = false, ordem = 9 where codigo = 'time';

/* ⚠ QUEM ESTÁ NUM PLANO FORA DA VENDA CONTINUA LENDO O SEU PLANO.
   A leitura de `planos` era só dos ativos (02_rls: é a vitrine de preços). Com
   o Profissional fora da venda, o painel de quem está nele não achava o
   próprio plano, tratava a casa como Grátis e escondia o Caixa (o
   papeis.test.mjs pegou). Agora lê também o plano de um restaurante em que a
   pessoa trabalha — o visitante sem login continua vendo só a vitrine. */
-- A pergunta "é o plano de uma casa minha?" passa por uma função do dono do
-- banco: o visitante não lê `assinaturas`, e uma subconsulta direta na regra
-- derrubava a vitrine inteira para ele ("permission denied for table
-- assinaturas"). Ela só responde sim/não, e só sobre as casas de quem pergunta.
create or replace function public.plano_de_casa_minha(p_codigo text)
returns boolean language sql stable security definer set search_path = public as $$
  select auth.uid() is not null
     and exists (select 1 from public.assinaturas a
                  where a.plano = p_codigo and public.e_equipe(a.salao_id))
$$;
revoke all on function public.plano_de_casa_minha(text) from public;
grant execute on function public.plano_de_casa_minha(text) to anon, authenticated;

drop policy if exists plano_ler on public.planos;
create policy plano_ler on public.planos for select to anon, authenticated
  using ( ativo or is_super() or public.plano_de_casa_minha(codigo) );

-- ---------------------------------------------------------------------------
-- 2) OS PEDIDOS DE UM MÊS
--
-- `p_meses_atras` 0 é o mês corrente; 1, o passado; 2, o retrasado — sempre no
-- fuso do restaurante. Cancelado e Pix que não caiu não contam: não é venda.
-- ---------------------------------------------------------------------------
create or replace function public.pedidos_do_mes(p_salao uuid, p_meses_atras int default 0)
returns int language sql stable security definer set search_path = public as $$
  with f as (select coalesce(s.fuso, 'America/Sao_Paulo') as fuso from public.saloes s where s.id = p_salao),
       m as (select date_trunc('month', now() at time zone f.fuso)
                      - make_interval(months => greatest(coalesce(p_meses_atras, 0), 0)) as ini,
                    f.fuso
               from f)
  select count(*)::int
    from public.pedidos p, m
   where p.salao_id = p_salao
     and p.criado_em >= (m.ini at time zone m.fuso)
     and p.criado_em <  ((m.ini + interval '1 month') at time zone m.fuso)
     and p.status not in ('cancelado', 'aguardando_pagamento')
$$;
revoke all on function public.pedidos_do_mes(uuid, int) from public, anon, authenticated;
grant execute on function public.pedidos_do_mes(uuid, int) to service_role;

-- ---------------------------------------------------------------------------
-- 3) O PLANO QUE A FAIXA PEDE
--
-- O menor plano à venda cuja faixa cabe no MENOR dos dois últimos meses
-- fechados — "passou dois meses seguidos". Sem pedido nenhum, o Essencial.
-- ---------------------------------------------------------------------------
create or replace function public.plano_exigido_pela_faixa(p_salao uuid)
returns text language plpgsql stable security definer set search_path = public as $$
declare v_menor int;
begin
  v_menor := least(public.pedidos_do_mes(p_salao, 1), public.pedidos_do_mes(p_salao, 2));
  return (select pl.codigo from public.planos pl
           where pl.ativo and pl.preco_mes > 0
             and coalesce((pl.recursos ->> 'pedidos_faixa')::int, 2147483647) >= v_menor
           order by coalesce((pl.recursos ->> 'pedidos_faixa')::int, 2147483647), pl.preco_mes
           limit 1);
end $$;
revoke all on function public.plano_exigido_pela_faixa(uuid) from public, anon, authenticated;
grant execute on function public.plano_exigido_pela_faixa(uuid) to service_role;

-- "1.000", "10.000" — o número como o dono lê.
create or replace function public.milhar(p_n int)
returns text language sql immutable set search_path = public as $$
  select replace(to_char(p_n, 'FM999,999,999'), ',', '.')
$$;

-- ---------------------------------------------------------------------------
-- 4) A VENDA RESPEITA A FAIXA
--
-- A do 76 (plano desativado não se vende), mais: não se compra nem renova um
-- plano de faixa MENOR que a que os dois últimos meses pedem. O Pix
-- (`abrir_cobranca`) e o cartão (`preparar_cartao`) já chamam esta função.
-- ---------------------------------------------------------------------------
create or replace function public.exigir_plano_a_venda(p_salao uuid, p_plano text)
returns void language plpgsql stable security definer set search_path = public as $$
declare
  v_faixa    int;
  v_nome     text;
  v_exigido  text;
  v_faixa_ex int;
  v_nome_ex  text;
begin
  if exists (select 1 from public.planos where codigo = p_plano and not ativo)
     and not exists (select 1 from public.assinaturas where salao_id = p_salao and plano = p_plano)
     and not public.is_super() then
    raise exception 'Este plano não está mais à venda. Escolha um dos planos da tela.'
      using errcode = 'check_violation';
  end if;
  if public.is_super() then return; end if;

  select (recursos ->> 'pedidos_faixa')::int, nome into v_faixa, v_nome
    from public.planos where codigo = p_plano;
  if v_faixa is null then return; end if;          -- sem faixa (a Rede, os antigos)

  v_exigido := public.plano_exigido_pela_faixa(p_salao);
  select coalesce((recursos ->> 'pedidos_faixa')::int, 2147483647), nome into v_faixa_ex, v_nome_ex
    from public.planos where codigo = v_exigido;
  if v_exigido is not null and v_faixa_ex > v_faixa then
    raise exception 'Nos dois últimos meses o restaurante passou de % pedidos, a faixa do %. A renovação é no plano %.',
      public.milhar(v_faixa), v_nome, v_nome_ex
      using errcode = 'check_violation';
  end if;
end $$;
revoke all on function public.exigir_plano_a_venda(uuid, text) from public, anon, authenticated;
grant execute on function public.exigir_plano_a_venda(uuid, text) to service_role;

-- ---------------------------------------------------------------------------
-- 5) O QUE O PAINEL MOSTRA
--
-- Os pedidos deste mês e dos dois anteriores, a faixa do plano (ou o teto do
-- Grátis, que trava) e o plano que a faixa pede. Só para quem cuida do plano.
-- ---------------------------------------------------------------------------
create or replace function public.faixa_de_pedidos(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_plano   text;
  v_rec     jsonb;
  v_exigido text;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  v_plano := public.plano_efetivo(p_salao);
  select recursos into v_rec from public.planos where codigo = v_plano;
  v_exigido := public.plano_exigido_pela_faixa(p_salao);
  return jsonb_build_object(
    'plano',        v_plano,
    'faixa',        (v_rec ->> 'pedidos_faixa')::int,
    'tetoGratis',   (v_rec ->> 'pedidos_mes')::int,
    'noMes',        public.pedidos_do_mes(p_salao, 0),
    'mesPassado',   public.pedidos_do_mes(p_salao, 1),
    'retrasado',    public.pedidos_do_mes(p_salao, 2),
    'exigido',      v_exigido,
    'exigidoNome',  (select nome from public.planos where codigo = v_exigido),
    'exigidoFaixa', (select (recursos ->> 'pedidos_faixa')::int from public.planos where codigo = v_exigido),
    'exigidoPreco', (select preco_mes from public.planos where codigo = v_exigido));
end $$;
revoke all on function public.faixa_de_pedidos(uuid) from public, anon;
grant execute on function public.faixa_de_pedidos(uuid) to authenticated;
