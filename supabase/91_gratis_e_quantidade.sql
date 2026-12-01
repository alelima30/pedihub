-- ===========================================================================
-- 91_gratis_e_quantidade.sql — "4 grátis; passou, cobra" e "2x leite em pó"
--
-- O dono da Paivas, depois do 90: "Explica o que o cliente tem direito. Ao
-- invés de selecionar aparecer 1, porque o cliente pode pedir duas vezes o
-- leite em pó, seria em dobro e aí conta duas vezes. E colocar valor em cada
-- um que não tem valor: caso atinja os 4 itens do 300 ml, aí sim cobra a mais
-- — nos que não têm valor, colocar 2 reais."
--
-- O 90 contava só as opções de R$ 0 e TRAVAVA a quinta. Agora:
--   · cada GRUPO pode deixar REPETIR a mesma opção (`repetir`): o link mostra
--     − 2 + no lugar da caixinha, e "2x Leite em pó" conta 2 nos grátis e 2
--     no máximo do grupo. Só nos grupos que somam (meio a meio não repete);
--   · nos grupos que entram na conta (`conta_gratis`), conta TUDO o que for
--     escolhido, com preço ou sem. As N primeiras unidades saem de graça; da
--     N+1ª em diante, cada uma cobra o preço da opção. Quem tem preço vira
--     "grátis até N, depois R$ 2,00";
--   · opção de R$ 0 nunca passa do limite (não há o que cobrar): essa continua
--     travando, como no 90;
--   · havendo preços diferentes entre os que contam, os grátis são os mais
--     caros (a conta a favor do cliente, e a mesma no link e no banco).
--
-- ⚠ Com isso, um grupo PAGO marcado como "entra na conta" passa a ter as suas
-- opções grátis dentro do limite. O "Premium" do açaí precisa ficar desmarcado,
-- e o painel cria todo grupo novo desmarcado.
--
-- Pode rodar mais de uma vez.
-- ===========================================================================
alter table public.produto_grupos add column if not exists repetir boolean not null default false;

create or replace function public.grupos_do_produto(p_produto uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', g.id, 'nome', g.nome, 'min', g.min, 'max', g.max, 'regra', g.regra,
           'contaGratis', g.conta_gratis,
           -- 91: a mesma opção mais de uma vez ("2x Leite em pó").
           'repetir', g.repetir,
           'gratisTotal', (select pr.gratis_total from public.produtos pr where pr.id = p_produto),
           'opcoes', coalesce((select jsonb_agg(jsonb_build_object(
                         'id', o.id, 'nome', o.nome, 'preco', o.preco, 'ativo', o.ativo)
                         order by o.ordem, o.nome)
                       from public.produto_opcoes o where o.grupo_id = g.id), '[]'::jsonb))
         order by g.ordem, g.nome), '[]'::jsonb)
    from public.produto_grupos g
   where g.produto_id = p_produto
$$;

create or replace function public.salvar_opcoes_do_produto(p_produto uuid, p_grupos jsonb,
                                                            p_gratis_total int default -1)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_salao uuid; g jsonb; o jsonb; v_grupo uuid; v_og smallint := 0; v_oo smallint;
  v_min int; v_max int; v_nome text; v_regra text;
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
    v_regra := case when g->>'regra' in ('soma', 'maior', 'media') then g->>'regra' else 'soma' end;
    /* Repetindo, o mínimo pode ser atingido com uma opção só ("2x"); sem
       repetir, o grupo não pode pedir mais escolhas do que tem opções. */
    if v_min > jsonb_array_length(g->'opcoes')
       and not (coalesce((g->>'repetir')::boolean, false) and v_regra = 'soma') then
      raise exception 'O grupo "%" pede mais escolhas do que tem opções.', v_nome using errcode = 'check_violation';
    end if;
    insert into public.produto_grupos (id, salao_id, produto_id, nome, min, max, regra, ordem,
                                       conta_gratis, repetir)
    values (coalesce(nullif(g->>'id', '')::uuid, gen_random_uuid()), v_salao, p_produto, v_nome,
            v_min, v_max, v_regra, v_og,
            coalesce((g->>'contaGratis')::boolean, true),
            -- Repetir só faz sentido em grupo que soma e deixa mais de uma.
            coalesce((g->>'repetir')::boolean, false) and v_regra = 'soma' and v_max > 1)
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

/* As opções escolhidas de um item, cada uma com QUANTAS vezes vale: no grupo
   que repete, as vezes que veio na lista; nos outros, uma (a lista repetida
   num grupo que não repete vale uma vez só, como sempre valeu). */
create or replace function public.opcoes_escolhidas(p_produto uuid, p_todos uuid[])
returns table (id uuid, grupo_id uuid, nome text, preco numeric, ordem smallint, qtd int)
language sql stable set search_path = public as $$
  select o.id, o.grupo_id, o.nome, o.preco, o.ordem,
         case when gg.repetir then count(*)::int else 1 end
    from unnest(p_todos) t(id)
    join public.produto_opcoes o on o.id = t.id
    join public.produto_grupos gg on gg.id = o.grupo_id
   where gg.produto_id = p_produto
   group by o.id, o.grupo_id, o.nome, o.preco, o.ordem, gg.repetir
$$;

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
    v_lista := v_lista || jsonb_build_object('grupo', g.nome, 'opcoes', to_jsonb(v_sel.lista));
  end loop;

  return jsonb_build_object('preco', round(v_preco - v_desconto, 2),
                            'texto', array_to_string(v_partes, ' · '),
                            'opcoes', v_lista);
end $$;

revoke all on function public.grupos_do_produto(uuid) from public, anon, authenticated;
revoke all on function public.salvar_opcoes_do_produto(uuid, jsonb, int) from public, anon;
grant execute on function public.salvar_opcoes_do_produto(uuid, jsonb, int) to authenticated;
revoke all on function public.opcoes_escolhidas(uuid, uuid[]) from public, anon, authenticated;
revoke all on function public.preco_com_opcoes(uuid, numeric, jsonb) from public, anon, authenticated;
