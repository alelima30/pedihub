-- ===========================================================================
-- 89_dashboard_pedidos.sql — o Dashboard conta PEDIDOS
--
-- "O Dashboard tem algo de agendamento: faça uma varredura em todo o sistema,
-- tire agendamento e coloque pedidos" (29/11/2026). O `painel_grafico()` (30)
-- nasceu no salão: os "pendentes" eram agendamentos esperando resposta, o
-- "hoje" eram atendimentos, e "o que mais vende" só contava SERVIÇO — numa
-- lanchonete, sempre zero, vazio ou de outro negócio.
--
-- Agora:
--   · pendentes   = pedidos esperando alguém aceitar;
--   · hoje        = os pedidos de hoje: quantos ainda andam, quantos foram
--                   feitos e quanto já foi entregue;
--   · o que mais vende = os itens do cardápio, em quantidade, das vendas
--                   fechadas (o pedido entregue vira venda: 65);
--   · o faturamento, quem mais gasta e quem sumiu continuam das vendas
--     fechadas — que já são os pedidos entregues.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

create or replace function public.painel_grafico(p_salao uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso  text;
  v_hoje  date;
begin
  /* Mesma linha do `relatorio()`: faturamento da casa inteira é assunto de
     GESTÃO, não da recepção nem de quem atende. E é ela que impede o dono do
     restaurante B de ler o ano do restaurante A trocando o uuid na chamada. */
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;

  select fuso into v_fuso from public.saloes where id = p_salao;
  v_fuso := coalesce(v_fuso, 'America/Sao_Paulo');
  v_hoje := (now() at time zone v_fuso)::date;

  return jsonb_build_object(

    /* ── DOZE MESES, INCLUSIVE OS VAZIOS ──────────────────────────────────
       O `generate_series` existe para isto: um mês sem faturamento tem que
       aparecer como zero, e não sumir. Vindo só os meses com venda, a linha
       do gráfico ligaria março a setembro como se fossem vizinhos — e o
       restaurante pareceria ter crescido quando na verdade ficou parado. */
    'ano', coalesce((
      select jsonb_agg(jsonb_build_object(
               'mes', to_char(m.ini, 'YYYY-MM'),
               'valor', coalesce((
                 select round(sum(t.total), 2)
                   from public.comandas_totais t
                  where t.salao_id = p_salao and t.status = 'fechada'
                    and (t.fechada_em at time zone v_fuso)::date >= m.ini::date
                    and (t.fechada_em at time zone v_fuso)::date
                        < (m.ini + interval '1 month')::date), 0))
             order by m.ini)
        from generate_series(
               date_trunc('month', v_hoje::timestamp) - interval '11 months',
               date_trunc('month', v_hoje::timestamp),
               interval '1 month') as m(ini)), '[]'::jsonb),

    -- Sete dias terminando HOJE. É a semana móvel, e não a semana do
    -- calendário: quem abre o dashboard numa terça quer os últimos sete
    -- dias, não dois dias de semana e cinco quadradinhos vazios.
    'semana', coalesce((
      select jsonb_agg(jsonb_build_object(
               'dia', d.dia::date,
               'valor', coalesce((
                 select round(sum(t.total), 2)
                   from public.comandas_totais t
                  where t.salao_id = p_salao and t.status = 'fechada'
                    and (t.fechada_em at time zone v_fuso)::date = d.dia::date), 0))
             order by d.dia)
        from generate_series(v_hoje - 6, v_hoje, interval '1 day') as d(dia)),
      '[]'::jsonb),

    /* ── O QUE ESTÁ ESPERANDO O DONO (89) ─────────────────────────────────
       No restaurante, quem espera é o PEDIDO que ainda não foi aceito. O Pix
       online que não caiu não é pedido para a cozinha (81): não conta. */
    'pendentes', (
      select count(*) from public.pedidos p
       where p.salao_id = p_salao and p.status = 'recebido'
         and not (p.pago_online and p.pago_em is null)),

    -- Os pedidos de hoje: os que ainda estão andando (aceitar, preparar,
    -- entregar), quantos foram feitos e quanto já foi entregue.
    'hojeRestam', (
      select count(*) from public.pedidos p
       where p.salao_id = p_salao
         and p.status in ('recebido', 'em_preparo', 'saiu', 'pronto')
         and not (p.pago_online and p.pago_em is null)
         and (p.criado_em at time zone v_fuso)::date = v_hoje),
    'hojePedidos', (
      select count(*) from public.pedidos p
       where p.salao_id = p_salao
         and p.status not in ('cancelado', 'aguardando_pagamento')
         and not (p.pago_online and p.pago_em is null)
         and (p.criado_em at time zone v_fuso)::date = v_hoje),
    'hojeValor', coalesce((
      select round(sum(p.total), 2) from public.pedidos p
       where p.salao_id = p_salao and p.status = 'entregue'
         and (p.criado_em at time zone v_fuso)::date = v_hoje), 0),

    /* ── O QUE MAIS VENDE, NOS ÚLTIMOS 90 DIAS (89) ───────────────────────
       Os itens do cardápio que mais saíram nas vendas fechadas — o pedido
       entregue vira venda (65). Conta a QUANTIDADE (3 X-Bacon num pedido são
       3) e ordena pelo dinheiro. A chave continua `topServicos`, que é a que a
       tela e a configuração do dashboard já guardam. */
    'topServicos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'nome', x.nome, 'qtd', x.qtd, 'valor', x.valor)
             order by x.valor desc)
        from (select coalesce(pr.nome, s.nome, i.descricao, 'Item') as nome,
                     round(sum(i.qtd))::int as qtd,
                     round(sum(i.total), 2) as valor
                from public.comanda_itens i
                join public.comandas c on c.id = i.comanda_id
                left join public.produtos pr on pr.id = i.produto_id
                left join public.servicos s on s.id = i.servico_id
               where c.salao_id = p_salao and c.status = 'fechada'
                 and (c.fechada_em at time zone v_fuso)::date >= v_hoje - 90
               group by 1
               order by 3 desc
               limit 5) x), '[]'::jsonb),

    -- Os clientes que mais gastaram no mesmo período: é com quem o restaurante
    -- fala primeiro numa promoção.
    'topClientes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'nome', x.nome, 'visitas', x.visitas, 'valor', x.valor)
             order by x.valor desc)
        from (select cl.nome,
                     count(distinct t.id) as visitas,
                     round(sum(t.total), 2) as valor
                from public.comandas_totais t
                join public.clientes cl on cl.id = t.cliente_id
               where t.salao_id = p_salao and t.status = 'fechada'
                 and (t.fechada_em at time zone v_fuso)::date >= v_hoje - 90
               group by cl.id, cl.nome
               order by 3 desc
               limit 5) x), '[]'::jsonb),

    /* ── QUEM SUMIU ───────────────────────────────────────────────────────
       Cliente que já veio e não volta há mais de 60 dias. É a lista mais
       rentável que um restaurante tem e a que ninguém faz: trazer de volta quem já
       conhece a casa custa uma mensagem, e conquistar uma nova custa
       anúncio.

       ⚠ QUEM NUNCA VEIO NÃO ENTRA. Ficha cadastrada e nunca atendida não é
       "sumida", é cadastro — e misturá-las faria o número crescer com o
       cadastro em vez de com o problema. */
    'sumidas', (
      select count(*) from (
        select t.cliente_id, max((t.fechada_em at time zone v_fuso)::date) as ultima
          from public.comandas_totais t
         where t.salao_id = p_salao and t.status = 'fechada'
         group by t.cliente_id) u
       where u.ultima < v_hoje - 60),

    'dia', v_hoje
  );
end $$;

/* A mesma porta do `relatorio()`: só quem está logado, e a própria função
   confere se é gestão. `anon` não entra — a página pública nunca precisa
   disto, e faturamento do restaurante não é assunto de visitante. */
revoke all on function public.painel_grafico(uuid) from public, anon;
grant execute on function public.painel_grafico(uuid) to authenticated;
