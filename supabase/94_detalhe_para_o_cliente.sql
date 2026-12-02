-- ===========================================================================
-- 94_detalhe_para_o_cliente.sql — o cliente vê o que saiu grátis e o que
-- pagou a mais, como o atendente
--
-- O dono, com o print do acompanhamento do pedido no celular do cliente:
-- "Pro cliente não está aparecendo o que ele está pagando a mais dos
-- adicionais, organizar que nem pro atendente." O 92 já grava em cada item do
-- pedido a lista das escolhas com o grátis e o cobrado (pedido_itens.opcoes);
-- o painel recebe pelo pedidos_da_loja. Faltava o meu_pedido (a página de
-- acompanhar do cliente, pelo token do pedido) devolver a mesma lista.
--
-- Nada além disso muda: a mesma função do 81, com a lista no item. Ela não
-- leva nenhum dado de outra pessoa: são as escolhas do próprio pedido.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

create or replace function public.meu_pedido(p_token uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'numero', p.numero, 'status', p.status, 'criado_em', p.criado_em,
    'entrega', p.tipo_entrega, 'bairro', p.bairro,
    'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
    'desconto', p.desconto, 'cupom', p.cupom_codigo, 'mesa', p.mesa,
    'fidelidade', case when coalesce((public.cfg_pedidos(s.id)->'fidelidade'->>'ligado')::boolean, false)
                        and coalesce(p.telefone, '') <> '' then (
      select jsonb_build_object(
               'pedidos', (f->>'pedidos')::int, 'desconto', (f->>'desconto')::numeric,
               'faltam', (f->>'pedidos')::int - (x.entregues % (f->>'pedidos')::int),
               'temDesconto', x.entregues / (f->>'pedidos')::int > x.resgates)
        from (select public.cfg_pedidos(s.id)->'fidelidade' as f) ff,
             lateral (select count(*) filter (where q.status = 'entregue') as entregues,
                             count(*) filter (where q.cupom_codigo = 'FIDELIDADE' and q.status <> 'cancelado') as resgates
                        from public.pedidos q where q.salao_id = s.id and q.telefone = p.telefone) x) end,
    'pagamento', p.pagamento, 'troco', p.troco_para, 'motivo', p.motivo,
    'pixOnline', p.pago_online, 'pagoEm', p.pago_em, 'pixExpiraEm', p.pix_expira_em,
    'cancelado_por', p.cancelado_por,
    'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                'observacao', i.observacao,
                -- 94: o que saiu grátis e o que foi cobrado (92), para o cliente também.
                'opcoes', i.opcoes) order by i.ordem), '[]'::jsonb)
                from public.pedido_itens i where i.pedido_id = p.id),
    'casa', s.nome, 'slug', s.slug, 'whatsapp', coalesce(s.whatsapp, s.telefone),
    'tempo', public.cfg_pedidos(s.id)->>'tempo')
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.token = p_token
$$;
revoke all on function public.meu_pedido(uuid) from public;
grant execute on function public.meu_pedido(uuid) to anon, authenticated;
