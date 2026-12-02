-- ===========================================================================
-- 92_detalhe_dos_gratis.sql — o que saiu grátis e o que foi cobrado, em cada
-- pedido: no cartão do pedido, na notinha e no relatório
--
-- O dono, olhando um açaí de 500 ml com 7 adicionais no painel: "Tem que estar
-- especificado para o atendente o que é grátis e o que é pago, sair até na
-- notinha, tudo certinho detalhado, para não dar erro e para puxar no
-- relatório depois." O 91 cobrava certo (5 grátis, 2 a R$ 2), mas o pedido só
-- guardava o nome e o preço final: ninguém via QUAIS saíram de graça.
--   · preco_com_opcoes: cada escolha vem com a quantidade, o preço da unidade,
--     quantas saíram de graça e quanto foi cobrado. O pedido já grava essa
--     lista (pedido_itens.opcoes) em todos os caminhos — link, balcão, mesa e
--     garçom — então nenhuma função de pedido precisou mudar;
--   · pedidos_da_loja: o painel recebe a lista, para o cartão e a notinha;
--   · relatorio_adicionais: quantos de cada adicional saíram no período,
--     quantos grátis, quantos cobrados e quanto entrou.
-- Pedido feito antes deste arquivo não tem o detalhe: o painel mostra como
-- mostrava, só com os nomes.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

create or replace function public.preco_com_opcoes(p_produto uuid, p_base numeric, p_opcoes jsonb)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  g          record;
  v_todos    uuid[];
  v_ids      uuid[];
  v_sel      record;
  v_preco    numeric := coalesce(p_base, 0);
  v_partes   text[] := '{}';
  v_lista    jsonb := '[]'::jsonb;
  v_txt      text;
  v_frac     text;
  v_total    int;
  v_zeros    int := 0;
  v_desconto numeric := 0;
  v_livres   jsonb := '{}'::jsonb;   -- 92: quantas unidades de cada opção saíram de graça
  v_det      jsonb;
begin
  if p_opcoes is not null and jsonb_typeof(p_opcoes) <> 'array' then
    raise exception 'As opções do item vieram num formato que não entendo.' using errcode = 'check_violation';
  end if;
  begin
    select coalesce(array_agg(x::uuid), '{}') into v_todos
      from jsonb_array_elements_text(coalesce(p_opcoes, '[]'::jsonb)) x;
  exception when others then
    raise exception 'Uma das opções do item não existe mais. Confira o pedido.' using errcode = 'check_violation';
  end;
  if cardinality(v_todos) > 300 then
    raise exception 'Opções demais neste item.' using errcode = 'check_violation';
  end if;
  select coalesce(array_agg(distinct i), '{}') into v_ids from unnest(v_todos) i;

  -- Toda opção escolhida tem de ser deste item e estar ligada.
  if exists (select 1 from unnest(v_ids) i
              where not exists (select 1 from public.produto_opcoes o
                                  join public.produto_grupos gg on gg.id = o.grupo_id
                                 where o.id = i and gg.produto_id = p_produto and o.ativo)) then
    raise exception 'Uma das opções escolhidas não está mais disponível. Confira o pedido.'
      using errcode = 'check_violation';
  end if;

  /* 91: OS GRÁTIS DO ITEM. Contam todas as unidades dos grupos que entram na
     conta (e que somam). As de R$ 0 gastam os grátis primeiro e não podem
     passar do limite; as com preço ocupam o que sobrar, as mais caras antes,
     e o resto é cobrado. */
  select gratis_total into v_total from public.produtos where id = p_produto;
  if v_total is not null then
    select coalesce(sum(e.qtd) filter (where e.preco = 0), 0) into v_zeros
      from public.opcoes_escolhidas(p_produto, v_todos) e
      join public.produto_grupos gg on gg.id = e.grupo_id
     where gg.conta_gratis and gg.regra = 'soma';
    if v_zeros > v_total then
      raise exception 'Neste item são até % itens grátis no total, e foram escolhidos %. Tire %.',
        v_total, v_zeros, v_zeros - v_total
        using errcode = 'check_violation';
    end if;
    select coalesce(sum(u.preco), 0) into v_desconto
      from (select e.preco
              from public.opcoes_escolhidas(p_produto, v_todos) e
              join public.produto_grupos gg on gg.id = e.grupo_id
              cross join generate_series(1, e.qtd)
             where gg.conta_gratis and gg.regra = 'soma' and e.preco > 0
             order by e.preco desc
             limit greatest(v_total - v_zeros, 0)) u;
    /* 92: QUAIS saíram de graça, para o cartão do pedido, a notinha e o
       relatório. A mesma ordem da conta: as de R$ 0 primeiro, depois as mais
       caras; empatou o preço, vale a ordem do cardápio (o grupo, depois a
       opção). As N primeiras unidades são as grátis. */
    select coalesce(jsonb_object_agg(x.id, x.livres), '{}'::jsonb) into v_livres
      from (select r.id, count(*) filter (where r.n <= v_total) as livres
              from (select e.id, row_number() over (order by (e.preco = 0) desc, e.preco desc,
                                                            gg.ordem, e.ordem, e.nome) as n
                      from public.opcoes_escolhidas(p_produto, v_todos) e
                      join public.produto_grupos gg on gg.id = e.grupo_id
                      cross join generate_series(1, e.qtd)
                     where gg.conta_gratis and gg.regra = 'soma') r
             group by r.id) x;
  end if;

  for g in select * from public.produto_grupos where produto_id = p_produto order by ordem, nome loop
    select coalesce(sum(e.qtd), 0) as n, count(*) as distintas,
           coalesce(sum(e.preco * e.qtd), 0) as soma, coalesce(max(e.preco), 0) as maior,
           coalesce(avg(e.preco), 0) as media,
           string_agg(case when e.qtd > 1 then e.qtd || 'x ' else '' end || e.nome, ', '
                      order by e.ordem, e.nome) as nomes,
           array_agg(case when e.qtd > 1 then e.qtd || 'x ' else '' end || e.nome
                     order by e.ordem, e.nome) as lista
      into v_sel
      from public.opcoes_escolhidas(p_produto, v_todos) e where e.grupo_id = g.id;
    if v_sel.n < g.min then
      raise exception '%', case when g.min = 1 then format('Escolha %s.', lower(g.nome))
                                else format('Em "%s", escolha pelo menos %s.', g.nome, g.min) end
        using errcode = 'check_violation';
    end if;
    if v_sel.n > g.max then
      raise exception 'Em "%", escolha no máximo %.', g.nome, g.max using errcode = 'check_violation';
    end if;
    if v_sel.n = 0 then continue; end if;

    v_preco := v_preco + round(case g.regra when 'maior' then v_sel.maior
                                            when 'media' then v_sel.media
                                            else v_sel.soma end, 2);
    -- Meio a meio: "½ Calabresa, ½ Frango" (um terço, um quarto...).
    if g.regra <> 'soma' and v_sel.distintas > 1 then
      v_frac := case v_sel.distintas when 2 then '½' when 3 then '⅓' when 4 then '¼'
                                     else '1/' || v_sel.distintas end;
      select string_agg(v_frac || ' ' || n, ', ') into v_txt from unnest(v_sel.lista) n;
    else
      v_txt := v_sel.nomes;
    end if;
    v_partes := v_partes || (g.nome || ': ' || v_txt);
    /* 92: cada escolha com a quantidade, o preço da unidade, quantas saíram
       de graça e quanto foi cobrado. O pedido grava esta lista (pedido_itens.
       opcoes) em qualquer caminho: link, balcão, mesa e garçom. No meio a
       meio o preço é da regra do grupo, e não da opção: sem "cobrado". */
    select jsonb_agg(jsonb_build_object(
             'nome', e.nome, 'qtd', e.qtd, 'preco', e.preco,
             'gratis', coalesce((v_livres ->> e.id::text)::int, 0),
             'cobrado', case when g.regra = 'soma'
                             then e.preco * (e.qtd - coalesce((v_livres ->> e.id::text)::int, 0)) end)
           order by e.ordem, e.nome)
      into v_det
      from public.opcoes_escolhidas(p_produto, v_todos) e where e.grupo_id = g.id;
    v_lista := v_lista || jsonb_build_object('grupo', g.nome, 'opcoes', to_jsonb(v_sel.lista),
      'itens', v_det,
      'gratisDoItem', case when v_total is not null and g.conta_gratis and g.regra = 'soma' then v_total end);
  end loop;

  return jsonb_build_object('preco', round(v_preco - v_desconto, 2),
                            'texto', array_to_string(v_partes, ' · '),
                            'opcoes', v_lista,
                            'base', coalesce(p_base, 0),
                            'gratis', case when v_total is not null
                                           then jsonb_build_object('total', v_total, 'desconto', v_desconto) end);
end $$;

create or replace function public.pedidos_da_loja(p_salao uuid, p_horas int default 24)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', p.id, 'numero', p.numero, 'status', p.status,
             'nome', p.nome, 'telefone', p.telefone, 'entrega', p.tipo_entrega,
             'endereco', p.endereco, 'bairro', p.bairro,
             'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
             'desconto', p.desconto, 'cupom', p.cupom_codigo, 'vendaErro', p.venda_erro,
             'origem', p.origem, 'mesa', p.mesa, 'entregador', p.entregador,
             'garcom', p.garcom_nome, 'conta', p.conta_id,
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'pagoOnline', p.pago_online, 'pagoEm', p.pago_em,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'minutos', public.minutos_na_cozinha(p.status, p.aceito_em),
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'id', i.id, 'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'garcom', i.garcom_nome, 'observacao', i.observacao,
                         -- 92: o que foi escolhido, com o que saiu grátis e o que foi cobrado.
                         'opcoes', i.opcoes,
                         'tempo', i.tempo_preparo, 'pronto', i.pronto_em is not null,
                         'atrasado', public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))
                         order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       -- (81) O Pix online que ainda não caiu não é pedido para a cozinha.
       and p.status <> 'aguardando_pagamento'
       and not (p.pago_online and p.pago_em is null)
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;

/* Os adicionais do período: cada opção, quantas vezes saiu, quantas grátis,
   quantas cobradas e quanto entrou. Conta pela data da venda (o pedido
   entregue), como o faturamento e a "Loja pelo link" do Relatórios. */
create or replace function public.relatorio_adicionais(p_salao uuid, p_de date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_fuso text; v_ini timestamptz; v_fim timestamptz;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  if p_de is null or p_ate is null or p_ate < p_de then
    raise exception 'Confira as datas do período.' using errcode = 'check_violation';
  end if;
  select coalesce(s.fuso, 'America/Sao_Paulo') into v_fuso from public.saloes s where s.id = p_salao;
  v_ini := (p_de::timestamp) at time zone v_fuso;
  v_fim := ((p_ate + 1)::timestamp) at time zone v_fuso;
  return coalesce((
    select jsonb_agg(jsonb_build_object('grupo', x.grupo, 'nome', x.nome, 'qtd', x.qtd,
                                        'gratis', x.gratis, 'cobrados', x.qtd - x.gratis, 'valor', x.valor)
                     order by x.qtd desc, x.grupo, x.nome)
      from (select g ->> 'grupo' as grupo, it ->> 'nome' as nome,
                   sum((it ->> 'qtd')::int * i.quantidade) as qtd,
                   sum(coalesce((it ->> 'gratis')::int, 0) * i.quantidade) as gratis,
                   sum(coalesce((it ->> 'cobrado')::numeric, 0) * i.quantidade) as valor
              from public.pedidos p
              join public.pedido_itens i on i.pedido_id = p.id
              cross join lateral jsonb_array_elements(
                case when jsonb_typeof(i.opcoes) = 'array' then i.opcoes else '[]'::jsonb end) g
              cross join lateral jsonb_array_elements(
                case when jsonb_typeof(g -> 'itens') = 'array' then g -> 'itens' else '[]'::jsonb end) it
             where p.salao_id = p_salao and p.status = 'entregue'
               and p.entregue_em >= v_ini and p.entregue_em < v_fim
             group by 1, 2) x
  ), '[]'::jsonb);
end $$;

revoke all on function public.preco_com_opcoes(uuid, numeric, jsonb) from public, anon, authenticated;
revoke all on function public.relatorio_adicionais(uuid, date, date) from public, anon;
grant execute on function public.relatorio_adicionais(uuid, date, date) to authenticated;
