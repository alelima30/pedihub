-- ===========================================================================
-- PediHub — 100: PIX RECEBIDO (O PIX PELA CHAVE, CONFIRMADO PELA CASA)
--
-- "Quando copio a chave Pix e confirmo o pedido, tem algum atalho para dizer
-- que já foi pago?" O Pix online (81) se confirma sozinho, pelo Mercado
-- Pago. O Pix pela chave, não: o dinheiro cai no banco da casa e o sistema
-- não fica sabendo. O pedido seguia "Pix", o cliente seguia vendo a chave e
-- o entregador seguia sem saber se cobrava.
--
-- Agora a casa confere no banco e toca em "Pix recebido". O pedido fica
-- PAGO no painel (Lista, Quadro e Simples), na notinha e no WhatsApp; o
-- cliente vê "Pix recebido" no acompanhamento; o entregador vê "já pago".
-- Tocou sem querer: Desfazer.
--
--   1. marcar_pix_recebido(): a equipe marca (ou desmarca) o Pix pela chave.
--      Usa a mesma coluna do Pix online, pedidos.pago_em, com
--      pago_online = false: quem já lê pago_em (o painel, o cliente) passa a
--      ver o pago sem mudar nada. O Pix online não se marca nem se desmarca
--      à mão: quem confirma é o Mercado Pago;
--   2. entregas_do_entregador() (o do 97): diz se o pedido já está pago.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

-- ── 1) A casa marca o Pix que caiu ──────────────────────────────────────────
/* Qualquer um da equipe que cuida dos pedidos (é quem confere o banco e
   entrega). Só no Pix pela chave, e não no pedido cancelado. Marcar de novo
   não muda a hora; desmarcar volta o pedido a "Pix" e o cliente volta a ver
   a chave. */
create or replace function public.marcar_pix_recebido(p_pedido uuid, p_recebido boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  if coalesce(v.pago_online, false) then
    raise exception 'Este é Pix online: quem confirma é o Mercado Pago.' using errcode = 'check_violation';
  end if;
  if v.pagamento <> 'pix' then
    raise exception 'Este pedido não é no Pix.' using errcode = 'check_violation';
  end if;
  if v.status = 'cancelado' then
    raise exception 'Este pedido foi cancelado.' using errcode = 'check_violation';
  end if;
  if coalesce(p_recebido, true) then
    update public.pedidos set pago_em = coalesce(pago_em, now()) where id = v.id
      returning pago_em into v.pago_em;
  else
    update public.pedidos set pago_em = null where id = v.id;
    v.pago_em := null;
  end if;
  return jsonb_build_object('ok', true, 'pagoEm', v.pago_em);
end $$;
revoke all on function public.marcar_pix_recebido(uuid, boolean) from public, anon;
grant execute on function public.marcar_pix_recebido(uuid, boolean) to authenticated;

-- ── 2) O entregador sabe que já está pago ───────────────────────────────────
/* O mesmo do 97, com 'pago': o Pix online que caiu e o Pix pela chave que a
   casa marcou. No link do entregador, "Pix: já pago. Não cobre nada." */
create or replace function public.entregas_do_entregador(p_token uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l public.entregador_links; s public.saloes; v_hoje date;
begin
  l := public.entregador_do_link(p_token);
  if l.salao_id is null then return jsonb_build_object('ok', false); end if;
  select * into s from public.saloes where id = l.salao_id;
  v_hoje := (now() at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date;
  return jsonb_build_object(
    'ok', true, 'entregador', l.nome, 'casa', s.nome,
    'telefoneCasa', coalesce(s.whatsapp, s.telefone),
    'cidade', concat_ws(' - ', nullif(btrim(s.endereco->>'cidade'), ''), nullif(btrim(s.endereco->>'uf'), '')),
    'caminho', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'numero', p.numero, 'nome', p.nome, 'telefone', p.telefone,
        'endereco', p.endereco, 'bairro', p.bairro, 'total', p.total, 'pagamento', p.pagamento,
        'troco', p.troco_para, 'observacao', p.observacao, 'saiuEm', p.saiu_em,
        -- 97: onde o cliente está, se ele mandou (o Maps e o Waze vão direto ao ponto).
        'local', p.localizacao,
        -- 100: já pago (o Pix online que caiu, ou o Pix pela chave que a casa marcou).
        'pago', p.pago_em is not null,
        'itens', (select coalesce(jsonb_agg(jsonb_build_object('nome', i.nome, 'quantidade', i.quantidade)
                    order by i.ordem), '[]'::jsonb) from public.pedido_itens i where i.pedido_id = p.id))
        order by p.saiu_em, p.numero)
      from public.pedidos p
     where p.salao_id = l.salao_id and p.status = 'saiu' and p.tipo_entrega = 'entrega' and p.entregador = l.nome), '[]'::jsonb),
    'hoje', coalesce(public.contas_dos_entregadores(l.salao_id, v_hoje, v_hoje, l.nome)->0, jsonb_build_object(
        'entregador', l.nome, 'entregas', 0, 'dinheiro', 0, 'ganha', 0, 'saldo', 0)),
    'entregues', coalesce((select jsonb_agg(jsonb_build_object('numero', p.numero, 'bairro', p.bairro,
        'total', p.total, 'pagamento', p.pagamento, 'entregueEm', p.entregue_em) order by p.entregue_em desc)
      from public.pedidos p
     where p.salao_id = l.salao_id and p.status = 'entregue' and p.tipo_entrega = 'entrega' and p.entregador = l.nome
       and (p.entregue_em at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date = v_hoje), '[]'::jsonb));
end $$;
revoke all on function public.entregas_do_entregador(uuid) from public;
grant execute on function public.entregas_do_entregador(uuid) to anon, authenticated;
