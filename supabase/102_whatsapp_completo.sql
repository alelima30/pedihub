-- ===========================================================================
-- PediHub — 102: o aviso do WhatsApp da lanchonete com o pedido COMPLETO
--
-- "Funcionou, porém vem resumido... tem que ter todas as informações: que
-- lanche, valores e todos os detalhes, como o pedido. E demorou para chegar."
--
-- 1) A mensagem completa. Três modelos novos na conta de cada casa conectada
--    (o servidor cria: _wa/loja.js), com os itens, o endereço, o pagamento, o
--    total e a previsão, e o botão "Acompanhar o pedido":
--      pedido aceito        pedihub_pedido_completo   (8 valores + botão)
--      saiu para entrega    pedihub_pedido_saiu       (6 valores + botão)
--      pronto para retirar  pedihub_pedido_retirar    (6 valores)
--    O cancelado continua o de antes (101).
--
--    ⚠ A Meta NÃO aceita quebra de linha dentro de um valor: os itens vão um
--    depois do outro, separados por " · ", e o botão abre o pedido inteiro.
--
--    O curto de antes continua na linha da fila (modelo e variaveis): enquanto
--    a Meta não aprova o modelo novo, o servidor manda o curto. Nada fica sem
--    aviso na troca.
--
-- 2) Sem demora. A fila da casa aceita o estabelecimento (p_salao): o painel
--    pede o envio na hora em que a lanchonete toca no botão, sem esperar a
--    volta do despertador. O despertador continua, para o que sobrar.
--
-- Os valores são montados NA HORA DO ENVIO, e não quando o aviso entra na
-- fila: o entregador escolhido depois do aceite já sai no "saiu para entrega".
--
-- Pode rodar mais de uma vez. Precisa do 101.
-- ===========================================================================

-- ── 1) As peças da mensagem completa ────────────────────────────────────────

/* O nome do item como o cliente leu no cardápio, numa linha só. O banco grava
   "Milk-shake — Sabor: Morango" (ou com " · " entre os grupos): vira
   "Milk-shake, Sabor: Morango", com os grupos separados por "; " (o " · "
   fica para separar um item do outro). */
create or replace function public.nome_do_item_no_aviso(p_nome text)
returns text language sql immutable set search_path = public as $$
  select case
    when position(' — ' in n) > 0
      then split_part(n, ' — ', 1) || ', '
           || replace(substr(n, position(' — ' in n) + 3), ' · ', '; ')
    when position(' · ' in n) > 0 and position(': ' in substr(n, position(' · ' in n))) > 0
      then split_part(n, ' · ', 1) || ', '
           || replace(substr(n, position(' · ' in n) + 3), ' · ', '; ')
    else n
  end
  from (select btrim(coalesce(p_nome, '')) as n) x
$$;

/* Os itens, um depois do outro: "1x X-Salada, obs.: sem cebola (R$ 22,00) ·
   1x Milk-shake, Sabor: Morango (R$ 18,00)". Com muitos itens, para antes de
   passar do tamanho que a Meta aceita e diz quantos faltam (o botão mostra
   todos). A observação do pedido vai no fim. */
create or replace function public.itens_do_aviso(p_pedido uuid)
returns text language plpgsql stable security definer set search_path = public as $$
declare
  r record;
  v_out text := '';
  v_um text;
  v_resto int := 0;
  v_obs text;
  v_teto int;
begin
  /* A observação do pedido vai no fim e não pode ser cortada: o espaço dela
     sai do espaço dos itens. */
  select nullif(btrim(regexp_replace(coalesce(p.observacao, ''), '\s+', ' ', 'g')), '') into v_obs
    from public.pedidos p where p.id = p_pedido;
  v_obs := left(v_obs, 200);
  v_teto := 640 - coalesce(length(' · Obs. do pedido: ' || v_obs), 0);
  for r in
    select i.quantidade, i.nome, i.preco, nullif(btrim(coalesce(i.observacao, '')), '') as obs
      from public.pedido_itens i
     where i.pedido_id = p_pedido
     order by i.ordem nulls last, i.id
  loop
    v_um := coalesce(r.quantidade, 1) || 'x ' || public.nome_do_item_no_aviso(r.nome)
         || coalesce(', obs.: ' || r.obs, '')
         || ' (' || case when coalesce(r.preco, 0) * coalesce(r.quantidade, 1) = 0 then 'grátis'
                         else public.reais(r.preco * coalesce(r.quantidade, 1)) end || ')';
    if v_resto > 0 or length(v_out) + length(v_um) > v_teto then
      v_resto := v_resto + 1;
    else
      v_out := v_out || case when v_out = '' then '' else ' · ' end || v_um;
    end if;
  end loop;
  if v_resto > 0 then
    v_out := v_out || ' · e mais ' || v_resto
          || case when v_resto = 1 then ' item' else ' itens' end || ' (veja no botão)';
  end if;
  if v_obs is not null then
    v_out := v_out || case when v_out = '' then '' else ' · ' end || 'Obs. do pedido: ' || v_obs;
  end if;
  return nullif(v_out, '');
end $$;

/* Onde: "Entrega: Rua das Flores, 120 · ap 3 · Cidade Nova", "Retirada:
   Rua Principal, 45 · Centro" (o endereço da casa), ou "Mesa 4". No "saiu
   para entrega", o entregador vai junto. O endereço da casa pode ser o
   formato antigo (uma linha só, texto). */
create or replace function public.local_do_aviso(p_pedido uuid, p_tipo text)
returns text language sql stable security definer set search_path = public as $$
  select case
    when p.tipo_entrega = 'entrega' then
      'Entrega: ' || coalesce(nullif(concat_ws(' · ',
          nullif(concat_ws(', ', nullif(btrim(p.endereco->>'rua'), ''), nullif(btrim(p.endereco->>'numero'), '')), ''),
          nullif(btrim(p.endereco->>'complemento'), ''),
          coalesce(nullif(btrim(p.endereco->>'bairro'), ''), nullif(btrim(p.bairro), ''))), ''),
        'no endereço combinado')
      || case when p_tipo = 'pedido_a_caminho' and nullif(btrim(coalesce(p.entregador, '')), '') is not null
              then ' · entregador ' || btrim(p.entregador) else '' end
    when p.tipo_entrega = 'mesa' then coalesce('Mesa ' || nullif(btrim(p.mesa), ''), 'Na mesa')
    else coalesce(
      case when p_tipo = 'pedido_pronto' then 'Retirar em: ' else 'Retirada: ' end
      || nullif(case when jsonb_typeof(s.endereco) = 'string' then btrim(s.endereco #>> '{}')
                              when jsonb_typeof(s.endereco) = 'object' then concat_ws(' · ',
          nullif(concat_ws(' · ',
            nullif(concat_ws(', ', nullif(btrim(s.endereco->>'logradouro'), ''), nullif(btrim(s.endereco->>'numero'), '')), ''),
            nullif(btrim(s.endereco->>'complemento'), '')), ''),
          nullif(concat_ws(' · ', nullif(btrim(s.endereco->>'bairro'), ''),
            nullif(concat_ws('/', nullif(btrim(s.endereco->>'cidade'), ''), nullif(btrim(s.endereco->>'uf'), '')), '')), ''))
                         end, ''),
      -- A casa sem endereço no cadastro.
      case when p_tipo = 'pedido_pronto' then 'Retirar no balcão' else 'Retirada no balcão' end)
  end
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.id = p_pedido
$$;

/* Como paga: "Pix, já pago", "Pix, chave: ...", "Dinheiro, troco para
   R$ 50,00", "Cartão de débito". A chave Pix só sai se a casa tem Pix e o
   pedido ainda não foi pago, para o cliente pagar antes de o entregador
   chegar (a mesma regra do aviso pelo botão). */
create or replace function public.pagamento_do_aviso(p_pedido uuid)
returns text language sql stable security definer set search_path = public as $$
  select case
    when coalesce(p.pago_online, false) or p.pago_em is not null then 'Pix, já pago'
    when p.pagamento = 'pix' then 'Pix'
         || coalesce(', chave: ' || nullif(btrim(coalesce(s.cfg->'pagamentos'->>'pix', '')), ''), '')
    when p.pagamento = 'dinheiro' then 'Dinheiro'
         || case when coalesce(p.troco_para, 0) > 0 then ', troco para ' || public.reais(p.troco_para) else '' end
    when p.pagamento = 'debito'  then 'Cartão de débito'
    when p.pagamento = 'credito' then 'Cartão de crédito'
    when p.pagamento = 'cartao'  then 'Cartão'
    when p.pagamento = 'na_mesa' then 'Na mesa, no fim'
    else coalesce(nullif(btrim(coalesce(p.pagamento, '')), ''), 'a combinar')
  end
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.id = p_pedido
$$;

/* O total, com o que entra nele: "R$ 45,00 (com R$ 5,00 de entrega)",
   "R$ 40,00 + taxa de entrega a combinar", "R$ 38,00 (com R$ 5,00 de
   entrega e R$ 2,00 de desconto)". */
create or replace function public.total_do_aviso(p_pedido uuid, p_detalhe boolean default true)
returns text language sql stable security definer set search_path = public as $$
  select public.reais(p.total)
    || case when p.taxa_a_combinar and p.taxa_combinada_em is null then ' + taxa de entrega a combinar' else '' end
    || case when not p_detalhe then ''
            else coalesce(' (com ' || nullif(concat_ws(' e ',
                   case when p.tipo_entrega = 'entrega' and coalesce(p.taxa_entrega, 0) > 0
                             and not (p.taxa_a_combinar and p.taxa_combinada_em is null)
                        then public.reais(p.taxa_entrega) || ' de entrega' end,
                   case when coalesce(p.desconto, 0) > 0 then public.reais(p.desconto) || ' de desconto' end), '') || ')', '')
       end
  from public.pedidos p where p.id = p_pedido
$$;

/* O aviso completo de um pedido: { modelo, variaveis, botao }. A ordem das
   variáveis é o contrato com o texto dos modelos (MODELOS em _wa/loja.js).
   `botao` é o código do pedido, que completa o endereço do botão
   "Acompanhar o pedido" (cardapio.html?pedido=<código>). Tipo sem modelo
   completo (o cancelado): null, e sai o de antes. */
create or replace function public.aviso_completo(p_pedido uuid, p_tipo text)
returns jsonb language sql stable security definer set search_path = public as $$
  select case p_tipo
    when 'pedido_confirmado' then jsonb_build_object(
      'modelo', 'pedihub_pedido_completo',
      'variaveis', jsonb_build_array(
        public.variavel_limpa(c.primeiro), public.variavel_limpa(p.numero::text), public.variavel_limpa(s.nome),
        public.variavel_limpa(public.itens_do_aviso(p.id), 700),
        public.variavel_limpa(public.local_do_aviso(p.id, p_tipo), 200),
        public.variavel_limpa(public.pagamento_do_aviso(p.id), 140),
        public.variavel_limpa(public.total_do_aviso(p.id), 140),
        public.variavel_limpa(coalesce(public.cfg_pedidos(p.salao_id)->>'tempo', 'em breve'), 60)),
      'botao', p.token::text)
    when 'pedido_a_caminho' then jsonb_build_object(
      'modelo', 'pedihub_pedido_saiu',
      'variaveis', jsonb_build_array(
        public.variavel_limpa(c.primeiro), public.variavel_limpa(p.numero::text), public.variavel_limpa(s.nome),
        public.variavel_limpa(public.local_do_aviso(p.id, p_tipo), 200),
        public.variavel_limpa(public.total_do_aviso(p.id, false), 140),
        public.variavel_limpa(public.pagamento_do_aviso(p.id), 140)),
      'botao', p.token::text)
    when 'pedido_pronto' then jsonb_build_object(
      'modelo', 'pedihub_pedido_retirar',
      'variaveis', jsonb_build_array(
        public.variavel_limpa(c.primeiro), public.variavel_limpa(p.numero::text), public.variavel_limpa(s.nome),
        public.variavel_limpa(public.local_do_aviso(p.id, p_tipo), 200),
        public.variavel_limpa(public.total_do_aviso(p.id, false), 140),
        public.variavel_limpa(public.pagamento_do_aviso(p.id), 140)))
  end
  from public.pedidos p
  join public.saloes s on s.id = p.salao_id
  cross join lateral (select coalesce(nullif(split_part(btrim(coalesce(p.nome, '')), ' ', 1), ''), 'cliente') as primeiro) c
  -- Sem o código do pedido não há botão: sai o aviso de antes.
  where p.id = p_pedido and (p.token is not null or p_tipo = 'pedido_pronto')
$$;

-- ── 2) A fila da casa: o aviso completo, e uma casa só quando o painel pede ─
/* A mesma do 101, com três colunas a mais (a conta, os modelos que a casa já
   tem e o aviso completo) e o filtro por casa. A assinatura muda: a antiga
   sai antes. O despertador chama sem p_salao (todas as casas); o painel, com. */
drop function if exists public.notificacao_proxima_loja(int);
create or replace function public.notificacao_proxima_loja(p_lote int default 1, p_salao uuid default null)
returns table (id uuid, salao_id uuid, destino text, corpo text, tipo text,
               modelo text, variaveis jsonb, phone_id text, token text,
               waba_id text, modelos jsonb, completo jsonb)
language plpgsql security definer set search_path = public as $$
begin
  update public.notificacoes n
     set status = 'cancelado', motivo = 'venceu antes de ser enviada'
    from public.whatsapp_lojas w
   where w.salao_id = n.salao_id and n.status = 'pendente'
     and n.quando < now() - interval '6 hours';

  update public.notificacoes n
     set status = 'falhou', erro_codigo = 'sem_resposta',
         erro_msg = 'O envio começou e o servidor não respondeu. Não dá para '
                 || 'saber se chegou, por isso não foi repetida.'
    from public.whatsapp_lojas w
   where w.salao_id = n.salao_id and n.status = 'enviando' and n.pela_loja
     and coalesce(n.proxima_em, n.quando + interval '1 hour') < now();

  return query
  with alvo as (
    select n.id
      from public.notificacoes n
      join public.whatsapp_lojas w on w.salao_id = n.salao_id
     where n.status = 'pendente'
       and n.quando <= now()
       and (n.proxima_em is null or n.proxima_em <= now())
       and n.tipo = any (public.avisos_da_loja())
       and w.estado = 'ligado' and w.token is not null
       and coalesce((w.avisos ->> n.tipo)::boolean, true)
       and (p_salao is null or n.salao_id = p_salao)
     order by n.quando
     limit greatest(1, p_lote)
     for update of n skip locked)
  update public.notificacoes n
     set status = 'enviando', tentativas = n.tentativas + 1,
         proxima_em = now() + interval '10 minutes', pela_loja = true
    from alvo, public.whatsapp_lojas w
   where n.id = alvo.id and w.salao_id = n.salao_id
  returning n.id, n.salao_id, n.destino, n.corpo, n.tipo, n.modelo, n.variaveis, w.phone_id, w.token,
            w.waba_id, w.modelos,
            case when n.pedido_id is not null then public.aviso_completo(n.pedido_id, n.tipo) end;
end $$;

-- ── As portas ───────────────────────────────────────────────────────────────
revoke all on function public.nome_do_item_no_aviso(text) from public, anon, authenticated;
revoke all on function public.itens_do_aviso(uuid) from public, anon, authenticated;
revoke all on function public.local_do_aviso(uuid, text) from public, anon, authenticated;
revoke all on function public.pagamento_do_aviso(uuid) from public, anon, authenticated;
revoke all on function public.total_do_aviso(uuid, boolean) from public, anon, authenticated;
revoke all on function public.aviso_completo(uuid, text) from public, anon, authenticated;
revoke all on function public.notificacao_proxima_loja(int, uuid) from public, anon, authenticated;
grant execute on function public.aviso_completo(uuid, text) to service_role;
grant execute on function public.notificacao_proxima_loja(int, uuid) to service_role;
