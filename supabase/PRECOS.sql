-- ===========================================================================
-- PRECOS.sql — o preço de tabela de cada plano
--
-- Cole no SQL Editor do Supabase e rode. Hoje (02/12/2026), pelo porte (88):
-- Essencial R$ 129,90, Avançado R$ 249,90, Grande R$ 449,90, Rede R$ 849,90 (até
-- 02/12/2026 eram R$ 97, R$ 197, R$ 397 e R$ 797); o
-- Profissional (R$ 147) saiu da venda, mas quem está nele renova. Quem paga no Pix vê o preço novo na
-- próxima renovação. A renovação no CARTÃO foi autorizada no Mercado Pago com
-- o valor da época: para quem já assina no cartão, o valor novo só vale
-- quando ele desligar e ligar de novo a renovação (e os Termos pedem 30 dias
-- de aviso antes de mudar o preço de quem já paga).
--
-- Por que existe à parte: o 00_tudo e o 98_modulos também gravam o preço do
-- Essencial e do Profissional (no 66_planos_pedihub.sql), mas só quando são
-- colados inteiros. Este arquivo aplica o preço AGORA, sem colar mais nada.
--
-- ⚠ Para mudar um preço no futuro, troque o número AQUI e no
-- 66_planos_pedihub.sql (Essencial e Profissional) ou no 88_planos_por_porte.sql
-- (Avançado, Grande e Rede), juntos — senão a próxima colagem do 98_modulos
-- volta o preço antigo. O planos_porte.test.sql confere que dizem o mesmo.
-- ===========================================================================

update public.planos p
   set preco_mes = v.preco
  from (values
          ('gratuito',     0.00),
          ('trial',        0.00),
          ('basico',      49.90),
          ('individual', 129.90),
          ('duo',        249.90),
          ('time',       147.00),
          ('equipe',     449.90),
          ('salao',      849.90)
       ) as v(codigo, preco)
 where p.codigo = v.codigo;

-- Os preços especiais por restaurante (13_cobranca, 1b) NÃO mudam aqui: um
-- desconto dado a um restaurante (o preço de fundador, por exemplo) continua
-- valendo. Para tirar TODOS os preços especiais de uma vez e todo mundo pagar a
-- tabela, tire os dois traços do começo das três linhas abaixo e rode de novo.
-- update public.assinaturas
--    set precos_especiais = '{}'::jsonb
--  where precos_especiais is distinct from '{}'::jsonb;

-- O resultado, para conferir na tela do Supabase.
select codigo, nome, preco_mes
  from public.planos
 order by ordem, codigo;
