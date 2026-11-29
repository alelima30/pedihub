-- ===========================================================================
-- 90_gratis_no_total.sql — "4 itens grátis no total", somando os grupos
--
-- "No açaí, o dono da Paivas falou que são 4 itens grátis no total, mas temos
-- as caldas e a banana, que não pagam nada — e o sistema está pegando a lista
-- dos 4 itens, a calda e a banana." Cada grupo tinha o seu limite: até 4 da
-- lista grátis, mais 1 calda, mais a banana (R$ 0, no grupo das frutas) — 6
-- itens sem pagar. Não havia como dizer "4 no total".
--
-- Agora:
--   · o ITEM ganha `gratis_total`: até quantas opções de R$ 0 o cliente leva,
--     somando os grupos (vazio = sem limite, como sempre foi);
--   · cada GRUPO ganha `conta_gratis` (ligado por padrão): se as opções de
--     R$ 0 dele entram nessa conta. "Ponto da carne" ou "Retirar cebola" são
--     de R$ 0 e não são brinde — é só desligar o grupo;
--   · a opção PAGA nunca entra na conta (o kiwi de R$ 6 no grupo das frutas
--     continua sendo pago, e não gasta grátis);
--   · o banco confere no pedido (`preco_com_opcoes`, que o link, o balcão, o
--     garçom e a mesa já usam); a tela mostra "Grátis: 3 de 4" e trava o 5º.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================
alter table public.produtos add column if not exists gratis_total smallint;
do $c$ begin
  if not exists (select 1 from pg_constraint where conname = 'produtos_gratis_total_check') then
    alter table public.produtos add constraint produtos_gratis_total_check
      check (gratis_total is null or gratis_total between 1 and 50);
  end if;
end $c$;
alter table public.produto_grupos add column if not exists conta_gratis boolean not null default true;

create or replace function public.grupos_do_produto(p_produto uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', g.id, 'nome', g.nome, 'min', g.min, 'max', g.max, 'regra', g.regra,
           -- 90: o grupo entra na conta dos grátis do item, e o limite do item
           -- (repetido em cada grupo: a lista de grupos é o que o link e o painel leem).
           'contaGratis', g.conta_gratis,
           'gratisTotal', (select pr.gratis_total from public.produtos pr where pr.id = p_produto),
           'opcoes', coalesce((select jsonb_agg(jsonb_build_object(
                         'id', o.id, 'nome', o.nome, 'preco', o.preco, 'ativo', o.ativo)
                         order by o.ordem, o.nome)
                       from public.produto_opcoes o where o.grupo_id = g.id), '[]'::jsonb))
         order by g.ordem, g.nome), '[]'::jsonb)
    from public.produto_grupos g
   where g.produto_id = p_produto
$$;

drop function if exists public.salvar_opcoes_do_produto(uuid, jsonb);
create or replace function public.salvar_opcoes_do_produto(p_produto uuid, p_grupos jsonb,
                                                            p_gratis_total int default -1)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_salao uuid; g jsonb; o jsonb; v_grupo uuid; v_og smallint := 0; v_oo smallint;
  v_min int; v_max int; v_nome text;
begin
  select salao_id into v_salao from public.produtos where id = p_produto;
  if v_salao is null or not public.e_gestor(v_salao) then
    raise exception 'Só a gestão muda o cardápio.' using errcode = 'insufficient_privilege';
  end if;
  if p_grupos is null or jsonb_typeof(p_grupos) <> 'array' then
    raise exception 'Os complementos vieram num formato que não entendo.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_grupos) > 15 then
    raise exception 'No máximo 15 grupos de complementos por item.' using errcode = 'check_violation';
  end if;

  delete from public.produto_grupos where produto_id = p_produto;
  for g in select value from jsonb_array_elements(p_grupos) loop
    v_og := v_og + 1;
    v_nome := nullif(left(btrim(coalesce(g->>'nome', '')), 60), '');
    if v_nome is null then
      raise exception 'Dê um nome a cada grupo (por exemplo: Tamanho, Borda, Adicionais).'
        using errcode = 'check_violation';
    end if;
    if jsonb_typeof(g->'opcoes') <> 'array' or jsonb_array_length(g->'opcoes') = 0 then
      raise exception 'O grupo "%" está sem opções.', v_nome using errcode = 'check_violation';
    end if;
    if jsonb_array_length(g->'opcoes') > 60 then
      raise exception 'O grupo "%" tem opções demais (máximo 60).', v_nome using errcode = 'check_violation';
    end if;
    v_min := coalesce(nullif(g->>'min', '')::int, 0);
    v_max := coalesce(nullif(g->>'max', '')::int, 1);
    if v_min < 0 or v_max < 1 or v_min > v_max or v_max > 20 then
      raise exception 'No grupo "%", confira o mínimo e o máximo.', v_nome using errcode = 'check_violation';
    end if;
    if v_min > jsonb_array_length(g->'opcoes') then
      raise exception 'O grupo "%" pede mais escolhas do que tem opções.', v_nome using errcode = 'check_violation';
    end if;
    insert into public.produto_grupos (id, salao_id, produto_id, nome, min, max, regra, ordem, conta_gratis)
    values (coalesce(nullif(g->>'id', '')::uuid, gen_random_uuid()), v_salao, p_produto, v_nome,
            v_min, v_max,
            case when g->>'regra' in ('soma', 'maior', 'media') then g->>'regra' else 'soma' end,
            v_og, coalesce((g->>'contaGratis')::boolean, true))
    returning id into v_grupo;
    v_oo := 0;
    for o in select value from jsonb_array_elements(g->'opcoes') loop
      v_oo := v_oo + 1;
      if nullif(btrim(coalesce(o->>'nome', '')), '') is null then
        raise exception 'No grupo "%", uma opção está sem nome.', v_nome using errcode = 'check_violation';
      end if;
      if coalesce(o->>'preco', '0') !~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'No grupo "%", confira o preço de "%".', v_nome, o->>'nome'
          using errcode = 'check_violation';
      end if;
      insert into public.produto_opcoes (id, grupo_id, salao_id, nome, preco, ativo, ordem)
      values (coalesce(nullif(o->>'id', '')::uuid, gen_random_uuid()), v_grupo, v_salao,
              left(btrim(o->>'nome'), 60),
              replace(coalesce(nullif(o->>'preco', ''), '0'), ',', '.')::numeric,
              coalesce((o->>'ativo')::boolean, true), v_oo);
    end loop;
  end loop;
  /* 90: o limite de grátis do item. -1 (o padrão) = não mexer: um painel
     antigo, que ainda não manda este campo, não apaga o limite de ninguém.
     Vazio ou 0 = sem limite. */
  if p_gratis_total is distinct from -1 then
    if p_gratis_total is not null and p_gratis_total <> 0
       and (p_gratis_total < 1 or p_gratis_total > 50) then
      raise exception 'O limite de itens grátis vai de 1 a 50 (ou vazio, sem limite).'
        using errcode = 'check_violation';
    end if;
    update public.produtos set gratis_total = nullif(p_gratis_total, 0) where id = p_produto;
  end if;
  return public.grupos_do_produto(p_produto);
end $$;

create or replace function public.preco_com_opcoes(p_produto uuid, p_base numeric, p_opcoes jsonb)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  g       record;
  v_ids   uuid[];
  v_sel   record;
  v_preco numeric := coalesce(p_base, 0);
  v_partes text[] := '{}';
  v_lista jsonb := '[]'::jsonb;
  v_txt   text;
  v_frac  text;
  v_total int;
  v_gratis int;
begin
  if p_opcoes is not null and jsonb_typeof(p_opcoes) <> 'array' then
    raise exception 'As opções do item vieram num formato que não entendo.' using errcode = 'check_violation';
  end if;
  begin
    select coalesce(array_agg(distinct x::uuid), '{}') into v_ids
      from jsonb_array_elements_text(coalesce(p_opcoes, '[]'::jsonb)) x;
  exception when others then
    raise exception 'Uma das opções do item não existe mais. Confira o pedido.' using errcode = 'check_violation';
  end;

  -- Toda opção escolhida tem de ser deste item e estar ligada.
  if exists (select 1 from unnest(v_ids) i
              where not exists (select 1 from public.produto_opcoes o
                                  join public.produto_grupos gg on gg.id = o.grupo_id
                                 where o.id = i and gg.produto_id = p_produto and o.ativo)) then
    raise exception 'Uma das opções escolhidas não está mais disponível. Confira o pedido.'
      using errcode = 'check_violation';
  end if;

  /* 90: "4 itens grátis no total". Conta as opções de R$ 0 escolhidas nos
     grupos que entram na conta (a calda, a banana, os adicionais grátis…). */
  select gratis_total into v_total from public.produtos where id = p_produto;
  if v_total is not null then
    select count(*) into v_gratis
      from public.produto_opcoes o join public.produto_grupos gg on gg.id = o.grupo_id
     where o.id = any(v_ids) and gg.produto_id = p_produto and gg.conta_gratis and o.preco = 0;
    if v_gratis > v_total then
      raise exception 'Neste item são até % itens grátis no total, e foram escolhidos %. Tire %.',
        v_total, v_gratis, v_gratis - v_total
        using errcode = 'check_violation';
    end if;
  end if;

  for g in select * from public.produto_grupos where produto_id = p_produto order by ordem, nome loop
    select count(*) as n, coalesce(sum(o.preco), 0) as soma, coalesce(max(o.preco), 0) as maior,
           coalesce(avg(o.preco), 0) as media,
           string_agg(o.nome, ', ' order by o.ordem, o.nome) as nomes,
           array_agg(o.nome order by o.ordem, o.nome) as lista
      into v_sel
      from public.produto_opcoes o where o.grupo_id = g.id and o.id = any(v_ids);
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
    if g.regra <> 'soma' and v_sel.n > 1 then
      v_frac := case v_sel.n when 2 then '½' when 3 then '⅓' when 4 then '¼' else '1/' || v_sel.n end;
      select string_agg(v_frac || ' ' || n, ', ') into v_txt from unnest(v_sel.lista) n;
    else
      v_txt := v_sel.nomes;
    end if;
    v_partes := v_partes || (g.nome || ': ' || v_txt);
    v_lista := v_lista || jsonb_build_object('grupo', g.nome, 'opcoes', to_jsonb(v_sel.lista));
  end loop;

  return jsonb_build_object('preco', round(v_preco, 2),
                            'texto', array_to_string(v_partes, ' · '),
                            'opcoes', v_lista);
end $$;

-- A assinatura do salvar ganhou o limite (com padrão): sai a de dois argumentos.
revoke all on function public.grupos_do_produto(uuid) from public, anon, authenticated;
revoke all on function public.salvar_opcoes_do_produto(uuid, jsonb, int) from public, anon;
grant execute on function public.salvar_opcoes_do_produto(uuid, jsonb, int) to authenticated;
revoke all on function public.preco_com_opcoes(uuid, numeric, jsonb) from public, anon, authenticated;
