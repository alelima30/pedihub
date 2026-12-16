-- ===========================================================================
-- PediHub — 97: BAIRRO FORA DA LISTA, COM A TAXA A COMBINAR
--
-- "Se o cliente precisar pedir um lanche e não tem o bairro dele cadastrado,
-- que é longe, como é que eu faço? Nem todos os bairros vou saber como
-- colocar a taxa." Antes, com a lista de bairros preenchida, quem morava num
-- bairro de fora só podia retirar.
--
-- Agora o cliente escolhe "Meu bairro não está na lista", escreve o bairro
-- e, se quiser, manda a localização do celular. O pedido chega com a taxa A
-- COMBINAR: a casa olha onde é (o mapa, o WhatsApp), diz a taxa e só então
-- aceita. O cliente vê a taxa e o total novo no acompanhamento, e o aviso de
-- "pedido confirmado" já sai com o total certo.
--
--   1. pedidos.taxa_a_combinar, pedidos.taxa_combinada_em, pedidos.localizacao;
--   2. cfg_pedidos(): 'foraDaLista' (ligado se não disser nada; a casa
--      desliga em Entrega e pagamento);
--   3. registrar_pedido() (o do 81): aceita o bairro fora da lista quando o
--      cliente marcou e a casa deixa; guarda a localização; Pix online não;
--   4. definir_taxa_pedido(): a equipe diz a taxa, antes de aceitar;
--   5. a trava: pedido com a taxa a combinar não sai de "recebido" (a não ser
--      cancelado) sem a taxa dita;
--   6. pedidos_da_loja(), meu_pedido(), o texto do WhatsApp e o aviso no
--      celular contam que a taxa está a combinar;
--   7. A LOCALIZAÇÃO EM TODA ENTREGA. "No pedido é bom sempre confirmar a
--      localização, em todos os pedidos, configurável no Meu negócio."
--      cfg_pedidos(): 'localizacao' = 'fora' (só no bairro fora da lista),
--      'pedir' (em toda entrega, o cliente pode pular; o padrão) ou 'exigir'
--      (o pedido de entrega do link só vai com ela). O entregador recebe a
--      localização no link dele (Google Maps e Waze vão direto ao ponto).
--
-- Pode rodar mais de uma vez.
-- ===========================================================================

-- ── 1) As colunas ───────────────────────────────────────────────────────────
alter table public.pedidos add column if not exists taxa_a_combinar boolean not null default false;
alter table public.pedidos add column if not exists taxa_combinada_em timestamptz;
alter table public.pedidos add column if not exists localizacao jsonb;

-- ── 2) A configuração (a do 84), com o bairro fora da lista ────────────────
create or replace function public.cfg_pedidos(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'aceitando', coalesce((p->>'aceitando')::boolean, true),
    'entrega',   coalesce((p->>'entrega')::boolean, true),
    'retirada',  coalesce((p->>'retirada')::boolean, true),
    'taxaPadrao', greatest(coalesce(case when p->>'taxaPadrao' ~ '^[0-9]+([.][0-9]+)?$'
                                         then (p->>'taxaPadrao')::numeric end, 0), 0),
    'taxas', coalesce((select jsonb_agg(jsonb_build_object(
                         'bairro', btrim(t->>'bairro'),
                         'taxa', greatest(coalesce(case when t->>'taxa' ~ '^[0-9]+([.][0-9]+)?$'
                                                        then (t->>'taxa')::numeric end, 0), 0)))
                         from jsonb_array_elements(case when jsonb_typeof(p->'taxas') = 'array'
                                                        then p->'taxas' else '[]'::jsonb end) t
                        where coalesce(btrim(t->>'bairro'), '') <> ''), '[]'::jsonb),
    'minimo', greatest(coalesce(case when p->>'minimo' ~ '^[0-9]+([.][0-9]+)?$'
                                     then (p->>'minimo')::numeric end, 0), 0),
    'tempo', nullif(left(btrim(coalesce(p->>'tempo', '')), 40), ''),
    'pagamentos', coalesce((select jsonb_agg(x) from jsonb_array_elements_text(
                              case when jsonb_typeof(p->'pagamentos') = 'array'
                                   then p->'pagamentos' else '[]'::jsonb end) x
                             where x in ('pix','dinheiro','debito','credito','cartao')),
                           '["pix","dinheiro","debito","credito"]'::jsonb),
    -- 81: oferecer "Pix online" no link (só vale com o Mercado Pago conectado).
    'pixOnline', coalesce(case when p->>'pixOnline' in ('true','false') then (p->>'pixOnline')::boolean end, false),
    /* 82: como o cardápio aparece no link — com as fotos (o de sempre) ou só
       a lista, como o cardápio impresso —, se cada item mostra o número, e se
       a fileira das categorias fica presa no alto enquanto se rola tudo. */
    'cardapio', jsonb_build_object(
       'estilo',  case when p->'cardapio'->>'estilo' = 'lista' then 'lista' else 'fotos' end,
       'numerar', coalesce(case when p->'cardapio'->>'numerar' in ('true','false')
                                then (p->'cardapio'->>'numerar')::boolean end, false),
       -- a fileira das categorias presa no alto, acompanhando a rolagem (ligada se não disser nada)
       'fixar',   coalesce(case when p->'cardapio'->>'fixar' in ('true','false')
                                then (p->'cardapio'->>'fixar')::boolean end, true)),
    /* 83: o tipo do estabelecimento que a cliente vê (Lanchonete, Pizzaria…).
       Só os da lista; o resto vira restaurante. Ver funcionamento.js. */
    'segmento', case when p->>'segmento' in ('restaurante','lanchonete','hamburgueria','pizzaria',
                        'acaiteria','pastelaria','padaria','cafeteria','doceria','sorveteria',
                        'marmitaria','espetaria','bar','adega','food_truck')
                     then p->>'segmento' else 'restaurante' end,
    /* 84: perguntar o aniversário no pedido do link (o cliente pode pular).
       Ligado se não disser nada. */
    'aniversario', coalesce(case when p->>'aniversario' in ('true','false')
                                 then (p->>'aniversario')::boolean end, true),
    /* 97: bairro fora da lista. Com a lista de bairros preenchida, o cliente
       de um bairro que não está nela pode pedir assim mesmo, com a taxa a
       combinar: a casa diz a taxa antes de aceitar. Ligado se não disser nada. */
    'foraDaLista', coalesce(case when p->>'foraDaLista' in ('true','false')
                                 then (p->>'foraDaLista')::boolean end, true),
    /* 97: a localização do cliente nos pedidos de entrega do link: 'fora'
       (só no bairro fora da lista), 'pedir' (em toda entrega, pode pular) ou
       'exigir' (toda entrega vai com ela). Em Meu negócio. Padrão: pedir. */
    'localizacao', case when p->>'localizacao' in ('fora', 'pedir', 'exigir')
                        then p->>'localizacao' else 'pedir' end,
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
    -- 75: quanto o motoboy ganha.
    'motoboy', jsonb_build_object(
       'modo',   case when p->'motoboy'->>'modo' = 'fixo' then 'fixo' else 'taxa' end,
       'valor',  least(greatest(coalesce(case when p->'motoboy'->>'valor' ~ '^[0-9]{1,4}([.][0-9]+)?$'
                                              then (p->'motoboy'->>'valor')::numeric end, 0), 0), 1000),
       'diaria', least(greatest(coalesce(case when p->'motoboy'->>'diaria' ~ '^[0-9]{1,4}([.][0-9]+)?$'
                                              then (p->'motoboy'->>'diaria')::numeric end, 0), 0), 5000)),
    'fidelidade', jsonb_build_object(
       'ligado',   coalesce((p->'fidelidade'->>'ligado')::boolean, false),
       'pedidos',  least(greatest(coalesce(case when p->'fidelidade'->>'pedidos' ~ '^[0-9]{1,2}$'
                                                then (p->'fidelidade'->>'pedidos')::int end, 10), 2), 50),
       'desconto', least(greatest(coalesce(case when p->'fidelidade'->>'desconto' ~ '^[0-9]{1,2}([.][0-9]+)?$'
                                                then (p->'fidelidade'->>'desconto')::numeric end, 10), 1), 50)))
  from (select case when jsonb_typeof(s.cfg->'pedidos') = 'object'
                    then s.cfg->'pedidos' else '{}'::jsonb end as p
          from public.saloes s where s.id = p_salao) x
$$;

-- ── 3) O núcleo do pedido (o do 81), com o bairro fora da lista ──────────────
create or replace function public.registrar_pedido(p_salao uuid, p_pedido jsonb, p_origem text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s          public.saloes;
  c          jsonb;
  v_nome     text;
  v_tel      text;
  v_modo     text;
  v_end      jsonb;
  v_bairro   text;
  v_taxa     numeric(10,2) := 0;
  v_pag      text;
  v_online   boolean := false;   -- 81: Pix online, pago antes de ir para a cozinha
  v_troco    numeric(10,2);
  v_obs      text;
  v_subtotal numeric(10,2) := 0;
  v_total    numeric(10,2);
  v_cliente  uuid;
  v_pedido   uuid;
  v_numero   bigint;
  v_token    uuid;
  v_ordem    smallint := 0;
  v_qtd      int;
  v_item     jsonb;
  v_calc     jsonb;
  v_linhas   jsonb := '[]'::jsonb;
  v_cod      text;
  v_cupom    jsonb;
  v_desc     numeric(10,2) := 0;
  pr         record;
  v_link     boolean := coalesce(p_origem, 'link') = 'link';
  v_mesa     text;
  v_fid      boolean := false;
  v_fcfg     jsonb;
  v_entreg   int;
  v_resg     int;
  v_combinar boolean := false;   -- 97: bairro fora da lista, taxa a combinar
  v_local    jsonb;              -- 97: a localização que o celular do cliente mandou
begin
  select * into s from public.saloes where id = p_salao and status = 'ativo';
  if s.id is null then
    raise exception 'Estabelecimento não encontrado.' using errcode = 'no_data_found';
  end if;
  if s.tipo <> 'restaurante' then
    raise exception 'Este estabelecimento não recebe pedidos pelo link.'
      using errcode = 'check_violation';
  end if;
  if not coalesce(public.recurso_bool(s.id, 'loja'), false) then
    raise exception 'Os pedidos pelo link não estão disponíveis para este estabelecimento agora.'
      using errcode = 'check_violation';
  end if;
  c := public.cfg_pedidos(s.id);
  if v_link and not (c->>'aceitando')::boolean then
    raise exception 'O % não está recebendo pedidos agora.', s.nome
      using errcode = 'check_violation';
  end if;
  if v_link and not public.aberto_agora(s.id) then
    raise exception 'O % está fechado agora. Os pedidos voltam quando abrir.', s.nome
      using errcode = 'check_violation';
  end if;

  v_nome := nullif(left(btrim(coalesce(p_pedido->>'nome', '')), 80), '');
  /* (78) O MESMO CELULAR É A MESMA PESSOA. Gravado sempre sem o 55 na frente,
     como a ficha da cliente (05) e o cupom (68). Antes, "(51) 99999-8888" e
     "+55 51 99999-8888" — o celular preenche sozinho no formato internacional
     — contavam como duas clientes: o cartão fidelidade recomeçava do zero. */
  v_tel  := public.telefone_nacional(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  -- No balcão o telefone é opcional (quem pede no caixa não precisa dar).
  -- Na mesa (71) o telefone é opcional: quem pede está ali, sentado.
  if ((v_link and coalesce(p_pedido->>'entrega', '') <> 'mesa') or v_tel is not null)
     and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');

  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada', 'mesa') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
  -- A mesa (71): o número vem do QR da mesa; no link, tem de existir.
  if v_modo = 'mesa' then
    v_mesa := nullif(left(btrim(coalesce(p_pedido->>'mesa', '')), 10), '');
    if v_link and (coalesce((c->>'mesas')::int, 0) = 0
                   or v_mesa !~ '^[0-9]{1,3}$' or v_mesa::int < 1 or v_mesa::int > (c->>'mesas')::int) then
      raise exception 'Esta mesa não recebe pedido pelo link. Chame o garçom.' using errcode = 'check_violation';
    end if;
    if v_mesa is null then
      raise exception 'Diga o número da mesa.' using errcode = 'check_violation';
    end if;
  end if;
  if v_link and v_modo <> 'mesa' and not (c->>v_modo)::boolean then
    raise exception '%', case v_modo when 'entrega' then 'Este estabelecimento não faz entrega — só retirada.'
                                     else 'Este estabelecimento não faz retirada — só entrega.' end
      using errcode = 'check_violation';
  end if;

  if v_modo = 'entrega' then
    v_end := case when jsonb_typeof(p_pedido->'endereco') = 'object' then p_pedido->'endereco' else '{}'::jsonb end;
    v_end := jsonb_build_object(
      'rua',         nullif(left(btrim(coalesce(v_end->>'rua', '')), 120), ''),
      'numero',      nullif(left(btrim(coalesce(v_end->>'numero', '')), 20), ''),
      'complemento', nullif(left(btrim(coalesce(v_end->>'complemento', '')), 80), ''),
      'bairro',      nullif(left(btrim(coalesce(v_end->>'bairro', '')), 80), ''),
      'referencia',  nullif(left(btrim(coalesce(v_end->>'referencia', '')), 120), ''));
    if v_end->>'rua' is null or v_end->>'numero' is null or v_end->>'bairro' is null then
      raise exception 'Para entregar, preencha a rua, o número e o bairro.'
        using errcode = 'check_violation';
    end if;
    v_bairro := v_end->>'bairro';
    if jsonb_array_length(c->'taxas') > 0 then
      select (t->>'taxa')::numeric, t->>'bairro' into v_taxa, v_bairro
        from jsonb_array_elements(c->'taxas') t
       where public.virar_slug(t->>'bairro') = public.virar_slug(v_end->>'bairro')
       limit 1;
      if not found then
        /* (97) BAIRRO FORA DA LISTA: o cliente disse que o bairro dele não
           está na lista, e a casa deixa pedir assim. A taxa fica a combinar
           (zero por enquanto) e o pedido não pode ser aceito sem ela. */
        if v_link and coalesce((c->>'foraDaLista')::boolean, true)
           and coalesce(p_pedido->>'foraDaLista', '') = 'true' then
          v_combinar := true;
        elsif v_link then
          raise exception 'O % não entrega no bairro %.', s.nome, v_end->>'bairro'
            using errcode = 'check_violation';
        end if;
        v_taxa := 0;
        v_bairro := v_end->>'bairro';
      end if;
      v_end := v_end || jsonb_build_object('bairro', v_bairro);
    else
      v_taxa := (c->>'taxaPadrao')::numeric;
    end if;
    /* (97) A localização do celular do cliente, se ele tocou em "Usar minha
       localização": latitude, longitude e a precisão em metros. Só números
       dentro do mapa; o resto é ignorado, sem derrubar o pedido. */
    if jsonb_typeof(p_pedido->'local') = 'object'
       and coalesce(p_pedido->'local'->>'lat', '') ~ '^-?[0-9]{1,2}([.][0-9]{1,12})?$'
       and coalesce(p_pedido->'local'->>'lng', '') ~ '^-?[0-9]{1,3}([.][0-9]{1,12})?$' then
      if abs((p_pedido->'local'->>'lat')::numeric) <= 90 and abs((p_pedido->'local'->>'lng')::numeric) <= 180 then
        v_local := jsonb_build_object(
          'lat', round((p_pedido->'local'->>'lat')::numeric, 6),
          'lng', round((p_pedido->'local'->>'lng')::numeric, 6),
          'precisao', case when coalesce(p_pedido->'local'->>'precisao', '') ~ '^[0-9]{1,7}([.][0-9]+)?$'
                           then least(round((p_pedido->'local'->>'precisao')::numeric), 100000) end);
      end if;
    end if;
    /* (97) A casa exige a localização em toda entrega do link (Meu negócio).
       O balcão não: quem digita o pedido é a equipe. */
    if v_link and v_local is null and c->>'localizacao' = 'exigir' then
      raise exception 'Para entregar, o % pede a sua localização. Toque em "Usar minha localização" e confirme de novo.', s.nome
        using errcode = 'check_violation';
    end if;
    -- No balcão a taxa pode ser combinada na hora, e vale a digitada.
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;

  v_pag := p_pedido->>'pagamento';
  /* (81) PIX ONLINE: só pelo link, fora da mesa, e só com o Mercado Pago do
     restaurante conectado e a opção ligada. Grava como 'pix' (o caixa e a
     venda já sabem lidar) e marca `pago_online`; o pedido nasce esperando o
     pagamento e só vai para a cozinha quando o Pix cair. */
  -- (97) Sem a taxa, não há total para cobrar no Pix online.
  if v_pag = 'pix_online' and v_combinar then
    raise exception 'Com a taxa de entrega a combinar, o Pix online não dá. Escolha pagar na entrega.'
      using errcode = 'check_violation';
  end if;
  if v_pag = 'pix_online' then
    if not v_link or v_modo = 'mesa' then
      raise exception 'O Pix online é só para pedidos pelo link.' using errcode = 'check_violation';
    end if;
    if not coalesce((c->>'pixOnline')::boolean, false)
       or not exists (select 1 from public.mp_contas m where m.salao_id = s.id) then
      raise exception 'Este restaurante não está recebendo Pix online agora. Escolha outra forma de pagamento.'
        using errcode = 'check_violation';
    end if;
    v_pag := 'pix'; v_online := true;
  end if;
  if v_pag is null or v_pag not in ('pix', 'dinheiro', 'debito', 'credito', 'cartao', 'na_mesa')
     or (v_pag = 'na_mesa' and v_modo <> 'mesa')
     or (v_link and not v_online and v_pag <> 'na_mesa' and not (c->'pagamentos') ? v_pag) then
    raise exception 'Escolha como vai pagar.' using errcode = 'check_violation';
  end if;
  v_obs := nullif(left(btrim(coalesce(p_pedido->>'observacao', '')), 300), '');

  if jsonb_typeof(p_pedido->'itens') <> 'array' or jsonb_array_length(p_pedido->'itens') = 0 then
    raise exception 'O pedido está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_pedido->'itens') > 50 then
    raise exception 'Itens demais num pedido só.' using errcode = 'check_violation';
  end if;

  if v_link and v_tel <> '' and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.telefone = v_tel and p.status in ('recebido', 'aguardando_pagamento')) >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;

  -- O preço de cada item sai do cadastro — agora com as opções (67).
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    -- (79) O preço que vale HOJE: o da promoção, se houver uma no prazo.
    select pr2.id, pr2.nome,
           public.preco_vigente(pr2.preco, pr2.preco_promo, pr2.promo_ate, s.fuso) as preco,
           pr2.preco_visivel into pr
      from public.produtos pr2
     where pr2.id::text = coalesce(v_item->>'produto', '') and pr2.salao_id = s.id
       and pr2.ativo and (pr2.venda_online or not v_link);
    if pr.id is null then
      raise exception 'Um dos itens saiu do cardápio. Confira o pedido.'
        using errcode = 'check_violation';
    end if;
    if v_link and not pr.preco_visivel then
      raise exception 'O item % está sem preço no cardápio e não pode ser pedido pelo link.', pr.nome
        using errcode = 'check_violation';
    end if;
    begin
      v_calc := public.preco_com_opcoes(pr.id, pr.preco, v_item->'opcoes');
    exception when check_violation then
      raise exception '%: %', pr.nome, sqlerrm using errcode = 'check_violation';
    end;
    v_subtotal := v_subtotal + (v_calc->>'preco')::numeric * v_qtd;
    v_linhas := v_linhas || jsonb_build_object(
      'produto', pr.id,
      'nome', left(pr.nome || coalesce(' — ' || nullif(v_calc->>'texto', ''), ''), 400),
      'preco', (v_calc->>'preco')::numeric, 'quantidade', v_qtd,
      'opcoes', case when jsonb_array_length(v_calc->'opcoes') > 0 then v_calc->'opcoes' end,
      'observacao', nullif(left(btrim(coalesce(v_item->>'observacao', '')), 160), ''));
  end loop;

  if v_link and v_modo <> 'mesa' and v_subtotal < (c->>'minimo')::numeric then
    raise exception 'O pedido mínimo é de %.', public.reais((c->>'minimo')::numeric)
      using errcode = 'check_violation';
  end if;
  /* O cupom (68): sobre o subtotal dos itens, nunca sobre a entrega. O
     mínimo do pedido é conferido ANTES do desconto, como em todo delivery. */
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
  /* A FIDELIDADE (71): a cada N pedidos entregues para o mesmo WhatsApp, o
     próximo sai com o desconto — sozinho, sem código. Não soma com cupom:
     quem digitou um cupom fica com ele, e a fidelidade espera o próximo. */
  v_fcfg := c->'fidelidade';
  if v_cupom is null and v_tel <> '' and coalesce((v_fcfg->>'ligado')::boolean, false) then
    select count(*) filter (where p.status = 'entregue'),
           count(*) filter (where p.cupom_codigo = 'FIDELIDADE' and p.status <> 'cancelado')
      into v_entreg, v_resg
      from public.pedidos p where p.salao_id = s.id and p.telefone = v_tel;
    if v_entreg / greatest((v_fcfg->>'pedidos')::int, 1) > v_resg then
      v_desc := round(v_subtotal * (v_fcfg->>'desconto')::numeric / 100, 2);
      v_fid := true;
    end if;
  end if;
  v_total := v_subtotal - v_desc + v_taxa;

  if v_pag = 'dinheiro' and coalesce(p_pedido->>'troco', '') <> '' then
    if not (p_pedido->>'troco') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
      raise exception 'Confira o valor do troco.' using errcode = 'check_violation';
    end if;
    v_troco := replace(p_pedido->>'troco', ',', '.')::numeric;
    if v_troco < v_total then
      raise exception 'O troco precisa ser para um valor maior que o total (%).', public.reais(v_total)
        using errcode = 'check_violation';
    end if;
  end if;

  if v_tel <> '' then
    begin
      v_cliente := public.ficha_do_cliente(s.id, v_nome, v_tel);
    exception when others then
      v_cliente := null;
    end;
  end if;

  v_numero := public.proximo_numero(s.id, 'pedido');
  insert into public.pedidos
    (salao_id, numero, cliente_id, nome, telefone, tipo_entrega, endereco, bairro,
     subtotal, taxa_entrega, total, pagamento, troco_para, observacao, cupom_codigo, desconto,
     origem, status, aceito_em, mesa, pago_online, pix_expira_em, taxa_a_combinar, localizacao)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' when v_fid then 'FIDELIDADE' end, v_desc,
          coalesce(p_origem, 'link'),
          case when v_online then 'aguardando_pagamento' when v_link then 'recebido' else 'em_preparo' end,
          case when v_link then null else now() end,
          case when v_modo = 'mesa' then v_mesa end,
          v_online, case when v_online then now() + interval '30 minutes' end,
          v_combinar, case when v_modo = 'entrega' then v_local end)
  returning id, token into v_pedido, v_token;

  if v_cupom is not null then
    insert into public.cupom_usos (cupom_id, salao_id, origem, telefone, desconto, pedido_id)
         values ((v_cupom->>'cupom_id')::uuid, s.id, 'produtos',
                 nullif(public.telefone_nacional(nullif(v_tel, '')), ''), v_desc, v_pedido);
  end if;

  for v_item in select value from jsonb_array_elements(v_linhas) loop
    v_ordem := v_ordem + 1;
    insert into public.pedido_itens (pedido_id, produto_id, nome, preco, quantidade, observacao, ordem, opcoes)
    values (v_pedido, (v_item->>'produto')::uuid, v_item->>'nome', (v_item->>'preco')::numeric,
            (v_item->>'quantidade')::int, v_item->>'observacao', v_ordem,
            case when jsonb_typeof(v_item->'opcoes') = 'array' then v_item->'opcoes' end);
  end loop;

  -- (81) O Pix online só avisa o restaurante quando o pagamento cai (pix_confirmar).
  if v_link and not v_online and (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;

  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'fidelidade', v_fid,
                            'pixOnline', v_online,
                            'taxaACombinar', v_combinar,
                            'status', case when v_online then 'aguardando_pagamento'
                                           when v_link then 'recebido' else 'em_preparo' end);
end $$;

-- ── 4) A casa diz a taxa ────────────────────────────────────────────────────
/* Qualquer um da equipe que aceita pedido (é quem está com o pedido na mão).
   Só no pedido que nasceu com a taxa a combinar e ainda não foi aceito: dá
   para corrigir enquanto não aceitou. O total é refeito no banco. Se o troco
   que o cliente pediu ficou menor que o total novo, a resposta avisa. */
create or replace function public.definir_taxa_pedido(p_pedido uuid, p_taxa numeric)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v       public.pedidos;
  v_taxa  numeric(10,2);
  v_total numeric(10,2);
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  if not v.taxa_a_combinar then
    raise exception 'Este pedido já tem a taxa do bairro.' using errcode = 'check_violation';
  end if;
  if v.status <> 'recebido' then
    raise exception 'A taxa é combinada antes de aceitar o pedido.' using errcode = 'check_violation';
  end if;
  if p_taxa is null or p_taxa < 0 or p_taxa > 999 then
    raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
  end if;
  v_taxa  := round(p_taxa, 2);
  v_total := coalesce(v.subtotal, 0) - coalesce(v.desconto, 0) + v_taxa;
  update public.pedidos
     set taxa_entrega = v_taxa, total = v_total, taxa_combinada_em = now()
   where id = v.id;
  return jsonb_build_object('ok', true, 'taxa', v_taxa, 'total', v_total,
    'trocoBaixo', v.troco_para is not null and v.troco_para < v_total);
end $$;
revoke all on function public.definir_taxa_pedido(uuid, numeric) from public, anon;
grant execute on function public.definir_taxa_pedido(uuid, numeric) to authenticated;

-- ── 4b) O entregador vê onde o cliente está ────────────────────────────────
/* O mesmo do 75, com a localização que o cliente mandou: no link do
   entregador, o Google Maps e o Waze abrem no ponto, e não na busca pelo
   endereço escrito (que erra rua de nome repetido e bairro novo). */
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

-- ── 5) A trava: sem a taxa, não aceita ──────────────────────────────────────
/* Vale para qualquer caminho que mude o status (a tela de sempre, o Quadro,
   a Simples, um script): o pedido de taxa a combinar só sai de "recebido"
   para "cancelado" enquanto a taxa não foi dita. */
create or replace function public.tg_taxa_antes_de_aceitar()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.taxa_a_combinar and new.taxa_combinada_em is null
     and old.status = 'recebido' and new.status not in ('recebido', 'cancelado') then
    raise exception 'Antes de aceitar, diga a taxa de entrega deste pedido (o bairro não está na lista).'
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
drop trigger if exists tg_taxa_antes_de_aceitar on public.pedidos;
create trigger tg_taxa_antes_de_aceitar
  before update of status on public.pedidos
  for each row execute function public.tg_taxa_antes_de_aceitar();

-- ── 6) O que o painel, o cliente e os avisos leem ───────────────────────────
create or replace function public.pecas_pedido(p_pedido uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'nome',    split_part(btrim(p.nome), ' ', 1),
    'empresa', s.nome,
    'numero',  p.numero::text,
    'total',   public.reais(p.total)
               || case when p.taxa_a_combinar and p.taxa_combinada_em is null
                       then ' + taxa de entrega a combinar' else '' end,
    'tempo',   coalesce(public.cfg_pedidos(p.salao_id)->>'tempo', 'em breve'),
    'modo',    case when p.tipo_entrega = 'entrega'
                    then 'entrega' || coalesce(' no bairro ' || nullif(btrim(p.bairro), ''), '')
                    when p.tipo_entrega = 'mesa' then 'na mesa ' || coalesce(p.mesa, '')
                    else 'retirada no balcão' end,
    'motivo',  coalesce(nullif(btrim(p.motivo), ''), 'não informado'),
    'itens',   (select count(*) from public.pedido_itens i where i.pedido_id = p.id))
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.id = p_pedido
$$;

create or replace function public.tg_push_pedido()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  -- Quem lançou foi a própria equipe (garçom na mesa, telefone, balcão):
  -- não há o que avisar a ela mesma.
  if coalesce(new.origem, 'link') <> 'link' then return null; end if;
  -- (81) O Pix online toca quando o pagamento cai: na troca de
  -- 'aguardando_pagamento' para 'recebido', e não ao nascer.
  if new.status = 'aguardando_pagamento' then return null; end if;
  if tg_op = 'UPDATE' and not (old.status = 'aguardando_pagamento' and new.status = 'recebido') then
    return null;
  end if;
  perform public.push_avisar(new.salao_id, public.push_quem_cuida(new.salao_id),
    'Pedido novo',
    coalesce(nullif(btrim(coalesce(new.nome, '')), ''), 'Cliente')
      || ' · R$ ' || replace(to_char(coalesce(new.total, 0), 'FM999990.00'), '.', ',')
      || case new.tipo_entrega when 'entrega' then ' · entrega'
                                 || case when new.taxa_a_combinar then ', taxa a combinar' else '' end
                               when 'mesa' then ' · mesa ' || coalesce(new.mesa, '')
                               else ' · retirada' end,
    './app.html#pedidos',
    'pedido:' || new.id);
  return null;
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
             -- 97: bairro fora da lista. A combinar até a casa dizer a taxa; e onde o cliente está.
             'taxaACombinar', p.taxa_a_combinar and p.taxa_combinada_em is null,
             'taxaCombinada', p.taxa_a_combinar and p.taxa_combinada_em is not null,
             'local', p.localizacao,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             -- 93: quem cancelou, quem autorizou (a senha de quem) e em que etapa.
             'canceladoPorNome', (select nullif(btrim(x.nome), '') from public.perfis x where x.id = p.cancelado_perfil),
             'autorizadoPorNome', case when p.cancelado_autorizou is distinct from p.cancelado_perfil
               then (select nullif(btrim(x.nome), '') from public.perfis x where x.id = p.cancelado_autorizou) end,
             'canceladoEtapa', p.cancelado_etapa,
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
    -- 97: a taxa do bairro fora da lista, a combinar até a casa dizer o valor.
    'taxaACombinar', p.taxa_a_combinar and p.taxa_combinada_em is null,
    'taxaCombinada', p.taxa_a_combinar and p.taxa_combinada_em is not null,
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

revoke all on function public.cfg_pedidos(uuid) from public, anon, authenticated;
revoke all on function public.registrar_pedido(uuid, jsonb, text) from public, anon, authenticated;
revoke all on function public.pecas_pedido(uuid) from public, anon, authenticated;
revoke all on function public.pedidos_da_loja(uuid, int) from public, anon;
grant execute on function public.pedidos_da_loja(uuid, int) to authenticated;
revoke all on function public.meu_pedido(uuid) from public;
grant execute on function public.meu_pedido(uuid) to anon, authenticated;
