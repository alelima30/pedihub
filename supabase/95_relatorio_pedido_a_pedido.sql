-- ===========================================================================
-- 95_relatorio_pedido_a_pedido.sql — o relatório pedido a pedido, e o resumo
-- de cada cliente
--
-- O dono: "No relatório precisamos conseguir filtrar e exportar como eu
-- quiser, em PDF ou planilha. Clientes eu também consigo exportar?"
--
-- O Relatórios só tinha somas (o `relatorio()`, o `relatorio_vendas()`...):
-- não dava para filtrar "só as entregas pagas no Pix do bairro Centro" nem
-- tirar a lista para a contabilidade. Duas funções, só de leitura:
--
--   · pedidos_do_periodo(salão, de, até): cada pedido do período, pelo dia
--     em que foi FEITO, no fuso da casa, com os itens. O painel filtra e
--     exporta (PDF, Excel, CSV) a partir desta lista. Só dono e quem
--     administra: é o faturamento da casa, pedido a pedido.
--
--   · resumo_dos_clientes(salão): para cada ficha de Clientes, quantos
--     pedidos fez, o primeiro, o último e quanto gastou (só os entregues).
--     O pedido chega pelo WhatsApp, e é por ele que se liga à ficha, como o
--     Novo pedido já faz (87). O "gastou" só vai para a gestão.
--
-- Nenhuma tabela muda. Pode rodar mais de uma vez.
-- ===========================================================================

create or replace function public.pedidos_do_periodo(p_salao uuid, p_de date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso text;
  v_ini  timestamptz;
  v_fim  timestamptz;
  v_lim  constant int := 20000;   -- um ano de uma casa grande cabe; mais que isso, o período é grande demais
  v_n    int;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  if p_de is null or p_ate is null or p_ate < p_de then
    raise exception 'Confira as datas do período.' using errcode = 'check_violation';
  end if;
  if p_ate - p_de > 400 then
    raise exception 'Escolha um período de até 13 meses.' using errcode = 'check_violation';
  end if;
  select coalesce(s.fuso, 'America/Sao_Paulo') into v_fuso from public.saloes s where s.id = p_salao;
  v_ini := (p_de::timestamp) at time zone v_fuso;
  v_fim := ((p_ate + 1)::timestamp) at time zone v_fuso;

  -- Os mesmos de fora da cozinha: o Pix online que ainda não caiu não é pedido.
  select count(*) into v_n
    from public.pedidos p
   where p.salao_id = p_salao and p.criado_em >= v_ini and p.criado_em < v_fim
     and p.status <> 'aguardando_pagamento'
     and not (coalesce(p.pago_online, false) and p.pago_em is null);

  return jsonb_build_object(
    'total', v_n, 'limite', v_lim, 'fuso', v_fuso,
    'lista', coalesce((
      select jsonb_agg(x.j order by x.criado_em)
        from (
          select p.criado_em, jsonb_build_object(
                   'id', p.id, 'numero', p.numero, 'status', p.status,
                   'criado_em', p.criado_em, 'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
                   'entrega', p.tipo_entrega, 'origem', p.origem, 'mesa', p.mesa,
                   'nome', p.nome, 'telefone', p.telefone, 'bairro', p.bairro,
                   'pagamento', p.pagamento, 'pagoOnline', coalesce(p.pago_online, false),
                   'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'desconto', p.desconto,
                   'cupom', p.cupom_codigo, 'total', p.total,
                   'entregador', p.entregador, 'garcom', p.garcom_nome,
                   'motivo', case when p.status = 'cancelado' then p.motivo end,
                   -- Quem cancelou, pelo nome (o 93 guarda a pessoa em cancelado_perfil).
                   'canceladoPor', case when p.status <> 'cancelado' then null
                                        when p.cancelado_por = 'cliente' then 'O cliente, pelo link'
                                        else coalesce((select nullif(btrim(x.nome), '') from public.perfis x
                                                        where x.id = p.cancelado_perfil), 'Equipe') end,
                   'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                                      'nome', i.nome, 'qtd', i.quantidade, 'preco', i.preco,
                                      'categoria', pr.categoria)
                                    order by i.ordem), '[]'::jsonb)
                               from public.pedido_itens i
                               left join public.produtos pr on pr.id = i.produto_id
                              where i.pedido_id = p.id)) as j
            from public.pedidos p
           where p.salao_id = p_salao and p.criado_em >= v_ini and p.criado_em < v_fim
             and p.status <> 'aguardando_pagamento'
             and not (coalesce(p.pago_online, false) and p.pago_em is null)
           order by p.criado_em
           limit v_lim
        ) x), '[]'::jsonb));
end $$;
revoke all on function public.pedidos_do_periodo(uuid, date, date) from public, anon;
grant execute on function public.pedidos_do_periodo(uuid, date, date) to authenticated;

create or replace function public.resumo_dos_clientes(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_gestor boolean;
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  v_gestor := public.e_gestor(p_salao);
  return coalesce((
    with p as (
      select p.telefone,
             count(*) filter (where p.status <> 'cancelado')      as pedidos,
             min(p.criado_em) filter (where p.status <> 'cancelado') as primeiro,
             max(p.criado_em) filter (where p.status <> 'cancelado') as ultimo,
             sum(p.total) filter (where p.status = 'entregue')     as gasto
        from public.pedidos p
       where p.salao_id = p_salao and coalesce(p.telefone, '') <> ''
         and p.status <> 'aguardando_pagamento'
         and not (coalesce(p.pago_online, false) and p.pago_em is null)
       group by p.telefone)
    select jsonb_object_agg(c.id, jsonb_build_object(
             'pedidos', p.pedidos, 'primeiro', p.primeiro, 'ultimo', p.ultimo,
             'gasto', case when v_gestor then round(coalesce(p.gasto, 0), 2) end))
      from public.clientes c
      join p on p.telefone = public.telefone_nacional(c.telefone)
     where c.salao_id = p_salao and coalesce(c.telefone, '') <> ''
  ), '{}'::jsonb);
end $$;
revoke all on function public.resumo_dos_clientes(uuid) from public, anon;
grant execute on function public.resumo_dos_clientes(uuid) to authenticated;
