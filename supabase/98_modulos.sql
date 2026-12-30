create or replace function public.tem_acesso(p_salao uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(is_super() or papel_no_salao(p_salao) is not null, false)
$$;

create or replace function public.e_equipe(p_salao uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(is_super()
      or papel_no_salao(p_salao) in ('dono','admin','recepcao','profissional'), false)
$$;

create or replace function public.e_gestor(p_salao uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(is_super() or papel_no_salao(p_salao) in ('dono','admin'), false)
$$;

create or replace function public.ve_agenda_toda(p_salao uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(is_super() or papel_no_salao(p_salao) in ('dono','admin','recepcao'), false)
$$;

create or replace function public.comanda_numera()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.numero is null then
    new.numero := public.proximo_numero(new.salao_id, 'comanda');
  end if;
  return new;
end $$;

revoke all on function public.proximo_numero(uuid, text)
  from public, anon, authenticated;

create or replace function public.vitrine(p_slug text)
returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'salao', jsonb_build_object(
      'id', s.id, 'slug', s.slug, 'nome', s.nome, 'tipo', s.tipo,
      'logo', s.logo, 'capa', s.capa,
      'telefone', s.telefone, 'whatsapp', s.whatsapp,
      'endereco', s.endereco, 'fuso', s.fuso,
      'diasLiberados', public.dias_liberados(s.id),
      'cor',  s.cfg->>'cor',
      'tema', s.cfg->>'tema',
      'precoNaCapa', lower(btrim(coalesce(s.cfg->>'precoNaCapa', 'false')))
                       in ('true', 't', '1', 'yes', 'sim'),
      'fundo', s.cfg->>'fundo',
      'brilho', lower(btrim(coalesce(s.cfg->>'brilho', 'true')))
                  not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'letra', s.cfg->>'letra',
      'slideDe', s.cfg->>'slideDe',
      'galeria', coalesce(s.cfg->'galeria', '[]'::jsonb),
      'capaFoco', case when s.cfg->>'capaFoco' ~ '^[0-9]+$'
                       then (s.cfg->>'capaFoco')::int end,
      'veu', case when s.cfg->>'veu' ~ '^[0-9]+$'
                  then (s.cfg->>'veu')::int end,
      'cartoes', s.cfg->>'cartoes',
      'enderecoEstilo', s.cfg->>'enderecoEstilo',
      'moldura', coalesce(s.cfg->>'moldura', 'reta'),
      'cores',     coalesce(s.cfg->'cores', '{}'::jsonb),
      'modo',      coalesce(s.cfg->>'modo', 'atual'),
      'logoForma', coalesce(s.cfg->>'logoForma', 'circular'),
      'logoBorda', coalesce(s.cfg->>'logoBorda', 'media'),
      'slideForma', coalesce(s.cfg->>'slideForma', 'panoramico'),
      'fitaMetal',  coalesce(s.cfg->>'fitaMetal', 'media'),
      'fitaBrilho', lower(btrim(coalesce(s.cfg->>'fitaBrilho', 'true')))
                      not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'fitaTempo',  coalesce(s.cfg->>'fitaTempo', 'media'),
      'fitaCor',    s.cfg->>'fitaCor',
      'fitaBorda',  coalesce(s.cfg->>'fitaBorda', 'reta'),
      'fundoTipo', coalesce(s.cfg->>'fundoTipo', 'cor'),
      'gradiente', s.cfg->>'gradiente',
      'capaForma', case when s.cfg->>'capaForma' = 'reta' then 'reta' end,
      'atalhos', case when jsonb_typeof(s.cfg->'atalhos') = 'object'
                      then s.cfg->'atalhos' end,
      'rodape', case when jsonb_typeof(s.cfg->'rodape') = 'object'
                     then s.cfg->'rodape' end,
      'botaoProdutos', case when s.cfg->>'botaoProdutos' = 'metal' then 'metal' end,
      'pularComQuem', lower(btrim(coalesce(s.cfg->>'pularComQuem', 'false')))
                        in ('true', 't', '1', 'yes', 'sim'),
      'intro', case when jsonb_typeof(s.cfg->'intro') = 'object'
                    then s.cfg->'intro' end
    ),
    'servicos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', v.id, 'nome', v.nome, 'categoria', v.categoria,
               'descricao', v.descricao, 'duracaoMin', v.duracao_min,
               'preco', v.preco, 'foto', v.foto)
             order by v.categoria nulls last, v.nome)
        from public.servicos v
       where v.salao_id = s.id and v.ativo and v.aceita_online), '[]'::jsonb),
    'profissionais', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'nome', coalesce(p.apelido, p.nome),
               'foto', p.foto,
               'servicos', (select coalesce(jsonb_agg(sp.servico_id), '[]'::jsonb)
                              from public.servicos_profissionais sp
                             where sp.profissional_id = p.id))
             order by p.criado_em, p.id)
        from public.profissionais p
       where p.salao_id = s.id and p.ativo and p.aceita_online
         and public.profissional_na_cota(p.id)), '[]'::jsonb)
  )
  from public.saloes s
  where s.slug = p_slug and s.status = 'ativo'
$$;
revoke all on public.saloes_publicos        from anon, authenticated;
revoke all on public.servicos_publicos      from anon, authenticated;
revoke all on public.profissionais_publicos from anon, authenticated;
revoke all on function public.vitrine(text) from public;
grant execute on function public.vitrine(text) to anon, authenticated;

alter table public.clientes
  add column if not exists aceita_marketing boolean not null default true;
alter table public.clientes
  add column if not exists marketing_saiu_em timestamptz;
create table if not exists public.campanhas (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  nome          text not null check (length(btrim(nome)) between 2 and 120),
  tipo          text not null default 'promocao'
                check (tipo in ('promocao','lembrete','confirmacao','aniversario',
                                'ausente','retorno','aviso','personalizada')),
  corpo         text,
  template_nome text,
  template_idioma text not null default 'pt_BR',
  status        text not null default 'rascunho'
                check (status in ('rascunho','agendada','processando','concluida',
                                  'cancelada','concluida_com_falhas')),
  agendada_para timestamptz,
  intervalo_min int not null default 5  check (intervalo_min between 3 and 300),
  intervalo_max int not null default 12 check (intervalo_max between 3 and 600),
  check (intervalo_max >= intervalo_min),
  iniciada_em   timestamptz,
  concluida_em  timestamptz,
  criada_por    uuid references public.perfis(id) on delete set null,
  criada_em     timestamptz not null default now(),
  check (coalesce(nullif(btrim(template_nome), ''), nullif(btrim(corpo), '')) is not null)
);
create index if not exists ix_camp_salao on public.campanhas(salao_id, criada_em desc);
create index if not exists ix_camp_rodando on public.campanhas(status)
  where status = 'processando';
create table if not exists public.campanha_destinatarios (
  id            uuid primary key default gen_random_uuid(),
  campanha_id   uuid not null references public.campanhas(id) on delete cascade,
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  cliente_id    uuid not null references public.clientes(id) on delete cascade,
  telefone      text not null,
  status        text not null default 'pendente'
                check (status in ('pendente','processando','enviado','falhou','cancelado')),
  tentativas    smallint not null default 0 check (tentativas >= 0),
  proxima_em    timestamptz,
  tentado_em    timestamptz,
  enviado_em    timestamptz,
  erro_codigo   text,
  erro_msg      text,
  wam_id        text,
  criado_em     timestamptz not null default now(),
  constraint ux_camp_dest unique (campanha_id, cliente_id)
);
create index if not exists ix_dest_camp on public.campanha_destinatarios(campanha_id, status);
create index if not exists ix_dest_fila
  on public.campanha_destinatarios(campanha_id, criado_em)
  where status = 'pendente';
alter table public.campanhas               enable row level security;
alter table public.campanha_destinatarios  enable row level security;
alter table public.campanhas               force row level security;
alter table public.campanha_destinatarios  force row level security;
drop policy if exists camp_ler    on public.campanhas;
drop policy if exists camp_gerir  on public.campanhas;
drop policy if exists dest_ler    on public.campanha_destinatarios;
drop policy if exists dest_gerir  on public.campanha_destinatarios;
create policy camp_ler on public.campanhas
  for select using ( public.e_equipe(salao_id) );
create policy camp_gerir on public.campanhas
  for all using ( public.e_gestor(salao_id) )
       with check ( public.e_gestor(salao_id) );
create policy dest_ler on public.campanha_destinatarios
  for select using ( public.e_equipe(salao_id) );
create policy dest_gerir on public.campanha_destinatarios
  for all using ( public.e_gestor(salao_id) )
       with check ( public.e_gestor(salao_id) );
revoke all on public.campanhas              from anon;
revoke all on public.campanha_destinatarios from anon;
grant select, insert, update, delete on public.campanhas              to authenticated;
grant select, insert, update, delete on public.campanha_destinatarios to authenticated;
create or replace function public.publico_da_campanha(
  p_salao   uuid,
  p_tipo    text default 'promocao',
  p_criterio text default 'todos',
  p_dias    int  default 90,
  p_ids     uuid[] default null)
returns table (cliente_id uuid, nome text, telefone text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  return query
  select c.id, c.nome, c.telefone
    from public.clientes c
   where c.salao_id = p_salao
     and public.so_digitos(c.telefone) is not null
     and (p_tipo <> 'promocao' or c.aceita_marketing)
     and case p_criterio
           when 'selecionados' then c.id = any(coalesce(p_ids, '{}'::uuid[]))
           when 'sumidos' then not exists (
             select 1 from public.agendamentos a
              where a.cliente_id = c.id
                and a.arquivado_em is null
                and a.status = 'concluido'
                and a.inicio > now() - make_interval(days => greatest(p_dias, 1)))
           when 'aniversario' then
             c.nascimento is not null
             and to_char(c.nascimento, 'MM-DD')
               = to_char(public.hoje_no_salao(p_salao), 'MM-DD')
           when 'faltaram' then exists (
             select 1 from public.agendamentos a
              where a.cliente_id = c.id
                and a.arquivado_em is null
                and a.status = 'faltou'
                and a.inicio > now() - make_interval(days => greatest(p_dias, 1)))
           else true
         end
   order by c.nome;
end $$;
revoke all on function public.publico_da_campanha(uuid, text, text, int, uuid[]) from public;
grant execute on function public.publico_da_campanha(uuid, text, text, int, uuid[])
  to authenticated;
create or replace function public.montar_fila(
  p_campanha uuid,
  p_criterio text default 'todos',
  p_dias     int  default 90,
  p_ids      uuid[] default null)
returns int
language plpgsql security definer set search_path = public as $$
declare
  c public.campanhas%rowtype;
  n int;
begin
  select * into c from public.campanhas where id = p_campanha;
  if c.id is null or not public.e_gestor(c.salao_id) then
    raise exception 'Campanha não encontrada.' using errcode = 'insufficient_privilege';
  end if;
  if c.status <> 'rascunho' then
    raise exception 'Esta campanha já saiu do rascunho.' using errcode = 'check_violation';
  end if;
  insert into public.campanha_destinatarios (campanha_id, salao_id, cliente_id, telefone)
  select c.id, c.salao_id, p.cliente_id, public.so_digitos(p.telefone)
    from public.publico_da_campanha(c.salao_id, c.tipo, p_criterio, p_dias, p_ids) p
  on conflict (campanha_id, cliente_id) do nothing;
  select count(*) into n from public.campanha_destinatarios where campanha_id = c.id;
  return n;
end $$;
revoke all on function public.montar_fila(uuid, text, int, uuid[]) from public;
grant execute on function public.montar_fila(uuid, text, int, uuid[]) to authenticated;
create or replace function public.iniciar_campanha(p_campanha uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  c public.campanhas%rowtype;
  n int;
begin
  select * into c from public.campanhas where id = p_campanha;
  if c.id is null or not public.e_gestor(c.salao_id) then
    raise exception 'Campanha não encontrada.' using errcode = 'insufficient_privilege';
  end if;
  if c.status not in ('rascunho','agendada') then
    raise exception 'Esta campanha já foi iniciada.' using errcode = 'check_violation';
  end if;
  if not public.campanha_liberada(c.salao_id) then
    raise exception 'O envio de campanhas pelo WhatsApp não está liberado no seu plano, ou as mensagens do mês acabaram.'
      using errcode = 'check_violation';
  end if;
  select count(*) into n from public.campanha_destinatarios
   where campanha_id = c.id and status = 'pendente';
  if n = 0 then
    raise exception 'Nenhum destinatário na fila.' using errcode = 'check_violation';
  end if;
  update public.campanhas
     set status = 'processando', iniciada_em = now()
   where id = c.id;
  return jsonb_build_object('ok', true, 'pendentes', n);
end $$;
create or replace function public.cancelar_campanha(p_campanha uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  c public.campanhas%rowtype;
  n int;
begin
  select * into c from public.campanhas where id = p_campanha;
  if c.id is null or not public.e_gestor(c.salao_id) then
    raise exception 'Campanha não encontrada.' using errcode = 'insufficient_privilege';
  end if;
  if c.status in ('concluida','concluida_com_falhas','cancelada') then
    raise exception 'Esta campanha já terminou.' using errcode = 'check_violation';
  end if;
  update public.campanha_destinatarios
     set status = 'cancelado'
   where campanha_id = c.id and status = 'pendente';
  get diagnostics n = row_count;
  update public.campanhas
     set status = 'cancelada', concluida_em = now()
   where id = c.id;
  return jsonb_build_object('ok', true, 'cancelados', n);
end $$;
revoke all on function public.iniciar_campanha(uuid)  from public;
revoke all on function public.cancelar_campanha(uuid) from public;
grant execute on function public.iniciar_campanha(uuid)  to authenticated;
grant execute on function public.cancelar_campanha(uuid) to authenticated;
create or replace function public.placar_campanha(p_campanha uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  c public.campanhas%rowtype;
begin
  select * into c from public.campanhas where id = p_campanha;
  if c.id is null or not public.e_equipe(c.salao_id) then
    raise exception 'Campanha não encontrada.' using errcode = 'insufficient_privilege';
  end if;
  return (
    select jsonb_build_object(
      'id', c.id, 'nome', c.nome, 'status', c.status, 'tipo', c.tipo,
      'iniciadaEm', c.iniciada_em, 'concluidaEm', c.concluida_em,
      'corpo', c.corpo, 'template', c.template_nome,
      'total',      count(*),
      'enviadas',   count(*) filter (where d.status = 'enviado'),
      'falhas',     count(*) filter (where d.status = 'falhou'),
      'pendentes',  count(*) filter (where d.status in ('pendente','processando')),
      'cancelados', count(*) filter (where d.status = 'cancelado'),
      'ultimoEnvio', max(d.enviado_em))
      from public.campanha_destinatarios d where d.campanha_id = c.id);
end $$;
revoke all on function public.placar_campanha(uuid) from public;
grant execute on function public.placar_campanha(uuid) to authenticated;
create or replace function public.fila_proxima(p_lote int default 1)
returns table (
  destinatario_id uuid, campanha_id uuid, telefone text,
  nome text, salao text, corpo text, template_nome text, template_idioma text,
  tentativas smallint, intervalo_min int, intervalo_max int)
language plpgsql security definer set search_path = public as $$
begin
  update public.campanha_destinatarios
     set status = 'falhou', erro_codigo = 'sem_resposta',
         erro_msg = 'O envio começou e o servidor não respondeu. Não dá para '
                 || 'saber se chegou — por isso não foi repetida.',
         proxima_em = null
   where status = 'processando'
     and tentado_em < now() - interval '10 minutes';
  update public.campanhas c
     set status = case
           when exists (select 1 from public.campanha_destinatarios x
                         where x.campanha_id = c.id and x.status = 'falhou')
             then 'concluida_com_falhas' else 'concluida' end,
         concluida_em = now()
   where c.status = 'processando'
     and exists (select 1 from public.campanha_destinatarios x
                  where x.campanha_id = c.id)
     and not exists (select 1 from public.campanha_destinatarios x
                      where x.campanha_id = c.id
                        and x.status in ('pendente','processando'));
  return query
  with alvo as (
    select d.id
      from public.campanha_destinatarios d
      join public.campanhas c on c.id = d.campanha_id
     where d.status = 'pendente'
       and c.status = 'processando'
       and (d.proxima_em is null or d.proxima_em <= now())
       and public.campanha_liberada(d.salao_id)
     order by d.criado_em
     for update of d skip locked
     limit greatest(coalesce(p_lote, 1), 1)
  ),
  tomados as (
    update public.campanha_destinatarios d
       set status = 'processando',
           tentativas = d.tentativas + 1,
           tentado_em = now()
      from alvo a
     where d.id = a.id
     returning d.*
  )
  select t.id, t.campanha_id, t.telefone,
         cl.nome, s.nome, c.corpo, c.template_nome, c.template_idioma,
         t.tentativas, c.intervalo_min, c.intervalo_max
    from tomados t
    join public.campanhas c  on c.id  = t.campanha_id
    join public.clientes  cl on cl.id = t.cliente_id
    join public.saloes    s  on s.id  = t.salao_id;
end $$;
create or replace function public.fila_resultado(
  p_destinatario uuid,
  p_ok           boolean,
  p_wam_id       text default null,
  p_erro_codigo  text default null,
  p_erro_msg     text default null,
  p_permanente   boolean default false)
returns void
language plpgsql security definer set search_path = public as $$
declare
  d public.campanha_destinatarios%rowtype;
begin
  select * into d from public.campanha_destinatarios where id = p_destinatario;
  if d.id is null then return; end if;
  if p_ok then
    update public.campanha_destinatarios
       set status = 'enviado', enviado_em = now(), wam_id = p_wam_id,
           erro_codigo = null, erro_msg = null, proxima_em = null
     where id = d.id;
  elsif p_permanente or d.tentativas >= 3 then
    update public.campanha_destinatarios
       set status = 'falhou', erro_codigo = p_erro_codigo,
           erro_msg = left(coalesce(p_erro_msg, ''), 500), proxima_em = null
     where id = d.id;
  else
    update public.campanha_destinatarios
       set status = 'pendente', erro_codigo = p_erro_codigo,
           erro_msg = left(coalesce(p_erro_msg, ''), 500),
           proxima_em = now() + make_interval(secs => 30 * power(4, d.tentativas - 1))
     where id = d.id;
  end if;
  update public.campanhas c
     set status = case
           when exists (select 1 from public.campanha_destinatarios x
                         where x.campanha_id = c.id and x.status = 'falhou')
             then 'concluida_com_falhas' else 'concluida' end,
         concluida_em = now()
   where c.id = d.campanha_id
     and c.status = 'processando'
     and not exists (select 1 from public.campanha_destinatarios x
                      where x.campanha_id = c.id
                        and x.status in ('pendente','processando'));
end $$;
revoke all on function public.fila_proxima(int) from public;
revoke all on function public.fila_resultado(uuid, boolean, text, text, text, boolean)
  from public;
grant execute on function public.fila_proxima(int) to service_role;
grant execute on function public.fila_resultado(uuid, boolean, text, text, text, boolean)
  to service_role;

create table if not exists public.convites_equipe (
  id         uuid primary key default gen_random_uuid(),
  salao_id   uuid not null references public.saloes(id) on delete cascade,
  papel      text not null check (papel in ('admin','recepcao','profissional')),
  para_quem  text,
  profissional_id uuid references public.profissionais(id) on delete cascade,
  token      uuid not null default gen_random_uuid(),
  expira_em  timestamptz not null default now() + interval '7 days',
  usado_em   timestamptz,
  usado_por  uuid references public.perfis(id) on delete set null,
  revogado_em timestamptz,
  criado_por uuid references public.perfis(id) on delete set null,
  criado_em  timestamptz not null default now()
);
alter table public.convites_equipe
  add column if not exists profissional_id uuid
  references public.profissionais(id) on delete cascade;
create unique index if not exists ux_convite_token on public.convites_equipe(token);
create index if not exists ix_convite_salao on public.convites_equipe(salao_id, criado_em desc);
alter table public.convites_equipe enable row level security;
alter table public.convites_equipe force row level security;
drop policy if exists conv_gerir on public.convites_equipe;
create policy conv_gerir on public.convites_equipe for all to authenticated
  using ( public.e_gestor(salao_id) ) with check ( public.e_gestor(salao_id) );
revoke all on public.convites_equipe from anon;
grant select, insert, update, delete on public.convites_equipe to authenticated;
drop function if exists public.criar_convite(uuid, text, text);
create or replace function public.criar_convite(
  p_salao uuid, p_papel text, p_para_quem text default null,
  p_profissional uuid default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_token uuid;
  pr public.profissionais%rowtype;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Só quem administra o restaurante pode convidar.'
      using errcode = 'insufficient_privilege';
  end if;
  if p_papel not in ('admin','recepcao','profissional') then
    raise exception 'Papel inválido para convite.' using errcode = 'check_violation';
  end if;
  if p_papel = 'profissional' then
    if p_profissional is null then
      raise exception 'Escolha de quem é a agenda. Cadastre a pessoa em Equipe antes de dar o login.'
        using errcode = 'check_violation';
    end if;
    select * into pr from public.profissionais where id = p_profissional;
    if pr.id is null or pr.salao_id <> p_salao then
      raise exception 'Esta agenda não é deste restaurante.' using errcode = 'check_violation';
    end if;
    if pr.perfil_id is not null then
      raise exception 'A agenda de % já tem login.', pr.nome
        using errcode = 'check_violation';
    end if;
  else
    p_profissional := null;
  end if;
  insert into public.convites_equipe
         (salao_id, papel, para_quem, profissional_id, criado_por)
       values (p_salao, p_papel,
               nullif(btrim(coalesce(p_para_quem, '')), ''),
               p_profissional, auth.uid())
    returning token into v_token;
  return jsonb_build_object('token', v_token);
end $$;
create or replace function public.ver_convite(p_token uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  c public.convites_equipe%rowtype;
  s public.saloes%rowtype;
begin
  select * into c from public.convites_equipe where token = p_token;
  if c.id is null
     or c.usado_em is not null
     or c.revogado_em is not null
     or c.expira_em < now() then
    return jsonb_build_object('valido', false);
  end if;
  select * into s from public.saloes where id = c.salao_id;
  if s.id is null or s.status <> 'ativo' then
    return jsonb_build_object('valido', false);
  end if;
  return jsonb_build_object(
    'valido', true,
    'salao',  s.nome,
    'tipo',   s.tipo,
    'logo',   s.logo,
    'papel',  c.papel,
    'paraQuem', c.para_quem);
end $$;
create or replace function public.aceitar_convite(p_token uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  c public.convites_equipe%rowtype;
  v_eu uuid := auth.uid();
begin
  if v_eu is null then
    raise exception 'Entre na sua conta para aceitar o convite.'
      using errcode = 'insufficient_privilege';
  end if;
  select * into c from public.convites_equipe where token = p_token for update;
  if c.id is null
     or c.usado_em is not null
     or c.revogado_em is not null
     or c.expira_em < now() then
    raise exception 'Este convite não vale mais. Peça outro ao restaurante.'
      using errcode = 'check_violation';
  end if;
  if exists (select 1 from public.vinculos v
              where v.perfil_id = v_eu and v.salao_id = c.salao_id
                and v.papel = c.papel and v.status = 'ativo') then
    return jsonb_build_object('ok', true, 'jaEra', true, 'salaoId', c.salao_id);
  end if;
  insert into public.vinculos (perfil_id, salao_id, papel, status)
       values (v_eu, c.salao_id, c.papel, 'ativo')
  on conflict (perfil_id, salao_id, papel)
    do update set status = 'ativo';
  if c.papel = 'profissional' and c.profissional_id is not null then
    update public.profissionais
       set perfil_id = v_eu
     where id = c.profissional_id and salao_id = c.salao_id
       and perfil_id is null;
  end if;
  update public.convites_equipe
     set usado_em = now(), usado_por = v_eu
   where id = c.id;
  return jsonb_build_object('ok', true, 'salaoId', c.salao_id, 'papel', c.papel);
end $$;
create or replace function public.equipe_com_acesso(p_salao uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'perfilId', p.id,
             'nome',     p.nome,
             'papel',    v.papel,
             'desde',    v.criado_em,
             'souEu',    p.id = auth.uid())
           order by array_position(
             array['dono','admin','recepcao','profissional'], v.papel), p.nome)
      from public.vinculos v
      join public.perfis p on p.id = v.perfil_id
     where v.salao_id = p_salao
       and v.status = 'ativo'
       and v.papel <> 'cliente'), '[]'::jsonb);
end $$;
create or replace function public.remover_acesso(
  p_salao uuid, p_perfil uuid, p_papel text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_donos int;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Só quem administra o restaurante pode mexer nos acessos.'
      using errcode = 'insufficient_privilege';
  end if;
  if p_papel = 'dono' then
    if p_perfil = auth.uid() then
      raise exception 'Você não pode tirar o próprio acesso de dono.'
        using errcode = 'check_violation';
    end if;
    select count(*) into v_donos from public.vinculos
     where salao_id = p_salao and papel = 'dono' and status = 'ativo';
    if v_donos <= 1 then
      raise exception 'Este é o único dono do restaurante. Passe a titularidade antes.'
        using errcode = 'check_violation';
    end if;
  end if;
  delete from public.vinculos
   where salao_id = p_salao and perfil_id = p_perfil and papel = p_papel;
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.revogar_convite(p_convite uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  c public.convites_equipe%rowtype;
begin
  select * into c from public.convites_equipe where id = p_convite;
  if c.id is null or not public.e_gestor(c.salao_id) then
    raise exception 'Convite não encontrado.' using errcode = 'insufficient_privilege';
  end if;
  update public.convites_equipe set revogado_em = now()
   where id = c.id and usado_em is null and revogado_em is null;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.criar_convite(uuid, text, text, uuid) from public;
revoke all on function public.ver_convite(uuid)                 from public;
revoke all on function public.aceitar_convite(uuid)             from public;
revoke all on function public.equipe_com_acesso(uuid)           from public;
revoke all on function public.remover_acesso(uuid, uuid, text)  from public;
revoke all on function public.revogar_convite(uuid)             from public;
grant execute on function public.criar_convite(uuid, text, text, uuid) to authenticated;
grant execute on function public.ver_convite(uuid)                to anon, authenticated;
grant execute on function public.aceitar_convite(uuid)            to authenticated;
grant execute on function public.equipe_com_acesso(uuid)          to authenticated;
grant execute on function public.remover_acesso(uuid, uuid, text) to authenticated;
grant execute on function public.revogar_convite(uuid)            to authenticated;

create or replace function public.relatorio(
  p_salao uuid, p_de date, p_ate date)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso  text;
  v_ini   timestamptz;
  v_fim   timestamptz;
  v_dias  int;
  v_ini_a timestamptz;
  v_fim_a timestamptz;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  perform public.exigir_recurso(p_salao, 'relatorios', 'O relatório');
  if p_de is null or p_ate is null or p_ate < p_de then
    raise exception 'Confira as datas do período.' using errcode = 'check_violation';
  end if;
  select fuso into v_fuso from public.saloes where id = p_salao;
  v_fuso := coalesce(v_fuso, 'America/Sao_Paulo');
  v_ini := (p_de::timestamp) at time zone v_fuso;
  v_fim := ((p_ate + 1)::timestamp) at time zone v_fuso;
  v_dias  := (p_ate - p_de) + 1;
  v_fim_a := v_ini;
  v_ini_a := v_ini - make_interval(days => v_dias);
  return jsonb_build_object(
    'de',  p_de,
    'ate', p_ate,
    'dias', v_dias,
    'faturamento', coalesce((
      select round(sum(t.total), 2) from public.comandas_totais t
        join public.comandas c on c.id = t.id
       where c.salao_id = p_salao and c.status = 'fechada'
         and c.fechada_em >= v_ini and c.fechada_em < v_fim), 0),
    'atendimentos', (
      select count(*) from public.comandas c
       where c.salao_id = p_salao and c.status = 'fechada'
         and c.fechada_em >= v_ini and c.fechada_em < v_fim),
    'descontos', coalesce((
      select round(sum(c.desconto), 2) from public.comandas c
       where c.salao_id = p_salao and c.status = 'fechada'
         and c.fechada_em >= v_ini and c.fechada_em < v_fim), 0),
    'faturamentoAntes', coalesce((
      select round(sum(t.total), 2) from public.comandas_totais t
        join public.comandas c on c.id = t.id
       where c.salao_id = p_salao and c.status = 'fechada'
         and c.fechada_em >= v_ini_a and c.fechada_em < v_fim_a), 0),
    'formas', coalesce((
      select jsonb_agg(jsonb_build_object(
               'forma', f.forma, 'valor', f.valor, 'taxa', f.taxa)
             order by f.valor desc)
        from (select pg.forma,
                     round(sum(pg.valor), 2) as valor,
                     round(sum(pg.taxa), 2)  as taxa
                from public.pagamentos pg
                join public.comandas c on c.id = pg.comanda_id
               where c.salao_id = p_salao and c.status = 'fechada'
                 and c.fechada_em >= v_ini and c.fechada_em < v_fim
               group by pg.forma) f), '[]'::jsonb),
    'comissoes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'profissionalId', x.pid, 'nome', x.nome,
               'vendido', x.vendido, 'comissao', x.comissao,
               'itens', x.itens)
             order by x.comissao desc)
        from (select u.pid,
                     coalesce(pr.apelido, pr.nome, 'sem profissional') as nome,
                     round(sum(u.vendido), 2)  as vendido,
                     round(sum(u.comissao), 2) as comissao,
                     count(*) filter (where u.item) as itens
                from (select i.profissional_id as pid, i.total as vendido,
                             i.comissao_valor * public.fator_a_vista(c.id) as comissao,
                             true as item
                from public.comanda_itens_calculados i
                join public.comandas c on c.id = i.comanda_id
               where c.salao_id = p_salao and c.status = 'fechada'
                 and c.fechada_em >= v_ini and c.fechada_em < v_fim
                 and not (i.profissional_id is null and coalesce(i.comissao_valor, 0) = 0
                          and c.automatica and c.agendamento_id is null)
              union all
              select pk.profissional_id, pk.base, pk.comissao, true
                from public.pacote_comissoes pk
               where pk.salao_id = p_salao
                 and pk.atendida_em >= v_ini and pk.atendida_em < v_fim
              union all
              select cc.profissional_id, 0, cc.comissao, false
                from public.crediario_comissoes(p_salao, v_ini, v_fim) cc) u
                left join public.profissionais pr on pr.id = u.pid
               group by u.pid, coalesce(pr.apelido, pr.nome, 'sem profissional')) x),
      '[]'::jsonb),
    'crediario', public.crediario_no_periodo(p_salao, v_ini, v_fim),
    'servicos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'nome', y.nome, 'qtd', y.qtd, 'valor', y.valor)
             order by y.valor desc)
        from (select i.descricao as nome,
                     round(sum(i.qtd), 2)   as qtd,
                     round(sum(i.total), 2) as valor
                from public.comanda_itens i
                join public.comandas c on c.id = i.comanda_id
               where c.salao_id = p_salao and c.status = 'fechada'
                 and c.fechada_em >= v_ini and c.fechada_em < v_fim
               group by i.descricao
               order by 3 desc limit 12) y), '[]'::jsonb),
    'agenda', (
      select jsonb_build_object(
        'concluidos', count(*) filter (where a.status = 'concluido'),
        'faltas',     count(*) filter (where a.status = 'faltou'),
        'cancelados', count(*) filter (where a.status = 'cancelado'),
        'marcados',   count(*),
        'perdido', coalesce(round(sum(a.valor_previsto)
                     filter (where a.status in ('faltou','cancelado')), 2), 0))
        from public.agendamentos a
       where a.salao_id = p_salao
         and a.arquivado_em is null
         and a.inicio >= v_ini and a.inicio < v_fim),
    'clientes', (
      select jsonb_build_object(
        'atendidas', count(distinct c.cliente_id),
        'novas', count(distinct c.cliente_id) filter (
          where not exists (
            select 1 from public.comandas c2
             where c2.cliente_id = c.cliente_id
               and c2.salao_id = p_salao
               and c2.status = 'fechada'
               and c2.fechada_em < v_ini)))
        from public.comandas c
       where c.salao_id = p_salao and c.status = 'fechada'
         and c.fechada_em >= v_ini and c.fechada_em < v_fim)
  );
end $$;
revoke all on function public.relatorio(uuid, date, date) from public;
grant execute on function public.relatorio(uuid, date, date) to authenticated;

create table if not exists public.cobrancas (
  id          uuid primary key default gen_random_uuid(),
  salao_id    uuid not null references public.saloes(id) on delete cascade,
  plano       text not null references public.planos(codigo),
  valor       numeric(10,2) not null check (valor > 0),
  metodo      text not null check (metodo in ('pix','boleto')),
  status      text not null default 'pendente'
              check (status in ('pendente','paga','vencida','cancelada','devolvida')),
  vence_em    timestamptz not null,
  criada_em   timestamptz not null default now(),
  paga_em     timestamptz,
  mp_id       text unique,
  mp_status   text,
  pix_copia_cola text,
  pix_qr_base64  text,
  boleto_url     text,
  linha_digitavel text,
  aberta_por  uuid references public.perfis(id) on delete set null
);
create index if not exists ix_cobranca_salao
  on public.cobrancas(salao_id, criada_em desc);
alter table public.cobrancas add column if not exists itens jsonb;
create unique index if not exists ux_cobranca_aberta
  on public.cobrancas(salao_id) where (status = 'pendente');
alter table public.cobrancas enable row level security;
drop policy if exists cobranca_ler on public.cobrancas;
create policy cobranca_ler on public.cobrancas for select to authenticated
  using ( e_gestor(salao_id) );
drop policy if exists cobranca_gerir on public.cobrancas;
create policy cobranca_gerir on public.cobrancas for all to authenticated
  using ( is_super() ) with check ( is_super() );
revoke all on public.cobrancas from anon, authenticated;
grant select on public.cobrancas to authenticated;
alter table public.assinaturas
  add column if not exists precos_especiais jsonb not null default '{}'::jsonb;
create or replace function public.preco_do_plano(p_salao uuid, p_plano text)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(
    (select (a.precos_especiais ->> p_plano)::numeric(10,2)
       from public.assinaturas a
      where a.salao_id = p_salao
        and jsonb_typeof(a.precos_especiais -> p_plano) = 'number'),
    (select pl.preco_mes from public.planos pl where pl.codigo = p_plano))
$$;
revoke all on function public.preco_do_plano(uuid, text) from public, anon, authenticated;
create or replace function public.abrir_cobranca(
  p_salao uuid, p_plano text, p_metodo text, p_quem uuid)
returns public.cobrancas
language plpgsql security definer set search_path = public as $$
declare
  v_preco numeric(10,2);
  v_itens jsonb;
  v_dias  int;
  v_ja    public.cobrancas;
  v_nova  public.cobrancas;
begin
  if p_quem is null then
    raise exception 'Cobrança sem responsável.' using errcode = 'check_violation';
  end if;
  if not exists (
        select 1 from public.vinculos v
         where v.perfil_id = p_quem and v.salao_id = p_salao
           and v.status = 'ativo' and v.papel in ('dono','admin'))
     and not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  if p_metodo = 'boleto' then
    raise exception 'O boleto foi descontinuado. Use o Pix.'
      using errcode = 'check_violation';
  end if;
  if p_metodo <> 'pix' then
    raise exception 'Forma de pagamento desconhecida.' using errcode = 'check_violation';
  end if;
  if not exists (select 1 from public.planos where codigo = p_plano) then
    raise exception 'Plano não encontrado.' using errcode = 'check_violation';
  end if;
  v_itens := public.itens_da_mensalidade(p_salao, p_plano);
  v_preco := public.soma_dos_itens(v_itens);
  if v_preco is null then
    raise exception 'Plano não encontrado.' using errcode = 'check_violation';
  end if;
  if v_preco <= 0 then
    raise exception 'Este plano não é pago.' using errcode = 'check_violation';
  end if;
  select * into v_ja from public.cobrancas
   where salao_id = p_salao and status = 'pendente'
     and metodo <> 'cartao'
   for update;
  if found then
    if v_ja.plano = p_plano and v_ja.metodo = p_metodo and v_ja.vence_em > now()
       and v_ja.valor = v_preco then
      return v_ja;
    end if;
    update public.cobrancas set status = 'cancelada' where id = v_ja.id;
  end if;
  v_dias := case when p_metodo = 'boleto' then 3 else 1 end;
  insert into public.cobrancas (salao_id, plano, valor, metodo, vence_em, aberta_por, itens)
  values (p_salao, p_plano, v_preco, p_metodo,
          now() + make_interval(days => v_dias), p_quem, v_itens)
  returning * into v_nova;
  return v_nova;
end $$;
create or replace function public.anotar_cobranca(
  p_id uuid, p_mp_id text, p_mp_status text,
  p_pix text default null, p_qr text default null,
  p_boleto text default null, p_linha text default null)
returns void
language sql security definer set search_path = public as $$
  update public.cobrancas
     set mp_id = p_mp_id, mp_status = p_mp_status,
         pix_copia_cola = coalesce(p_pix, pix_copia_cola),
         pix_qr_base64  = coalesce(p_qr, pix_qr_base64),
         boleto_url     = coalesce(p_boleto, boleto_url),
         linha_digitavel = coalesce(p_linha, linha_digitavel)
   where id = p_id;
$$;
create or replace function public.dados_do_pagador(p_salao uuid)
returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'nome',      coalesce(pf.nome, s.nome),
    'email',     pf.email,
    'documento', d.documento,
    'salao',     s.nome)
    from public.saloes s
    left join public.documentos_cobranca d on d.salao_id = s.id
    left join lateral (
      select p.nome, p.email
        from public.vinculos v
        join public.perfis p on p.id = v.perfil_id
       where v.salao_id = s.id and v.status = 'ativo' and v.papel = 'dono'
       order by v.criado_em limit 1) pf on true
   where s.id = p_salao;
$$;
revoke all on function public.dados_do_pagador(uuid) from public, anon, authenticated;
grant execute on function public.dados_do_pagador(uuid) to service_role;
create or replace function public.registrar_pagamento(
  p_mp_id text, p_valor numeric, p_status text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  c public.cobrancas;
  v_base date;
begin
  select * into c from public.cobrancas
   where mp_id = p_mp_id
   for update;
  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'cobranca_desconhecida');
  end if;
  if c.status = 'paga' then
    return jsonb_build_object('ok', true, 'motivo', 'ja_registrada');
  end if;
  if p_status <> 'approved' then
    update public.cobrancas set mp_status = p_status where id = c.id;
    return jsonb_build_object('ok', true, 'motivo', 'nao_aprovado');
  end if;
  if p_valor is distinct from c.valor then
    update public.cobrancas
       set mp_status = 'valor_divergente:' || coalesce(p_valor::text, 'null')
     where id = c.id;
    return jsonb_build_object('ok', false, 'motivo', 'valor_divergente');
  end if;
  update public.cobrancas
     set status = 'paga', paga_em = now(), mp_status = p_status
   where id = c.id;
  select greatest(coalesce(a.vence_em, current_date), current_date)
    into v_base
    from public.assinaturas a where a.salao_id = c.salao_id;
  update public.assinaturas
     set plano = c.plano,
         status = 'ativa',
         trial_ate = null,
         vence_em = coalesce(v_base, current_date) + interval '1 month',
         atualizado_em = now()
   where salao_id = c.salao_id;
  perform public.adicionais_pagos(c.salao_id, c.plano, c.itens);
  return jsonb_build_object('ok', true, 'salao', c.salao_id, 'plano', c.plano);
end $$;
revoke all on function public.abrir_cobranca(uuid, text, text, uuid) from public, anon, authenticated;
revoke all on function public.anotar_cobranca(uuid, text, text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.registrar_pagamento(text, numeric, text) from public, anon, authenticated;
grant execute on function public.abrir_cobranca(uuid, text, text, uuid) to service_role;
grant execute on function public.anotar_cobranca(uuid, text, text, text, text, text, text) to service_role;
grant execute on function public.registrar_pagamento(text, numeric, text) to service_role;
create or replace function public.minha_cobranca(p_salao uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  return jsonb_build_object(
    'aberta', (
      select to_jsonb(x) from (
        select c.id, c.plano, c.valor, c.metodo, c.vence_em,
               c.pix_copia_cola, c.pix_qr_base64, c.boleto_url, c.linha_digitavel
          from public.cobrancas c
         where c.salao_id = p_salao and c.status = 'pendente'
           and c.vence_em > now()
         order by c.criada_em desc limit 1) x),
    'historico', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', h.id, 'plano', h.plano, 'valor', h.valor,
               'metodo', h.metodo, 'status', h.status,
               'pagaEm', h.paga_em, 'criadaEm', h.criada_em)
             order by h.criada_em desc)
        from (select * from public.cobrancas
               where salao_id = p_salao and status in ('paga','devolvida')
               order by criada_em desc limit 12) h), '[]'::jsonb)
  );
end $$;
revoke all on function public.minha_cobranca(uuid) from public;
grant execute on function public.minha_cobranca(uuid) to authenticated;
create or replace function public.cancelar_minha_cobranca(p_cobranca uuid)
returns boolean language plpgsql security definer set search_path = public as $$
declare v public.cobrancas;
begin
  select * into v from public.cobrancas where id = p_cobranca for update;
  if not found or not public.e_gestor(v.salao_id) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  if v.status <> 'pendente' or v.metodo = 'cartao' then
    return false;
  end if;
  update public.cobrancas set status = 'cancelada' where id = v.id;
  return true;
end $$;
revoke all on function public.cancelar_minha_cobranca(uuid) from public, anon;
grant execute on function public.cancelar_minha_cobranca(uuid) to authenticated;
create or replace function public.assinaturas_a_vencer(p_dias int default 5)
returns table (salao_id uuid, salao text, whatsapp text, plano text,
               valor numeric, vence_em date)
language sql security definer set search_path = public as $$
  select a.salao_id, s.nome, s.whatsapp, a.plano, pl.preco_mes, a.vence_em
    from public.assinaturas a
    join public.saloes s  on s.id = a.salao_id
    join public.planos pl on pl.codigo = a.plano
   where a.status = 'ativa'
     and a.vence_em is not null
     and a.vence_em <= current_date + p_dias
     and pl.preco_mes > 0
     and not exists (
       select 1 from public.cobrancas c
        where c.salao_id = a.salao_id and c.status = 'pendente'
          and c.vence_em > now())
   order by a.vence_em;
$$;
create or replace function public.vencer_cobrancas()
returns int
language sql security definer set search_path = public as $$
  with mortas as (
    update public.cobrancas set status = 'vencida'
     where status = 'pendente' and vence_em <= now()
     returning 1)
  select count(*)::int from mortas;
$$;
revoke all on function public.assinaturas_a_vencer(int) from public, anon, authenticated;
revoke all on function public.vencer_cobrancas() from public, anon, authenticated;

alter table public.agendamentos
  add column if not exists encaixe boolean not null default false;
alter table public.agendamentos
  add column if not exists encaixe_por uuid references public.perfis(id)
    on delete set null;
comment on column public.agendamentos.encaixe is
  'Marcado fora da jornada, com confirmação explícita de quem tem acesso ao restaurante.';
create or replace function public.jornada_costurada(
  p_profissional uuid, p_data date)
returns table (inicio timestamptz, fim timestamptz)
language sql stable security definer set search_path = public as $$
  with fuso as (
    select coalesce(sa.fuso, 'America/Sao_Paulo') as z
      from public.profissionais p
      join public.saloes sa on sa.id = p.salao_id
     where p.id = p_profissional
  ),
  cruas as (
    select j.inicio, j.fim from public.jornadas j
     where j.profissional_id = p_profissional
       and j.dia_semana = extract(dow from p_data)::smallint
  ),
  marcadas as (
    select c.inicio, c.fim,
           case when c.inicio <= max(c.fim) over (
                  order by c.inicio, c.fim
                  rows between unbounded preceding and 1 preceding)
                then 0 else 1 end as nova
      from cruas c
  ),
  grupos as (
    select m.inicio, m.fim,
           sum(m.nova) over (order by m.inicio, m.fim
                             rows between unbounded preceding and current row) as g
      from marcadas m
  )
  select ((p_data + min(gr.inicio)) at time zone f.z),
         ((p_data + max(gr.fim))    at time zone f.z)
    from grupos gr cross join fuso f
   group by gr.g, f.z
   order by 1;
$$;
create or replace function public.cabe_na_jornada(
  p_profissional uuid, p_inicio timestamptz, p_fim timestamptz)
returns boolean
language sql stable security definer set search_path = public as $$
  select not exists (select 1 from public.jornadas
                      where profissional_id = p_profissional)
      or exists (
    select 1 from public.jornada_costurada(
                    p_profissional,
                    (p_inicio at time zone coalesce(
                       (select sa.fuso from public.profissionais p
                          join public.saloes sa on sa.id = p.salao_id
                         where p.id = p_profissional), 'America/Sao_Paulo'))::date) j
     where p_inicio >= j.inicio and p_fim <= j.fim);
$$;
create or replace function public.ha_bloqueio(
  p_profissional uuid, p_inicio timestamptz, p_fim timestamptz)
returns text
language sql stable security definer set search_path = public as $$
  select coalesce(b.motivo, 'bloqueado')
    from public.bloqueios b
    join public.profissionais p on p.id = p_profissional
   where b.salao_id = p.salao_id
     and (b.profissional_id = p_profissional or b.profissional_id is null)
     and tstzrange(b.inicio, b.fim, '[)') && tstzrange(p_inicio, p_fim, '[)')
   limit 1;
$$;
create or replace function public.ha_choque(
  p_profissional uuid, p_inicio timestamptz, p_fim timestamptz,
  p_ignorar uuid default null)
returns uuid
language sql stable security definer set search_path = public as $$
  select a.id from public.agendamentos a
   where a.profissional_id = p_profissional
     and a.status in ('pendente','confirmado','em_atendimento','concluido')
     and a.arquivado_em is null
     and (p_ignorar is null or a.id <> p_ignorar)
     and tstzrange(a.inicio, a.fim, '[)') && tstzrange(p_inicio, p_fim, '[)')
   limit 1;
$$;
create or replace function public.porque_nao_cabe(
  p_profissional uuid, p_inicio timestamptz, p_fim timestamptz,
  p_ignorar uuid default null)
returns text
language plpgsql stable security definer set search_path = public as $$
declare
  v_prof   record;
  v_motivo text;
  v_outro  uuid;
  v_fuso   text;
begin
  if p_inicio is null or p_fim is null or p_fim <= p_inicio then
    return 'Confira o horário: o fim tem que ser depois do início.';
  end if;
  select p.id, p.nome, p.ativo, p.salao_id, sa.fuso, sa.status as status_salao
    into v_prof
    from public.profissionais p
    join public.saloes sa on sa.id = p.salao_id
   where p.id = p_profissional;
  if v_prof.id is null then
    return 'Profissional não encontrado.';
  end if;
  if coalesce(current_setting('role', true), 'none') in ('anon', 'authenticated')
     and not public.e_equipe(v_prof.salao_id) then
    raise exception 'Só a equipe do restaurante consulta a agenda.'
      using errcode = 'insufficient_privilege';
  end if;
  if not v_prof.ativo then
    return format('%s está desativado(a) na equipe.', v_prof.nome);
  end if;
  if v_prof.status_salao <> 'ativo' then
    return 'Este restaurante está suspenso.';
  end if;
  v_fuso := coalesce(v_prof.fuso, 'America/Sao_Paulo');
  v_outro := public.ha_choque(p_profissional, p_inicio, p_fim, p_ignorar);
  if v_outro is not null then
    return (select format('%s já tem %s das %s às %s.',
              v_prof.nome,
              coalesce(c.nome, 'um atendimento'),
              to_char(a.inicio at time zone v_fuso, 'HH24:MI'),
              to_char(a.fim    at time zone v_fuso, 'HH24:MI'))
              from public.agendamentos a
              left join public.clientes c on c.id = a.cliente_id
             where a.id = v_outro);
  end if;
  v_motivo := public.ha_bloqueio(p_profissional, p_inicio, p_fim);
  if v_motivo is not null then
    return format('Horário bloqueado na agenda de %s: %s.', v_prof.nome, v_motivo);
  end if;
  if not public.cabe_na_jornada(p_profissional, p_inicio, p_fim) then
    return format('Fora da jornada de %s neste dia.', v_prof.nome);
  end if;
  return null;
end $$;
create or replace function public.avaliar_horario(
  p_profissional uuid, p_inicio timestamptz, p_fim timestamptz,
  p_ignorar uuid default null)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_motivo text;
begin
  v_motivo := public.porque_nao_cabe(p_profissional, p_inicio, p_fim, p_ignorar);
  if v_motivo is null then
    return jsonb_build_object('cabe', true);
  end if;
  return jsonb_build_object(
    'cabe', false,
    'motivo', v_motivo,
    'encaixavel',
      public.ha_choque(p_profissional, p_inicio, p_fim, p_ignorar) is null
      and public.ha_bloqueio(p_profissional, p_inicio, p_fim) is null);
end $$;
create or replace function public.checar_cabe_agendamento()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.status not in ('pendente','confirmado','em_atendimento','concluido')
     or new.arquivado_em is not null then
    return new;
  end if;
  if tg_op = 'UPDATE'
     and new.inicio = old.inicio
     and new.fim = old.fim
     and new.profissional_id = old.profissional_id then
    return new;
  end if;
  if new.encaixe then
    return new;
  end if;
  if public.ha_choque(new.profissional_id, new.inicio, new.fim, new.id)
     is not null then
    raise exception 'Esse horário já está ocupado.'
      using errcode = 'exclusion_violation';
  end if;
  if public.ha_bloqueio(new.profissional_id, new.inicio, new.fim)
     is not null then
    raise exception 'Esse horário está bloqueado na agenda.'
      using errcode = 'check_violation';
  end if;
  if not public.cabe_na_jornada(new.profissional_id, new.inicio, new.fim) then
    raise exception 'Fora da jornada de trabalho deste profissional.'
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
drop trigger if exists tg_agend_cabe on public.agendamentos;
create trigger tg_agend_cabe
  before insert or update of inicio, fim, profissional_id, status, encaixe
  on public.agendamentos
  for each row execute function public.checar_cabe_agendamento();
create or replace function public.horarios_livres(
  p_profissional uuid, p_data date, p_servicos uuid[])
returns setof timestamptz
language plpgsql stable security definer set search_path = public as $$
declare
  v_duracao int;
  v_passo   constant interval := '15 minutes';
  v_cedo_demais interval;
  v_cfg     jsonb;
  j         record;
  v_ini     timestamptz;
  v_fim     timestamptz;
begin
  select sa.cfg into v_cfg
    from public.profissionais p
    join public.saloes sa on sa.id = p.salao_id
   where p.id = p_profissional;
  v_cedo_demais := make_interval(mins => least(greatest(
    case when coalesce(v_cfg->>'antecedenciaMin', '') ~ '^[0-9]+$'
         then (v_cfg->>'antecedenciaMin')::int else 30 end, 0), 10080));
  if public.porque_nao_agenda(p_profissional, p_data, p_servicos) is not null then
    return;
  end if;
  v_duracao := public.duracao_dos_servicos(p_profissional, p_servicos);
  if v_duracao <= 0 then return; end if;
  for j in select * from public.jornada_costurada(p_profissional, p_data) loop
    v_ini := j.inicio;
    while v_ini + make_interval(mins => v_duracao) <= j.fim loop
      v_fim := v_ini + make_interval(mins => v_duracao);
      if v_ini >= now() + v_cedo_demais
         and public.ha_choque(p_profissional, v_ini, v_fim) is null
         and public.ha_bloqueio(p_profissional, v_ini, v_fim) is null
      then
        return next v_ini;
      end if;
      v_ini := v_ini + v_passo;
    end loop;
  end loop;
end $$;
revoke all on function public.jornada_costurada(uuid, date) from public, anon, authenticated;
revoke all on function public.cabe_na_jornada(uuid, timestamptz, timestamptz) from public, anon, authenticated;
revoke all on function public.ha_bloqueio(uuid, timestamptz, timestamptz) from public, anon, authenticated;
revoke all on function public.ha_choque(uuid, timestamptz, timestamptz, uuid) from public, anon, authenticated;
revoke all on function public.porque_nao_cabe(uuid, timestamptz, timestamptz, uuid) from public;
revoke all on function public.avaliar_horario(uuid, timestamptz, timestamptz, uuid) from public;
grant execute on function public.porque_nao_cabe(uuid, timestamptz, timestamptz, uuid) to authenticated;
grant execute on function public.avaliar_horario(uuid, timestamptz, timestamptz, uuid) to authenticated;

create or replace function public.reais(v numeric)
returns text language sql immutable set search_path = public as $$
  select 'R$ ' || replace(replace(replace(
           to_char(coalesce(v, 0), 'FM999,999,990.00'),
           '.', '|'), ',', '.'), '|', ',')
$$;
update public.comandas c
   set agendamento_id = null
 where c.agendamento_id is not null
   and c.status <> 'cancelada'
   and c.id <> (
     select d.id from public.comandas d
      where d.agendamento_id = c.agendamento_id
        and d.status <> 'cancelada'
      order by (select count(*) from public.pagamentos p
                 where p.comanda_id = d.id) desc,
               (select count(*) from public.comanda_itens i
                 where i.comanda_id = d.id) desc,
               d.aberta_em asc,
               d.id asc
      limit 1);
create unique index if not exists ux_comanda_agendamento
  on public.comandas(agendamento_id)
  where (agendamento_id is not null and status <> 'cancelada');
alter table public.comandas
  add column if not exists acrescimo numeric(10,2) not null default 0
    check (acrescimo >= 0);
comment on column public.comandas.acrescimo is
  'Taxa de urgência, domingo, deslocamento. Entra no total e NÃO gera comissão.';
drop view if exists public.comandas_totais;
create view public.comandas_totais
with (security_invoker = true) as
  select c.id,
         c.salao_id,
         c.numero,
         c.status,
         coalesce(sum(i.total), 0)                                as subtotal,
         c.desconto,
         c.acrescimo,
         coalesce(sum(i.total), 0) - c.desconto + c.acrescimo     as total,
         coalesce(sum(round(i.qtd * i.preco_unit * i.comissao_pct / 100, 2)), 0)
                                                                  as comissao_total,
         coalesce((select sum(p.valor) from public.pagamentos p
                    where p.comanda_id = c.id), 0)                as pago,
         (coalesce(sum(i.total), 0) - c.desconto + c.acrescimo)
           - coalesce((select sum(p.valor) from public.pagamentos p
                        where p.comanda_id = c.id), 0)            as falta,
         case
           when c.status = 'cancelada' then 'cancelado'
           when coalesce((select sum(p.valor) from public.pagamentos p
                           where p.comanda_id = c.id), 0) = 0 then 'pendente'
           when coalesce((select sum(p.valor) from public.pagamentos p
                           where p.comanda_id = c.id), 0)
                >= (coalesce(sum(i.total), 0) - c.desconto + c.acrescimo)
             then 'pago'
           else 'parcial'
         end                                                      as situacao
    from public.comandas c
    left join public.comanda_itens i on i.comanda_id = c.id
   group by c.id;
grant select on public.comandas_totais to authenticated;
create or replace function public.conferir_desconto(p_comanda uuid)
returns void
language plpgsql security definer set search_path = public as $$
declare
  v_sub  numeric(10,2);
  v_desc numeric(10,2);
begin
  select coalesce(sum(i.total), 0) into v_sub
    from public.comanda_itens i where i.comanda_id = p_comanda;
  select c.desconto into v_desc
    from public.comandas c where c.id = p_comanda;
  if v_desc > v_sub then
    raise exception
      'O desconto de % não pode ser maior que o valor dos itens (%).',
      public.reais(v_desc), public.reais(v_sub)
      using errcode = 'check_violation';
  end if;
end $$;
create or replace function public.tg_comanda_desconto()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.conferir_desconto(new.id);
  return new;
end $$;
create or replace function public.tg_item_desconto()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.conferir_desconto(coalesce(new.comanda_id, old.comanda_id));
  return coalesce(new, old);
end $$;
drop trigger if exists tg_comanda_desconto on public.comandas;
create constraint trigger tg_comanda_desconto
  after update of desconto on public.comandas
  deferrable initially immediate
  for each row execute function public.tg_comanda_desconto();
drop trigger if exists tg_item_desconto on public.comanda_itens;
create constraint trigger tg_item_desconto
  after insert or update or delete on public.comanda_itens
  deferrable initially immediate
  for each row execute function public.tg_item_desconto();
create or replace function public.tg_pagamento_cabe()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_total numeric(10,2);
  v_pago  numeric(10,2);
begin
  select t.total into v_total from public.comandas_totais t where t.id = new.comanda_id;
  select coalesce(sum(p.valor), 0) into v_pago
    from public.pagamentos p
   where p.comanda_id = new.comanda_id
     and (tg_op = 'INSERT' or p.id <> new.id);
  if v_total is null then
    raise exception 'Comanda não encontrada.' using errcode = 'check_violation';
  end if;
  if v_pago + new.valor > v_total + 0.005 then
    raise exception
      'Pagamento de % excede o que falta nesta comanda: %.',
      public.reais(new.valor), public.reais(greatest(v_total - v_pago, 0))
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
drop trigger if exists tg_pagamento_cabe on public.pagamentos;
create trigger tg_pagamento_cabe
  before insert or update of valor, comanda_id on public.pagamentos
  for each row execute function public.tg_pagamento_cabe();
create or replace function public.tg_comanda_travada()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_status text;
  v_com    uuid;
begin
  v_com := coalesce(
    case tg_table_name
      when 'comanda_itens' then coalesce(new.comanda_id, old.comanda_id)
      when 'pagamentos'    then coalesce(new.comanda_id, old.comanda_id)
    end);
  select c.status into v_status from public.comandas c where c.id = v_com;
  if v_status = 'fechada' then
    raise exception 'Esta comanda está fechada. Reabra antes de alterar.'
      using errcode = 'check_violation';
  end if;
  return coalesce(new, old);
end $$;
drop trigger if exists tg_item_travado on public.comanda_itens;
create trigger tg_item_travado
  before insert or update or delete on public.comanda_itens
  for each row execute function public.tg_comanda_travada();
drop trigger if exists tg_pagamento_travado on public.pagamentos;
create trigger tg_pagamento_travado
  before insert or update or delete on public.pagamentos
  for each row execute function public.tg_comanda_travada();
create or replace function public.tg_comanda_valor_travado()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.status = 'fechada' and new.status = 'fechada'
     and (new.desconto is distinct from old.desconto
       or new.acrescimo is distinct from old.acrescimo) then
    raise exception 'Esta comanda está fechada. Reabra antes de alterar.'
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
drop trigger if exists tg_comanda_valor_travado on public.comandas;
create trigger tg_comanda_valor_travado
  before update of desconto, acrescimo on public.comandas
  for each row execute function public.tg_comanda_valor_travado();
create or replace function public.tg_fechar_comanda()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  t record;
begin
  if new.status <> 'fechada' or old.status = 'fechada' then
    return new;
  end if;
  select * into t from public.comandas_totais where id = new.id;
  if t.subtotal <= 0 then
    raise exception 'Comanda sem itens não pode ser fechada.'
      using errcode = 'check_violation';
  end if;
  if t.falta > 0.005 then
    raise exception 'Ainda faltam % para fechar esta comanda.',
      public.reais(t.falta) using errcode = 'check_violation';
  end if;
  if new.fechada_em is null then new.fechada_em := now(); end if;
  return new;
end $$;
drop trigger if exists tg_fechar_comanda on public.comandas;
create trigger tg_fechar_comanda
  before update of status on public.comandas
  for each row execute function public.tg_fechar_comanda();
revoke all on function public.conferir_desconto(uuid) from public, anon, authenticated;
revoke all on function public.reais(numeric) from public;
grant execute on function public.reais(numeric) to anon, authenticated;

alter table public.servicos_profissionais
  add column if not exists id uuid not null default gen_random_uuid();
create unique index if not exists ux_sp_id on public.servicos_profissionais(id);
alter table public.servicos_profissionais
  add column if not exists comissao_pct numeric(5,2)
    check (comissao_pct between 0 and 100);
alter table public.servicos_profissionais
  add column if not exists comissao_fixa numeric(10,2)
    check (comissao_fixa >= 0);
alter table public.servicos
  add column if not exists comissao_fixa numeric(10,2)
    check (comissao_fixa >= 0);
alter table public.produtos
  add column if not exists comissao_fixa numeric(10,2)
    check (comissao_fixa >= 0);
alter table public.profissionais
  add column if not exists comissao_fixa numeric(10,2)
    check (comissao_fixa >= 0);
alter table public.comanda_itens
  add column if not exists comissao_fixa numeric(10,2) not null default 0
    check (comissao_fixa >= 0);
comment on column public.comanda_itens.comissao_pct is
  'Congelada pelo gatilho no lançamento. NÃO é o que o navegador mandou.';
comment on column public.comanda_itens.comissao_fixa is
  'Por unidade: 2 itens a R$ 5 fixos = R$ 10. Congelada junto com a pct.';
alter table public.saloes
  add column if not exists comissao_sobre text not null default 'bruto'
    check (comissao_sobre in ('bruto','liquido'));
alter table public.saloes
  add column if not exists comissao_regra_desde date;
comment on column public.saloes.comissao_regra_desde is
  'A regra vale para comanda aberta a partir daqui. Nulo = nunca virou.';
alter table public.comandas
  add column if not exists comissao_sobre text not null default 'bruto'
    check (comissao_sobre in ('bruto','liquido'));
create or replace function public.comissao_de(
  p_tipo text, p_servico uuid, p_produto uuid, p_profissional uuid,
  out pct numeric, out fixa numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if p_tipo = 'servico' and p_servico is not null and p_profissional is not null then
    select sp.comissao_pct, sp.comissao_fixa into pct, fixa
      from public.servicos_profissionais sp
     where sp.servico_id = p_servico and sp.profissional_id = p_profissional
       and (sp.comissao_pct is not null or sp.comissao_fixa is not null);
    if found then
      return;
    end if;
  end if;
  if p_tipo = 'servico' and p_servico is not null then
    select sv.comissao_pct, sv.comissao_fixa into pct, fixa
      from public.servicos sv
     where sv.id = p_servico
       and (sv.comissao_pct is not null or sv.comissao_fixa is not null);
    if found then
      return;
    end if;
  elsif p_tipo = 'produto' and p_produto is not null then
    select pd.comissao_pct, pd.comissao_fixa into pct, fixa
      from public.produtos pd
     where pd.id = p_produto;
    if found then
      return;
    end if;
  end if;
  if p_profissional is not null then
    select pr.comissao_pct, pr.comissao_fixa into pct, fixa
      from public.profissionais pr
     where pr.id = p_profissional;
    if found then
      return;
    end if;
  end if;
  pct := 0; fixa := 0;
end $$;
comment on function public.comissao_de(text, uuid, uuid, uuid) is
  'A escada: par, catálogo, pessoa, zero. Não aceita taxa por parâmetro.';
revoke all on function public.comissao_de(text, uuid, uuid, uuid)
  from public, anon, authenticated;
create or replace function public.tg_item_comissao() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  t record;
begin
  if tg_op = 'UPDATE'
     and new.tipo is not distinct from old.tipo
     and new.servico_id is not distinct from old.servico_id
     and new.produto_id is not distinct from old.produto_id
     and new.profissional_id is not distinct from old.profissional_id then
    new.comissao_pct  := old.comissao_pct;
    new.comissao_fixa := old.comissao_fixa;
    return new;
  end if;
  select * into t from public.comissao_de(
    new.tipo, new.servico_id, new.produto_id, new.profissional_id);
  new.comissao_pct  := coalesce(t.pct, 0);
  new.comissao_fixa := coalesce(t.fixa, 0);
  return new;
end $$;
drop trigger if exists tg_item_comissao on public.comanda_itens;
create trigger tg_item_comissao
  before insert or update on public.comanda_itens
  for each row execute function public.tg_item_comissao();
create or replace function public.tg_comanda_regra() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_sobre text;
  v_desde date;
  v_fuso  text;
begin
  select coalesce(s.comissao_sobre, 'bruto'), s.comissao_regra_desde,
         coalesce(s.fuso, 'America/Sao_Paulo')
    into v_sobre, v_desde, v_fuso
    from public.saloes s where s.id = new.salao_id;
  if v_desde is null
     or (new.aberta_em at time zone v_fuso)::date < v_desde then
    new.comissao_sobre := 'bruto';
  else
    new.comissao_sobre := v_sobre;
  end if;
  return new;
end $$;
drop trigger if exists tg_comanda_regra on public.comandas;
create trigger tg_comanda_regra
  before insert on public.comandas
  for each row execute function public.tg_comanda_regra();
drop view if exists public.comandas_totais;
drop view if exists public.comanda_itens_calculados;
alter table public.comanda_itens drop column if exists comissao_valor;
create view public.comanda_itens_calculados
with (security_invoker = true) as
  select i.id, i.comanda_id, i.tipo, i.servico_id, i.produto_id, i.descricao,
         i.qtd, i.preco_unit, i.profissional_id,
         i.comissao_pct, i.comissao_fixa, i.total,
         b.base_comissao,
         round(b.base_comissao * i.comissao_pct / 100, 2)
           + round(i.qtd * i.comissao_fixa, 2) as comissao_valor
    from public.comanda_itens i
    join public.comandas c on c.id = i.comanda_id
    cross join lateral (
      select case
               when c.comissao_sobre = 'liquido' and c.desconto > 0 and s.sub > 0
               then i.total - round(c.desconto * i.total / s.sub, 2)
               else i.total
             end as base_comissao
        from (select coalesce(sum(x.total), 0) as sub
                from public.comanda_itens x
               where x.comanda_id = i.comanda_id) s
    ) b;
comment on view public.comanda_itens_calculados is
  'O único lugar que calcula comissão. Relatório, totais e tela leem daqui.';
grant select on public.comanda_itens_calculados to authenticated;
create view public.comandas_totais
with (security_invoker = true) as
  select c.id,
         c.salao_id,
         c.cliente_id,
         c.agendamento_id,
         c.numero,
         c.status,
         c.aberta_em,
         c.fechada_em,
         c.comissao_sobre,
         coalesce(i.subtotal, 0)                        as subtotal,
         c.desconto,
         c.acrescimo,
         coalesce(i.subtotal, 0) - c.desconto + c.acrescimo as total,
         coalesce(i.comissao, 0)                        as comissao_total,
         coalesce(p.pago, 0)                            as pago,
         coalesce(i.subtotal, 0) - c.desconto + c.acrescimo
           - coalesce(p.pago, 0)                        as falta,
         case
           when c.status = 'cancelada' then 'cancelado'
           when coalesce(p.pago, 0) = 0 then 'pendente'
           when coalesce(p.pago, 0)
                >= coalesce(i.subtotal, 0) - c.desconto + c.acrescimo
             then 'pago'
           else 'parcial'
         end                                            as situacao
    from public.comandas c
    left join (select k.comanda_id,
                      sum(k.total)          as subtotal,
                      sum(k.comissao_valor) as comissao
                 from public.comanda_itens_calculados k
                group by k.comanda_id) i on i.comanda_id = c.id
    left join (select g.comanda_id, sum(g.valor) as pago
                 from public.pagamentos g
                group by g.comanda_id) p on p.comanda_id = c.id;
grant select on public.comandas_totais to authenticated;

create table if not exists public.caixas (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  aberto_em     timestamptz not null default now(),
  aberto_por    uuid references public.perfis(id) on delete set null,
  valor_abertura numeric(10,2) not null default 0 check (valor_abertura >= 0),
  fechado_em    timestamptz,
  fechado_por   uuid references public.perfis(id) on delete set null,
  valor_contado numeric(10,2) check (valor_contado >= 0),
  observacao    text,
  check ( (fechado_em is null and valor_contado is null)
       or (fechado_em is not null and valor_contado is not null) )
);
create index if not exists ix_caixa_salao
  on public.caixas(salao_id, aberto_em desc);
create unique index if not exists ux_caixa_aberto
  on public.caixas(salao_id) where (fechado_em is null);
alter table public.caixas enable row level security;
alter table public.caixas force row level security;
drop policy if exists caixa_ver on public.caixas;
create policy caixa_ver on public.caixas for select to authenticated
  using ( public.ve_agenda_toda(salao_id) );
drop policy if exists caixa_gerir on public.caixas;
create policy caixa_gerir on public.caixas for all to authenticated
  using ( public.ve_agenda_toda(salao_id) )
  with check ( public.ve_agenda_toda(salao_id) );
revoke all on public.caixas from anon;
grant select, insert, update on public.caixas to authenticated;
create or replace function public.tg_caixa_do_plano() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.exigir_recurso(new.salao_id, 'caixa', 'O caixa');
  return new;
end $$;
drop trigger if exists tg_caixa_do_plano on public.caixas;
create trigger tg_caixa_do_plano before insert on public.caixas
  for each row execute function public.tg_caixa_do_plano();
create table if not exists public.caixa_movimentos (
  id         uuid primary key default gen_random_uuid(),
  caixa_id   uuid not null references public.caixas(id) on delete cascade,
  salao_id   uuid not null references public.saloes(id) on delete cascade,
  tipo       text not null check (tipo in ('sangria','suprimento')),
  valor      numeric(10,2) not null check (valor > 0),
  motivo     text not null check (length(btrim(motivo)) >= 3),
  quem       uuid references public.perfis(id) on delete set null,
  criado_em  timestamptz not null default now()
);
create index if not exists ix_mov_caixa on public.caixa_movimentos(caixa_id);
alter table public.caixa_movimentos enable row level security;
alter table public.caixa_movimentos force row level security;
drop policy if exists mov_gerir on public.caixa_movimentos;
create policy mov_gerir on public.caixa_movimentos for all to authenticated
  using ( public.ve_agenda_toda(salao_id) )
  with check ( public.ve_agenda_toda(salao_id) );
revoke all on public.caixa_movimentos from anon;
grant select, insert on public.caixa_movimentos to authenticated;
create or replace function public.tg_mov_caixa_aberto() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.caixas c
              where c.id = new.caixa_id and c.fechado_em is not null) then
    raise exception 'Este caixa já foi fechado. Abra o caixa do dia para lançar.'
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
drop trigger if exists tg_mov_caixa_aberto on public.caixa_movimentos;
create trigger tg_mov_caixa_aberto
  before insert on public.caixa_movimentos
  for each row execute function public.tg_mov_caixa_aberto();
alter table public.pagamentos
  add column if not exists caixa_id uuid
  references public.caixas(id) on delete set null;
create index if not exists ix_pgto_caixa on public.pagamentos(caixa_id);
create or replace function public.tg_pagamento_caixa() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_salao uuid;
begin
  if new.caixa_id is not null then
    return new;
  end if;
  select c.salao_id into v_salao from public.comandas c where c.id = new.comanda_id;
  select k.id into new.caixa_id
    from public.caixas k
   where k.salao_id = v_salao and k.fechado_em is null
   limit 1;
  return new;
end $$;
drop trigger if exists tg_pagamento_caixa on public.pagamentos;
create trigger tg_pagamento_caixa
  before insert on public.pagamentos
  for each row execute function public.tg_pagamento_caixa();
create table if not exists public.estornos (
  id           uuid primary key default gen_random_uuid(),
  pagamento_id uuid not null references public.pagamentos(id) on delete cascade,
  salao_id     uuid not null references public.saloes(id) on delete cascade,
  valor        numeric(10,2) not null check (valor > 0),
  motivo       text not null check (length(btrim(motivo)) >= 3),
  quem         uuid references public.perfis(id) on delete set null,
  criado_em    timestamptz not null default now()
);
create index if not exists ix_estorno_pgto on public.estornos(pagamento_id);
alter table public.estornos
  add column if not exists caixa_id uuid references public.caixas(id) on delete set null;
update public.estornos e
   set caixa_id = p.caixa_id
  from public.pagamentos p
 where p.id = e.pagamento_id and e.caixa_id is null and p.caixa_id is not null;
create index if not exists ix_estorno_caixa on public.estornos(caixa_id);
alter table public.estornos enable row level security;
alter table public.estornos force row level security;
drop policy if exists estorno_gerir on public.estornos;
create policy estorno_gerir on public.estornos for all to authenticated
  using ( public.ve_agenda_toda(salao_id) )
  with check ( public.ve_agenda_toda(salao_id) );
revoke all on public.estornos from anon;
grant select, insert on public.estornos to authenticated;
create or replace function public.tg_estorno_cabe() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_valor  numeric;
  v_ja     numeric;
  v_status text;
  v_salao  uuid;
  v_caixa  uuid;
begin
  select p.valor, c.status, c.salao_id, p.caixa_id
    into v_valor, v_status, v_salao, v_caixa
    from public.pagamentos p
    join public.comandas c on c.id = p.comanda_id
   where p.id = new.pagamento_id;
  if v_valor is null then
    raise exception 'Pagamento não encontrado.' using errcode = 'no_data_found';
  end if;
  new.salao_id := v_salao;
  select k.id into new.caixa_id
    from public.caixas k
   where k.salao_id = v_salao and k.fechado_em is null
   limit 1;
  if new.caixa_id is null then new.caixa_id := v_caixa; end if;
  if v_status = 'fechada' then
    raise exception 'Reabra a comanda antes de estornar este pagamento.'
      using errcode = 'check_violation';
  end if;
  if v_status = 'cancelada' then
    raise exception 'Esta comanda foi cancelada.' using errcode = 'check_violation';
  end if;
  select coalesce(sum(e.valor), 0) into v_ja
    from public.estornos e where e.pagamento_id = new.pagamento_id;
  if new.valor > v_valor - v_ja + 0.005 then
    raise exception 'Estorno de % maior que o disponível neste pagamento: %.',
      public.reais(new.valor), public.reais(v_valor - v_ja)
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
drop trigger if exists tg_estorno_cabe on public.estornos;
create trigger tg_estorno_cabe
  before insert on public.estornos
  for each row execute function public.tg_estorno_cabe();
drop view if exists public.comandas_totais;
create view public.comandas_totais
with (security_invoker = true) as
  select c.id,
         c.salao_id,
         c.cliente_id,
         c.agendamento_id,
         c.numero,
         c.status,
         c.aberta_em,
         c.fechada_em,
         c.comissao_sobre,
         coalesce(i.subtotal, 0)                        as subtotal,
         c.desconto,
         c.acrescimo,
         coalesce(i.subtotal, 0) - c.desconto + c.acrescimo as total,
         coalesce(i.comissao, 0)                        as comissao_total,
         coalesce(p.pago, 0)                            as pago,
         coalesce(p.estornado, 0)                       as estornado,
         coalesce(i.subtotal, 0) - c.desconto + c.acrescimo
           - coalesce(p.pago, 0)                        as falta,
         case
           when c.status = 'cancelada' then 'cancelado'
           when coalesce(p.pago, 0) = 0 then 'pendente'
           when coalesce(p.pago, 0)
                >= coalesce(i.subtotal, 0) - c.desconto + c.acrescimo
             then 'pago'
           else 'parcial'
         end                                            as situacao
    from public.comandas c
    left join (select k.comanda_id,
                      sum(k.total)          as subtotal,
                      sum(k.comissao_valor) as comissao
                 from public.comanda_itens_calculados k
                group by k.comanda_id) i on i.comanda_id = c.id
    left join (select g.comanda_id,
                      sum(g.valor) - coalesce(sum(e.estornado), 0) as pago,
                      coalesce(sum(e.estornado), 0)                as estornado
                 from public.pagamentos g
                 left join (select x.pagamento_id, sum(x.valor) as estornado
                              from public.estornos x
                             group by x.pagamento_id) e
                        on e.pagamento_id = g.id
                group by g.comanda_id) p on p.comanda_id = c.id;
grant select on public.comandas_totais to authenticated;
create or replace function public.tg_pagamento_cabe()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_total numeric(10,2);
  v_pago  numeric(10,2);
begin
  select t.total into v_total from public.comandas_totais t where t.id = new.comanda_id;
  select coalesce(sum(p.valor), 0) - coalesce(sum(e.estornado), 0)
    into v_pago
    from public.pagamentos p
    left join (select x.pagamento_id, sum(x.valor) as estornado
                 from public.estornos x group by x.pagamento_id) e
           on e.pagamento_id = p.id
   where p.comanda_id = new.comanda_id
     and (tg_op = 'INSERT' or p.id <> new.id);
  if v_total is null then
    raise exception 'Comanda não encontrada.' using errcode = 'check_violation';
  end if;
  if v_pago + new.valor > v_total + 0.005 then
    raise exception
      'Pagamento de % excede o que falta nesta comanda: %.',
      public.reais(new.valor), public.reais(greatest(v_total - v_pago, 0))
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
create or replace function public.conferir_caixa(p_caixa uuid)
returns jsonb language plpgsql stable security definer
set search_path = public as $$
declare
  k         public.caixas%rowtype;
  v_dinheiro numeric;
  v_sangria  numeric;
  v_suprim   numeric;
  v_esperado numeric;
begin
  select * into k from public.caixas where id = p_caixa;
  if k.id is null then
    raise exception 'Caixa não encontrado.' using errcode = 'no_data_found';
  end if;
  if not public.ve_agenda_toda(k.salao_id) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  select (select coalesce(sum(g.valor), 0) from public.pagamentos g
           where g.caixa_id = p_caixa and g.forma = 'dinheiro')
       - (select coalesce(sum(x.valor), 0) from public.estornos x
            join public.pagamentos g on g.id = x.pagamento_id
           where coalesce(x.caixa_id, g.caixa_id) = p_caixa and g.forma = 'dinheiro')
       + (select coalesce(sum(r.valor), 0) from public.crediario_recebimentos r
           where r.caixa_id = p_caixa and r.forma = 'dinheiro' and r.desfeito_em is null)
    into v_dinheiro;
  select coalesce(sum(m.valor) filter (where m.tipo = 'sangria'), 0),
         coalesce(sum(m.valor) filter (where m.tipo = 'suprimento'), 0)
    into v_sangria, v_suprim
    from public.caixa_movimentos m where m.caixa_id = p_caixa;
  v_esperado := k.valor_abertura + v_dinheiro + v_suprim - v_sangria;
  return jsonb_build_object(
    'id',            k.id,
    'abertoEm',      k.aberto_em,
    'fechadoEm',     k.fechado_em,
    'valorAbertura', k.valor_abertura,
    'dinheiro',      v_dinheiro,
    'suprimentos',   v_suprim,
    'sangrias',      v_sangria,
    'esperado',      v_esperado,
    'contado',       k.valor_contado,
    'diferenca',     case when k.valor_contado is null then null
                          else round(k.valor_contado - v_esperado, 2) end,
    'outrosMeios', coalesce((
      select jsonb_agg(jsonb_build_object('forma', y.forma, 'valor', y.valor)
                       order by y.valor desc)
        from (select z.forma, round(sum(z.valor), 2) as valor
                from (select g.forma, g.valor
                        from public.pagamentos g
                       where g.caixa_id = p_caixa and g.forma not in ('dinheiro', 'crediario')
                      union all
                      select r.forma, r.valor
                        from public.crediario_recebimentos r
                       where r.caixa_id = p_caixa and r.forma <> 'dinheiro' and r.desfeito_em is null
                      union all
                      select g.forma, -x.valor
                        from public.estornos x
                        join public.pagamentos g on g.id = x.pagamento_id
                       where coalesce(x.caixa_id, g.caixa_id) = p_caixa
                         and g.forma not in ('dinheiro', 'crediario')) z
               group by z.forma) y), '[]'::jsonb),
    'movimentos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'tipo', m.tipo, 'valor', m.valor, 'motivo', m.motivo,
               'criadoEm', m.criado_em) order by m.criado_em)
        from public.caixa_movimentos m where m.caixa_id = p_caixa), '[]'::jsonb),
    'crediarioRecebido', (select coalesce(sum(r.valor), 0) from public.crediario_recebimentos r
                           where r.caixa_id = p_caixa and r.desfeito_em is null)
  );
end $$;
revoke all on function public.conferir_caixa(uuid) from public, anon;
grant execute on function public.conferir_caixa(uuid) to authenticated;
create or replace function public.fechar_caixa(
  p_caixa uuid, p_contado numeric, p_observacao text default null)
returns jsonb language plpgsql security definer
set search_path = public as $$
declare k public.caixas%rowtype;
begin
  select * into k from public.caixas where id = p_caixa;
  if k.id is null then
    raise exception 'Caixa não encontrado.' using errcode = 'no_data_found';
  end if;
  if not public.ve_agenda_toda(k.salao_id) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  if k.fechado_em is not null then
    raise exception 'Este caixa já foi fechado.' using errcode = 'check_violation';
  end if;
  if p_contado is null or p_contado < 0 then
    raise exception 'Informe quanto tem na gaveta.' using errcode = 'check_violation';
  end if;
  update public.caixas
     set fechado_em = now(), fechado_por = auth.uid(),
         valor_contado = p_contado,
         observacao = coalesce(p_observacao, observacao)
   where id = p_caixa;
  return public.conferir_caixa(p_caixa);
end $$;
revoke all on function public.fechar_caixa(uuid, numeric, text) from public, anon;
grant execute on function public.fechar_caixa(uuid, numeric, text) to authenticated;

create or replace function public.painel_hoje(
  p_salao uuid, p_dia date default null)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso  text;
  v_hoje  date;
  v_ini   timestamptz;
  v_fim   timestamptz;
  v_ini_o timestamptz;
  v_fim_o timestamptz;
  v_caixa uuid;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  select fuso into v_fuso from public.saloes where id = p_salao;
  if not found then
    raise exception 'Restaurante não encontrado.' using errcode = 'no_data_found';
  end if;
  v_fuso := coalesce(v_fuso, 'America/Sao_Paulo');
  v_hoje := coalesce(p_dia, (now() at time zone v_fuso)::date);
  v_ini   := (v_hoje::timestamp) at time zone v_fuso;
  v_fim   := ((v_hoje + 1)::timestamp) at time zone v_fuso;
  v_fim_o := v_ini;
  v_ini_o := v_ini - interval '1 day';
  select k.id into v_caixa
    from public.caixas k
   where k.salao_id = p_salao and k.fechado_em is null
   limit 1;
  return jsonb_build_object(
    'dia',  v_hoje,
    'fuso', v_fuso,
    'agenda', (
      select jsonb_build_object(
        'total',     count(*),
        'aguardando', count(*) filter (where a.status in ('pendente','confirmado')),
        'atendendo', count(*) filter (where a.status = 'em_atendimento'),
        'concluidos', count(*) filter (where a.status = 'concluido'),
        'faltas',    count(*) filter (where a.status = 'faltou'),
        'cancelados', count(*) filter (where a.status = 'cancelado'))
        from public.agendamentos a
       where a.salao_id = p_salao
         and a.arquivado_em is null
         and a.inicio >= v_ini and a.inicio < v_fim),
    'dinheiro', (
      select jsonb_build_object(
        'faturamento', coalesce(round(sum(t.total) filter (
                         where c.status = 'fechada'), 2), 0),
        'comandas',    count(*) filter (where c.status = 'fechada'),
        'ticket',      case when count(*) filter (where c.status = 'fechada') > 0
                            then round(sum(t.total) filter (where c.status = 'fechada')
                                       / count(*) filter (where c.status = 'fechada'), 2)
                            else 0 end,
        'comissoes',   coalesce(round(sum(t.comissao_total * public.fator_a_vista(c.id)) filter (
                         where c.status = 'fechada'), 2), 0)
                       + coalesce((select round(sum(pk.comissao), 2)
                                     from public.pacote_comissoes pk
                                    where pk.salao_id = p_salao
                                      and pk.atendida_em >= v_ini and pk.atendida_em < v_fim), 0)
                       + coalesce((select round(sum(cc.comissao), 2)
                                     from public.crediario_comissoes(p_salao, v_ini, v_fim) cc), 0),
        'estornado',   coalesce(round(sum(t.estornado) filter (
                         where c.status = 'fechada'), 2), 0))
        from public.comandas c
        join public.comandas_totais t on t.id = c.id
       where c.salao_id = p_salao
         and c.fechada_em >= v_ini and c.fechada_em < v_fim),
    'aReceber', coalesce((
      select round(sum(t.falta), 2)
        from public.comandas c
        join public.comandas_totais t on t.id = c.id
       where c.salao_id = p_salao
         and c.status = 'aberta'
         and t.falta > 0), 0),
    'ontem', (
      select jsonb_build_object(
        'faturamento', coalesce(round(sum(t.total), 2), 0),
        'comandas',    count(*))
        from public.comandas c
        join public.comandas_totais t on t.id = c.id
       where c.salao_id = p_salao and c.status = 'fechada'
         and c.fechada_em >= v_ini_o and c.fechada_em < v_fim_o),
    'caixa', case when v_caixa is null then null
                  else public.conferir_caixa(v_caixa) end,
    'proximos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'inicio', x.inicio, 'cliente', x.cliente,
               'profissional', x.profissional, 'status', x.status)
             order by x.inicio)
        from (select a.inicio, a.status,
                     coalesce(cl.nome, a.atendido_nome, 'sem nome') as cliente,
                     coalesce(pr.apelido, pr.nome, '—')             as profissional
                from public.agendamentos a
                left join public.clientes cl on cl.id = a.cliente_id
                left join public.profissionais pr on pr.id = a.profissional_id
               where a.salao_id = p_salao
                 and a.arquivado_em is null
                 and a.status in ('pendente','confirmado','em_atendimento')
                 and a.inicio >= greatest(v_ini, now())
                 and a.inicio < v_fim
               order by a.inicio
               limit 6) x), '[]'::jsonb)
  );
end $$;
comment on function public.painel_hoje(uuid, date) is
  'O dia do restaurante num jsonb só: agenda, dinheiro, gaveta e quem ainda vem.';
revoke all on function public.painel_hoje(uuid, date) from public, anon;
grant execute on function public.painel_hoje(uuid, date) to authenticated;

create or replace function public.teto_online_pct(p_salao uuid)
returns int language sql stable set search_path = public as $$
  select greatest(10, least(100,
    coalesce((select (cfg->>'tetoOnlinePct')::int from public.saloes
               where id = p_salao and cfg->>'tetoOnlinePct' ~ '^[0-9]+$'), 70)))
$$;
create or replace function public.teto_online_rajada(p_salao uuid)
returns int language sql stable set search_path = public as $$
  select greatest(1, least(100,
    coalesce((select (cfg->>'tetoOnlineRajada')::int from public.saloes
               where id = p_salao and cfg->>'tetoOnlineRajada' ~ '^[0-9]+$'), 10)))
$$;
create or replace function public.minutos_online_no_dia(
  p_profissional uuid, p_data date)
returns int language sql stable security definer set search_path = public as $$
  select coalesce(sum(
           extract(epoch from (a.fim - a.inicio)) / 60), 0)::int
    from public.agendamentos a
    join public.profissionais p on p.id = a.profissional_id
    join public.saloes s        on s.id = p.salao_id
   where a.profissional_id = p_profissional
     and a.origem = 'online'
     and a.arquivado_em is null
     and a.status in ('pendente','confirmado','em_atendimento','concluido')
     and (a.inicio at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date = p_data
$$;
create or replace function public.minutos_de_jornada(
  p_profissional uuid, p_data date)
returns int language sql stable security definer set search_path = public as $$
  select coalesce(sum(extract(epoch from (j.fim - j.inicio)) / 60), 0)::int
    from public.jornada_costurada(p_profissional, p_data) j
$$;
create or replace function public.rajada_online(p_salao uuid)
returns int language sql stable security definer set search_path = public as $$
  select count(*)::int
    from public.agendamentos a
    join public.clientes c on c.id = a.cliente_id
   where a.salao_id = p_salao
     and a.origem = 'online'
     and a.criado_em > now() - interval '10 minutes'
     and c.criado_em > now() - interval '24 hours'
$$;
revoke all on function public.minutos_online_no_dia(uuid, date) from public, anon;
revoke all on function public.minutos_de_jornada(uuid, date)    from public, anon;
revoke all on function public.rajada_online(uuid)               from public, anon;
grant execute on function public.minutos_online_no_dia(uuid, date) to authenticated;
grant execute on function public.minutos_de_jornada(uuid, date)    to authenticated;
grant execute on function public.rajada_online(uuid)               to authenticated;
create or replace function public.porque_nao_agenda(
  p_profissional uuid, p_data date, p_servicos uuid[])
returns text language plpgsql stable security definer set search_path = public as $$
declare
  v_salao   uuid;
  v_hoje    date;
  v_jornada int;
  v_online  int;
  v_pedido  int;
begin
  if p_servicos is null or cardinality(p_servicos) = 0 then
    return 'Escolha pelo menos um serviço.';
  end if;
  select p.salao_id into v_salao
    from public.profissionais p
    join public.saloes sa on sa.id = p.salao_id
   where p.id = p_profissional
     and p.ativo and p.aceita_online
     and sa.status = 'ativo';
  if v_salao is null then
    return 'Este profissional não está atendendo pela agenda online.';
  end if;
  if not public.profissional_na_cota(p_profissional) then
    return 'Este profissional não está atendendo pela agenda online.';
  end if;
  if not public.recurso_bool(v_salao, 'agenda_online') then
    return 'Este restaurante não está aceitando marcação pela internet.';
  end if;
  if exists (
    select 1 from unnest(p_servicos) as pedido(id)
     where not exists (
       select 1 from public.servicos s
        where s.id = pedido.id and s.salao_id = v_salao
          and s.ativo and s.aceita_online))
  then
    return 'Um dos serviços escolhidos não está disponível.';
  end if;
  if not public.profissional_faz(p_profissional, p_servicos) then
    return 'Este profissional não faz todos os serviços escolhidos.';
  end if;
  v_hoje := public.hoje_no_salao(v_salao);
  if p_data < v_hoje then
    return 'Essa data já passou.';
  end if;
  if p_data > v_hoje + public.dias_liberados(v_salao) then
    return format('A agenda está liberada até %s.',
                  to_char(v_hoje + public.dias_liberados(v_salao), 'DD/MM/YYYY'));
  end if;
  v_jornada := public.minutos_de_jornada(p_profissional, p_data);
  if v_jornada > 0 then
    v_online := public.minutos_online_no_dia(p_profissional, p_data);
    v_pedido := public.duracao_dos_servicos(p_profissional, p_servicos);
    if (v_online + v_pedido) * 100 > v_jornada * public.teto_online_pct(v_salao) then
      return 'Este dia já está quase todo marcado. '
          || 'Chame o restaurante no WhatsApp que a gente encaixa você.';
    end if;
  end if;
  if public.rajada_online(v_salao) >= public.teto_online_rajada(v_salao) then
    return 'A marcação pela internet está congestionada agora. '
        || 'Tente daqui a pouco, ou chame o restaurante no WhatsApp.';
  end if;
  return null;
end $$;
comment on function public.teto_online_pct(uuid) is
  'Quanto da jornada de um profissional o link pode ocupar num dia. cfg.tetoOnlinePct, padrão 70.';
comment on function public.teto_online_rajada(uuid) is
  'Quantas pessoas NOVAS o link aceita no restaurante em 10 minutos. cfg.tetoOnlineRajada, padrão 10.';

create or replace function public.travar_agenda(p_salao uuid)
returns void language sql set search_path = public as $$
  select pg_advisory_xact_lock(hashtext(p_salao::text))
$$;
revoke all on function public.travar_agenda(uuid) from public, anon, authenticated;
create or replace function public.checar_bloqueio_agendamento()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  motivo_conflito text;
begin
  if new.status not in ('pendente','confirmado','em_atendimento','concluido')
     or new.arquivado_em is not null then
    return new;
  end if;
  perform public.travar_agenda(new.salao_id);
  select coalesce(b.motivo, 'bloqueado') into motivo_conflito
    from public.bloqueios b
   where b.salao_id = new.salao_id
     and (b.profissional_id = new.profissional_id or b.profissional_id is null)
     and tstzrange(b.inicio, b.fim, '[)') && tstzrange(new.inicio, new.fim, '[)')
   limit 1;
  if motivo_conflito is not null then
    raise exception 'Horário indisponível: %', motivo_conflito
      using errcode = 'exclusion_violation';
  end if;
  return new;
end $$;
create or replace function public.checar_agendamento_bloqueio()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  n int;
begin
  perform public.travar_agenda(new.salao_id);
  select count(*) into n
    from public.agendamentos a
   where a.salao_id = new.salao_id
     and (new.profissional_id is null or a.profissional_id = new.profissional_id)
     and a.status in ('pendente','confirmado','em_atendimento','concluido')
     and a.arquivado_em is null
     and tstzrange(a.inicio, a.fim, '[)') && tstzrange(new.inicio, new.fim, '[)');
  if n > 0 then
    raise exception
      'Existe atendimento marcado nesse período (% no total). Remarque antes de bloquear.', n
      using errcode = 'exclusion_violation';
  end if;
  return new;
end $$;
create or replace function public.checar_cabe_agendamento()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.status not in ('pendente','confirmado','em_atendimento','concluido')
     or new.arquivado_em is not null then
    return new;
  end if;
  if tg_op = 'UPDATE'
     and new.inicio = old.inicio
     and new.fim = old.fim
     and new.profissional_id = old.profissional_id then
    return new;
  end if;
  if new.encaixe then
    return new;
  end if;
  perform public.travar_agenda(new.salao_id);
  if public.ha_choque(new.profissional_id, new.inicio, new.fim, new.id)
     is not null then
    raise exception 'Esse horário já está ocupado.'
      using errcode = 'exclusion_violation';
  end if;
  if public.ha_bloqueio(new.profissional_id, new.inicio, new.fim)
     is not null then
    raise exception 'Esse horário está bloqueado na agenda.'
      using errcode = 'check_violation';
  end if;
  if not public.cabe_na_jornada(new.profissional_id, new.inicio, new.fim) then
    raise exception 'Fora da jornada de trabalho deste profissional.'
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
comment on function public.travar_agenda(uuid) is
  'Trava consultiva por restaurante, até o fim da transação. Bloqueio e atendimento não se cruzam.';

alter table public.profissionais
  add column if not exists telefone text;
alter table public.profissionais
  add column if not exists notif_novo boolean not null default true;
alter table public.profissionais
  add column if not exists notif_resumo boolean not null default true;
alter table public.profissionais
  add column if not exists notif_lembrete boolean not null default true;
create or replace function public.notif_liga(p_salao uuid, p_chave text,
                                             p_padrao boolean default true)
returns boolean language sql stable set search_path = public as $$
  select coalesce(
    (select (cfg->>p_chave)::boolean from public.saloes
      where id = p_salao and cfg->>p_chave in ('true','false')),
    p_padrao)
$$;
create or replace function public.notif_num(p_salao uuid, p_chave text,
                                            p_padrao int)
returns int language sql stable set search_path = public as $$
  select coalesce(
    (select (cfg->>p_chave)::int from public.saloes
      where id = p_salao and cfg->>p_chave ~ '^[0-9]+$'),
    p_padrao)
$$;
create or replace function public.lembrete_minutos(p_salao uuid)
returns int language sql stable set search_path = public as $$
  select case when public.notif_liga(p_salao, 'notifLembrete', true)
              then greatest(0, least(1440,
                     public.notif_num(p_salao, 'notifLembreteMin', 120)))
              else 0 end
$$;
create table if not exists public.notificacoes (
  id              uuid primary key default gen_random_uuid(),
  salao_id        uuid not null references public.saloes(id) on delete cascade,
  tipo            text not null
                  check (tipo in ('confirmacao','lembrete','resumo','novo',
                                  'lembrete_equipe')),
  destino         text not null,
  cliente_id      uuid references public.clientes(id) on delete set null,
  profissional_id uuid references public.profissionais(id) on delete set null,
  agendamento_id  uuid references public.agendamentos(id) on delete cascade,
  quando          timestamptz not null,
  corpo           text not null,
  status          text not null default 'pendente'
                  check (status in ('pendente','enviando','enviado',
                                    'entregue','lido','falhou','cancelado')),
  tentativas      smallint not null default 0 check (tentativas >= 0),
  proxima_em      timestamptz,
  enviado_em      timestamptz,
  erro_codigo     text,
  erro_msg        text,
  wam_id          text,
  motivo          text,
  chave           text not null,
  criado_em       timestamptz not null default now()
);
alter table public.notificacoes drop constraint if exists notificacoes_tipo_check;
alter table public.notificacoes add constraint notificacoes_tipo_check
  check (tipo in ('confirmacao','lembrete','resumo','novo','lembrete_equipe',
                  'pedido_novo','pedido_confirmado','pedido_a_caminho',
                  'pedido_pronto','pedido_cancelado',
                  'pacote_renovar','pacote_pagamento','pacote_agenda'));
create unique index if not exists ux_notif_chave
  on public.notificacoes(salao_id, chave);
create index if not exists ix_notif_fila
  on public.notificacoes(quando)
  where status = 'pendente';
create index if not exists ix_notif_salao
  on public.notificacoes(salao_id, criado_em desc);
create index if not exists ix_notif_cliente
  on public.notificacoes(cliente_id, criado_em desc);
create index if not exists ix_notif_wam
  on public.notificacoes(wam_id)
  where wam_id is not null;
alter table public.notificacoes enable row level security;
alter table public.notificacoes force row level security;
drop policy if exists notif_ler on public.notificacoes;
create policy notif_ler on public.notificacoes for select to authenticated
  using ( public.ve_agenda_toda(salao_id)
          or profissional_id = public.meu_profissional_id(salao_id) );
revoke all on public.notificacoes from anon, authenticated;
grant select on public.notificacoes to authenticated;
create or replace function public.pecas_agendamento(p_agendamento uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  a public.agendamentos%rowtype;
  v_fuso text; v_casa text; v_cli text; v_prof text; v_serv text;
  v_linhas int; v_soma numeric; v_total numeric; v_pacote boolean;
  v_pacote_a_pagar boolean := false; v_pc_valor numeric; v_pc_forma text; v_pc_pago boolean;
begin
  select * into a from public.agendamentos where id = p_agendamento;
  if a.id is null then return null; end if;
  select count(*), coalesce(sum(asv.preco), 0) into v_linhas, v_soma
    from public.agendamento_servicos asv where asv.agendamento_id = a.id;
  v_pacote := to_jsonb(a)->>'pacote_cliente_id' is not null;
  if v_pacote then
    select coalesce((to_jsonb(pc)->>'valor')::numeric, 0),
           to_jsonb(pc)->>'forma_pagamento',
           to_jsonb(pc)->>'pago_em' is not null
      into v_pc_valor, v_pc_forma, v_pc_pago
      from public.pacote_clientes pc
     where pc.id = (to_jsonb(a)->>'pacote_cliente_id')::uuid;
    v_pc_valor := coalesce(v_pc_valor, 0);
    v_pacote_a_pagar := v_pc_valor > 0 and not coalesce(v_pc_pago, false);
  end if;
  v_total := case
    when v_pacote then 0
    when v_linhas = 0 then coalesce((to_jsonb(a)->>'valor_previsto')::numeric, 0)
    else greatest(0, v_soma - coalesce((to_jsonb(a)->>'desconto')::numeric, 0)) end;
  select coalesce(s.fuso, 'America/Sao_Paulo'), s.nome
    into v_fuso, v_casa
    from public.saloes s where s.id = a.salao_id;
  select coalesce(c.nome, a.atendido_nome, 'cliente') into v_cli
    from public.clientes c where c.id = a.cliente_id;
  select coalesce(p.apelido, p.nome, '—') into v_prof
    from public.profissionais p where p.id = a.profissional_id;
  select string_agg(sv.nome, ' + ' order by asv.ordem) into v_serv
    from public.agendamento_servicos asv
    join public.servicos sv on sv.id = asv.servico_id
   where asv.agendamento_id = a.id;
  return jsonb_build_object(
    'cliente',  coalesce(v_cli, 'cliente'),
    'primeiro', split_part(coalesce(v_cli, 'cliente'), ' ', 1),
    'prof',     coalesce(v_prof, '—'),
    'servico',  coalesce(v_serv, 'atendimento'),
    'casa',     coalesce(v_casa, '—'),
    'data',     to_char(a.inicio at time zone v_fuso, 'DD/MM/YYYY'),
    'hora',     to_char(a.inicio at time zone v_fuso, 'HH24:MI'),
    'valor', case
      when v_pacote and v_pacote_a_pagar and v_pc_valor > 0
        then 'R$ ' || translate(to_char(v_pc_valor, 'FM999,999,990.00'), ',.', '.,') || ' (valor do pacote)'
      when v_pacote then 'R$ 0,00 — sessão do pacote'
      else 'R$ ' || translate(to_char(v_total, 'FM999,999,990.00'), ',.', '.,') end,
    'pagamento', case
      when v_pacote and v_pacote_a_pagar then 'Pacote a pagar no restaurante'
      when v_pacote and v_pc_pago and v_pc_valor > 0 then 'Pacote já pago' || coalesce(' (' || case v_pc_forma
             when 'pix' then 'Pix' when 'dinheiro' then 'dinheiro'
             when 'debito' then 'cartão de débito' when 'credito' then 'cartão de crédito'
             when 'transferencia' then 'transferência' end || ')', '')
      when v_pacote then 'Pacote (já pago)'
      when to_jsonb(a)->>'forma_pagamento' = 'pix'      then 'Pix'
      when to_jsonb(a)->>'forma_pagamento' = 'dinheiro' then 'Dinheiro'
      when to_jsonb(a)->>'forma_pagamento' = 'debito'   then 'Cartão de débito'
      when to_jsonb(a)->>'forma_pagamento' = 'credito'  then 'Cartão de crédito'
      when v_total <= 0 then 'Sem custo'
      else 'A combinar no restaurante' end);
end $$;
create table if not exists public.plataforma_ajustes (
  chave         text primary key,
  valor         jsonb not null,
  atualizado_em timestamptz not null default now()
);
alter table public.plataforma_ajustes enable row level security;
alter table public.plataforma_ajustes force row level security;
revoke all on public.plataforma_ajustes from anon, authenticated;
create or replace function public.mensagens_com_pagamento()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select a.valor = 'true'::jsonb from public.plataforma_ajustes a
                    where a.chave = 'mensagensComPagamento'), false)
$$;
create or replace function public.linha_pagamento(p_pecas jsonb)
returns text language sql stable security definer set search_path = public as $$
  select case when public.mensagens_com_pagamento()
              then E'\n💰 Valor: ' || coalesce(p_pecas->>'valor', '—')
                || E'\n💳 Pagamento: ' || coalesce(p_pecas->>'pagamento', 'A combinar no restaurante')
              else '' end
$$;
create or replace function public.texto_agendamento(
  p_agendamento uuid, p_tipo text)
returns text language plpgsql stable security definer set search_path = public as $$
declare
  j jsonb;
  v_casa text; v_cli text; v_prof text; v_serv text;
  v_data text; v_hora text;
begin
  j := public.pecas_agendamento(p_agendamento);
  if j is null then return null; end if;
  v_cli  := j->>'cliente';  v_prof := j->>'prof';
  v_serv := j->>'servico';  v_casa := j->>'casa';
  v_data := j->>'data';     v_hora := j->>'hora';
  if p_tipo = 'confirmacao' then
    return format(
      'Olá, %s! Seu agendamento foi realizado com sucesso.'
      || E'\n\n📅 Data: %s'
      || E'\n🕐 Horário: %s'
      || E'\n✂️ Serviço: %s'
      || E'\n👤 Profissional: %s'
      || E'\n🏪 %s%s',
      split_part(v_cli, ' ', 1), v_data, v_hora, v_serv, v_prof, v_casa,
      public.linha_pagamento(j));
  elsif p_tipo = 'lembrete' then
    return format(
      '🔔 Olá, %s!'
      || E'\n\nEste é um lembrete do seu agendamento:'
      || E'\n\n📅 %s'
      || E'\n🕐 %s'
      || E'\n✂️ %s'
      || E'\n👤 %s'
      || E'\n🏪 %s%s'
      || E'\n\nEsperamos você!',
      split_part(v_cli, ' ', 1), v_data, v_hora, v_serv, v_prof, v_casa,
      public.linha_pagamento(j));
  elsif p_tipo = 'novo' then
    return format(
      'Olá, %s. Um horário foi agendado com você.'
      || E'\n\n👤 Cliente: %s'
      || E'\n✂️ Serviço: %s'
      || E'\n📅 Data: %s'
      || E'\n🕐 Horário: %s'
      || E'\n🏪 Local: %s%s'
      || E'\n\nAviso automático do sistema de agendamento.',
      split_part(v_prof, ' ', 1), v_cli, v_serv, v_data, v_hora, v_casa,
      public.linha_pagamento(j));
  end if;
  return null;
end $$;
alter table public.notificacoes
  add column if not exists modelo text;
alter table public.notificacoes
  add column if not exists variaveis jsonb;
create or replace function public.variavel_limpa(p_texto text, p_teto int default 900)
returns text language sql immutable set search_path = public as $$
  select case
    when t = '' then '—'
    when length(t) > p_teto then left(t, p_teto - 1) || '…'
    else t
  end
  from (select btrim(regexp_replace(coalesce(p_texto, ''), '\s+', ' ', 'g')) as t) x
$$;
drop function if exists public.variavel_pagamento(jsonb);
create or replace function public.variaveis_pagamento(p_pecas jsonb)
returns jsonb language sql stable security definer set search_path = public as $$
  select case when public.mensagens_com_pagamento()
              then jsonb_build_array(public.variavel_limpa(p_pecas->>'valor'),
                                     public.variavel_limpa(p_pecas->>'pagamento'))
              else '[]'::jsonb end
$$;
create or replace function public.variavel_lista(p_texto text, p_teto int default 900)
returns text language sql immutable set search_path = public as $$
  select public.variavel_limpa(
    regexp_replace(
      regexp_replace(coalesce(p_texto, ''), '[\r\n]+', ' · ', 'g'),
      '( · )+', ' · ', 'g'),
    p_teto)
$$;
create or replace function public.modelo_de(p_tipo text)
returns text language sql stable set search_path = public as $$
  select case p_tipo
    when 'confirmacao' then 'pedihub_confirmacao'
    when 'lembrete'    then 'pedihub_lembrete'
    when 'novo'        then 'pedihub_aviso_profissional'
    when 'resumo'      then 'pedihub_agenda_hoje'
    when 'lembrete_equipe' then 'pedihub_lembrete_equipe'
  end
  || case when p_tipo in ('confirmacao', 'lembrete', 'novo', 'lembrete_equipe')
               and public.mensagens_com_pagamento()
          then case when p_tipo = 'confirmacao' then '_valor1' else '_pagamento' end
          else '' end
$$;
create or replace function public.variaveis_agendamento(
  p_agendamento uuid, p_tipo text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare j jsonb;
begin
  j := public.pecas_agendamento(p_agendamento);
  if j is null then return null; end if;
  if p_tipo in ('confirmacao','lembrete') then
    return jsonb_build_array(
      public.variavel_limpa(j->>'primeiro'), public.variavel_limpa(j->>'data'),
      public.variavel_limpa(j->>'hora'),     public.variavel_limpa(j->>'servico'),
      public.variavel_limpa(j->>'prof'),     public.variavel_limpa(j->>'casa'))
      || public.variaveis_pagamento(j);
  elsif p_tipo = 'novo' then
    return jsonb_build_array(
      public.variavel_limpa(split_part(j->>'prof', ' ', 1)),
      public.variavel_limpa(j->>'cliente'), public.variavel_limpa(j->>'servico'),
      public.variavel_limpa(j->>'data'),    public.variavel_limpa(j->>'hora'),
      public.variavel_limpa(j->>'casa'))
      || public.variaveis_pagamento(j);
  end if;
  return null;
end $$;
update public.notificacoes n
   set variaveis = coalesce(public.variaveis_agendamento(n.agendamento_id, n.tipo), n.variaveis),
       corpo     = coalesce(public.texto_agendamento(n.agendamento_id, n.tipo), n.corpo)
 where n.status = 'pendente'
   and n.tipo in ('confirmacao','lembrete')
   and n.agendamento_id is not null
   and n.variaveis is not null
   and jsonb_array_length(n.variaveis) <> 6;
update public.notificacoes n
   set variaveis = coalesce(public.variaveis_agendamento(n.agendamento_id, n.tipo), n.variaveis),
       corpo     = coalesce(public.texto_agendamento(n.agendamento_id, n.tipo), n.corpo)
 where n.status = 'pendente'
   and n.agendamento_id is not null
   and n.corpo like '%(valor do pacote)%';
update public.notificacoes
   set status = 'cancelado', motivo = 'modelo antigo do resumo do dia'
 where status = 'pendente' and tipo = 'resumo' and modelo = 'pedihub_resumo';
update public.notificacoes
   set modelo = public.modelo_de('resumo')
 where status = 'pendente' and tipo = 'resumo' and modelo = 'pedihub_agenda_dia';
update public.notificacoes n
   set modelo    = public.modelo_de('novo'),
       variaveis = coalesce(public.variaveis_agendamento(n.agendamento_id, 'novo'), n.variaveis),
       corpo     = coalesce(public.texto_agendamento(n.agendamento_id, 'novo'), n.corpo)
 where n.status = 'pendente' and n.tipo = 'novo' and n.agendamento_id is not null
   and n.modelo is distinct from public.modelo_de('novo');
create or replace function public.texto_resumo(
  p_salao uuid, p_profissional uuid, p_dia date, p_periodo text default 'dia')
returns text language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso text;
  v_casa text;
  v_ini  timestamptz;
  v_fim  timestamptz;
  v_h1   int;
  v_h2   int;
  v_quem text;
  v_corpo text := '';
  v_total int := 0;
  v_sozinho boolean;
  r record;
  p record;
begin
  select coalesce(s.fuso, 'America/Sao_Paulo'), s.nome into v_fuso, v_casa
    from public.saloes s where s.id = p_salao;
  if v_fuso is null then return null; end if;
  if p_periodo = 'manha' then
    v_h1 := public.notif_num(p_salao, 'notifManhaIni', 0);
    v_h2 := public.notif_num(p_salao, 'notifManhaFim', 12);
  elsif p_periodo = 'tarde' then
    v_h1 := public.notif_num(p_salao, 'notifTardeIni', 12);
    v_h2 := public.notif_num(p_salao, 'notifTardeFim', 24);
  else
    v_h1 := 0; v_h2 := 24;
  end if;
  v_ini := ((p_dia::timestamp) + make_interval(hours => v_h1)) at time zone v_fuso;
  v_fim := ((p_dia::timestamp) + make_interval(hours => v_h2)) at time zone v_fuso;
  select count(*) = 1 into v_sozinho
    from public.profissionais where salao_id = p_salao and ativo;
  if p_profissional is not null or v_sozinho then
    select coalesce(pr.apelido, pr.nome) into v_quem
      from public.profissionais pr
     where pr.id = coalesce(p_profissional,
             (select id from public.profissionais
               where salao_id = p_salao and ativo limit 1));
    for r in
      select a.inicio,
             coalesce(c.nome, a.atendido_nome, 'sem nome') as cliente,
             coalesce((select string_agg(sv.nome, ' + ' order by asv.ordem)
                         from public.agendamento_servicos asv
                         join public.servicos sv on sv.id = asv.servico_id
                        where asv.agendamento_id = a.id), 'atendimento') as servico
        from public.agendamentos a
        left join public.clientes c on c.id = a.cliente_id
       where a.salao_id = p_salao
         and a.profissional_id = coalesce(p_profissional,
               (select id from public.profissionais
                 where salao_id = p_salao and ativo limit 1))
         and a.arquivado_em is null
         and a.status in ('pendente','confirmado','em_atendimento')
         and a.inicio >= v_ini and a.inicio < v_fim
       order by a.inicio
    loop
      v_total := v_total + 1;
      v_corpo := v_corpo || E'\n' || to_char(r.inicio at time zone v_fuso, 'HH24:MI')
              || ' — ' || r.cliente || ' — ' || r.servico;
    end loop;
    if v_total = 0 then return null; end if;
    return format('☀️ Bom dia%s!' || E'\n\nSua agenda de hoje' || E'\n%s'
                  || E'\n\nTotal: %s atendimento%s',
                  case when p_profissional is not null
                       then ', ' || split_part(v_quem, ' ', 1) else '' end,
                  v_corpo, v_total, case when v_total = 1 then '' else 's' end);
  end if;
  for p in
    select pr.id, coalesce(pr.apelido, pr.nome) as nome
      from public.profissionais pr
     where pr.salao_id = p_salao and pr.ativo
     order by pr.nome
  loop
    declare
      v_bloco text := '';
      v_n int := 0;
    begin
      for r in
        select a.inicio,
               coalesce(c.nome, a.atendido_nome, 'sem nome') as cliente,
               coalesce((select string_agg(sv.nome, ' + ' order by asv.ordem)
                           from public.agendamento_servicos asv
                           join public.servicos sv on sv.id = asv.servico_id
                          where asv.agendamento_id = a.id), 'atendimento') as servico
          from public.agendamentos a
          left join public.clientes c on c.id = a.cliente_id
         where a.salao_id = p_salao
           and a.profissional_id = p.id
           and a.arquivado_em is null
           and a.status in ('pendente','confirmado','em_atendimento')
           and a.inicio >= v_ini and a.inicio < v_fim
         order by a.inicio
      loop
        v_n := v_n + 1; v_total := v_total + 1;
        v_bloco := v_bloco || E'\n' || to_char(r.inicio at time zone v_fuso, 'HH24:MI')
                || ' — ' || r.cliente || ' — ' || r.servico;
      end loop;
      if v_n > 0 then
        v_corpo := v_corpo || E'\n\n👤 ' || p.nome || v_bloco;
      end if;
    end;
  end loop;
  if v_total = 0 then return null; end if;
  return format('☀️ Bom dia!' || E'\n\nAgenda de hoje — %s%s'
                || E'\n\nTotal: %s agendamento%s',
                v_casa, v_corpo, v_total,
                case when v_total = 1 then '' else 's' end);
end $$;
create or replace function public.variaveis_resumo(
  p_salao uuid, p_profissional uuid, p_dia date, p_periodo text, p_quem text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso text; v_casa text;
  v_h1 int; v_h2 int;
  v_ini timestamptz; v_fim timestamptz;
  v_total int;
  r record;
begin
  select coalesce(s.fuso, 'America/Sao_Paulo'), s.nome into v_fuso, v_casa
    from public.saloes s where s.id = p_salao;
  if v_fuso is null then return null; end if;
  if p_periodo = 'manha' then
    v_h1 := public.notif_num(p_salao, 'notifManhaIni', 0);
    v_h2 := public.notif_num(p_salao, 'notifManhaFim', 12);
  elsif p_periodo = 'tarde' then
    v_h1 := public.notif_num(p_salao, 'notifTardeIni', 12);
    v_h2 := public.notif_num(p_salao, 'notifTardeFim', 24);
  else
    v_h1 := 0; v_h2 := 24;
  end if;
  v_ini := ((p_dia::timestamp) + make_interval(hours => v_h1)) at time zone v_fuso;
  v_fim := ((p_dia::timestamp) + make_interval(hours => v_h2)) at time zone v_fuso;
  select count(*) into v_total
    from public.agendamentos a
   where a.salao_id = p_salao
     and a.profissional_id in (
           select pr.id from public.profissionais pr
            where pr.salao_id = p_salao
              and (pr.id = p_profissional or (p_profissional is null and pr.ativo)))
     and a.arquivado_em is null
     and a.status in ('pendente','confirmado','em_atendimento')
     and a.inicio >= v_ini and a.inicio < v_fim;
  if v_total = 0 then return null; end if;
  select a.inicio,
         coalesce(c.nome, a.atendido_nome, 'sem nome') as cliente,
         coalesce((select string_agg(sv.nome, ' + ' order by asv.ordem)
                     from public.agendamento_servicos asv
                     join public.servicos sv on sv.id = asv.servico_id
                    where asv.agendamento_id = a.id), 'atendimento') as servico
    into r
    from public.agendamentos a
    left join public.clientes c on c.id = a.cliente_id
   where a.salao_id = p_salao
     and a.profissional_id in (
           select pr.id from public.profissionais pr
            where pr.salao_id = p_salao
              and (pr.id = p_profissional or (p_profissional is null and pr.ativo)))
     and a.arquivado_em is null
     and a.status in ('pendente','confirmado','em_atendimento')
     and a.inicio >= v_ini and a.inicio < v_fim
   order by a.inicio
   limit 1;
  return jsonb_build_array(
    public.variavel_limpa(coalesce(nullif(split_part(btrim(coalesce(p_quem, '')), ' ', 1), ''),
                                   'equipe')),
    public.variavel_limpa(v_casa),
    public.variavel_limpa(v_total::text),
    public.variavel_limpa(to_char(r.inicio at time zone v_fuso, 'HH24:MI')
                          || ' com ' || r.cliente || ' (' || r.servico || ')'));
end $$;
create or replace function public.tg_notificar_agendamento()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_tel_cli  text;
  v_tel_prof text;
  v_min      int;
  v_quando   timestamptz;
  v_corpo    text;
begin
  if new.status not in ('pendente','confirmado') or new.arquivado_em is not null then
    return new;
  end if;
  if new.inicio <= now() then return new; end if;
  select public.so_digitos(c.telefone) into v_tel_cli
    from public.clientes c where c.id = new.cliente_id;
  if v_tel_cli is not null
     and new.status = 'confirmado'
     and public.notif_liga(new.salao_id, 'notifConfirma', true) then
    v_corpo := public.texto_agendamento(new.id, 'confirmacao');
    if v_corpo is not null then
      insert into public.notificacoes
        (salao_id, tipo, destino, cliente_id, agendamento_id, quando, corpo,
         chave, modelo, variaveis)
      values (new.salao_id, 'confirmacao', v_tel_cli, new.cliente_id, new.id,
              now(), v_corpo, 'confirmacao:' || new.id,
              public.modelo_de('confirmacao'),
              public.variaveis_agendamento(new.id, 'confirmacao'))
      on conflict (salao_id, chave) do nothing;
    end if;
  end if;
  v_min := public.lembrete_minutos(new.salao_id);
  if v_tel_cli is not null and new.status = 'confirmado' and v_min > 0 then
    v_quando := new.inicio - make_interval(mins => v_min);
    if v_quando > now() then
      v_corpo := public.texto_agendamento(new.id, 'lembrete');
      if v_corpo is not null then
        insert into public.notificacoes
          (salao_id, tipo, destino, cliente_id, agendamento_id, quando, corpo,
           chave, modelo, variaveis)
        values (new.salao_id, 'lembrete', v_tel_cli, new.cliente_id, new.id,
                v_quando, v_corpo, 'lembrete:' || new.id,
                public.modelo_de('lembrete'),
                public.variaveis_agendamento(new.id, 'lembrete'))
        on conflict (salao_id, chave) do nothing;
      end if;
    end if;
  end if;
  select public.so_digitos(pr.telefone) into v_tel_prof
    from public.profissionais pr
   where pr.id = new.profissional_id and pr.notif_novo;
  if v_tel_prof is not null
     and public.notif_liga(new.salao_id, 'notifProfNovo', true) then
    v_corpo := public.texto_agendamento(new.id, 'novo');
    if v_corpo is not null then
      insert into public.notificacoes
        (salao_id, tipo, destino, profissional_id, agendamento_id, quando, corpo,
         chave, modelo, variaveis)
      values (new.salao_id, 'novo', v_tel_prof, new.profissional_id, new.id,
              now(), v_corpo, 'novo:' || new.id,
              public.modelo_de('novo'),
              public.variaveis_agendamento(new.id, 'novo'))
      on conflict (salao_id, chave) do nothing;
    end if;
  end if;
  perform public.refazer_lembrete_equipe(new.id);
  return new;
end $$;
drop trigger if exists tg_notif_agendamento on public.agendamentos;
create trigger tg_notif_agendamento
  after insert on public.agendamentos
  for each row execute function public.tg_notificar_agendamento();
create or replace function public.tg_notificacao_agenda_mudou()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_min    int;
  v_quando timestamptz;
begin
  if new.status in ('cancelado','faltou') or new.arquivado_em is not null then
    update public.notificacoes
       set status = 'cancelado',
           motivo = case when new.arquivado_em is not null then 'agendamento arquivado'
                         when new.status = 'faltou' then 'cliente faltou'
                         else 'agendamento cancelado' end
     where agendamento_id = new.id and status = 'pendente';
    return new;
  end if;
  if new.inicio is distinct from old.inicio then
    v_min := public.lembrete_minutos(new.salao_id);
    v_quando := new.inicio - make_interval(mins => v_min);
    if v_min > 0 and v_quando > now() then
      update public.notificacoes
         set quando = v_quando,
             corpo  = coalesce(public.texto_agendamento(new.id, 'lembrete'), corpo),
             variaveis = coalesce(
               public.variaveis_agendamento(new.id, 'lembrete'), variaveis)
       where agendamento_id = new.id and tipo = 'lembrete' and status = 'pendente';
    else
      update public.notificacoes
         set status = 'cancelado', motivo = 'remarcado para depois da hora do lembrete'
       where agendamento_id = new.id and tipo = 'lembrete' and status = 'pendente';
    end if;
  end if;
  if new.inicio is distinct from old.inicio
     or new.profissional_id is distinct from old.profissional_id then
    perform public.refazer_lembrete_equipe(new.id);
  end if;
  return new;
end $$;
drop trigger if exists tg_notif_agenda_mudou on public.agendamentos;
create trigger tg_notif_agenda_mudou
  after update of inicio, status, arquivado_em, profissional_id on public.agendamentos
  for each row execute function public.tg_notificacao_agenda_mudou();
create or replace function public.tg_notificacao_servico_mudou()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_ag uuid;
begin
  v_ag := coalesce(new.agendamento_id, old.agendamento_id);
  update public.notificacoes n
     set corpo = coalesce(public.texto_agendamento(v_ag, n.tipo), n.corpo),
         variaveis = coalesce(
           public.variaveis_agendamento(v_ag, n.tipo), n.variaveis)
   where n.agendamento_id = v_ag
     and n.status = 'pendente'
     and n.tipo in ('confirmacao','lembrete','novo');
  update public.notificacoes n
     set corpo = coalesce(public.texto_lembrete_equipe(v_ag, n.profissional_id), n.corpo),
         variaveis = coalesce(
           public.variaveis_lembrete_equipe(v_ag, n.profissional_id), n.variaveis)
   where n.agendamento_id = v_ag
     and n.status = 'pendente'
     and n.tipo = 'lembrete_equipe';
  return coalesce(new, old);
end $$;
drop trigger if exists tg_notif_servico on public.agendamento_servicos;
create trigger tg_notif_servico
  after insert or update or delete on public.agendamento_servicos
  for each row execute function public.tg_notificacao_servico_mudou();
create or replace function public.definir_mensagens_com_pagamento(p_ligar boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_refeitas int := 0; v_n int;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma liga os modelos de mensagem.'
      using errcode = 'insufficient_privilege';
  end if;
  insert into public.plataforma_ajustes (chave, valor, atualizado_em)
       values ('mensagensComPagamento', to_jsonb(coalesce(p_ligar, false)), now())
  on conflict (chave) do update set valor = excluded.valor, atualizado_em = now();
  update public.notificacoes n
     set modelo    = public.modelo_de(n.tipo),
         corpo     = coalesce(public.texto_agendamento(n.agendamento_id, n.tipo), n.corpo),
         variaveis = coalesce(public.variaveis_agendamento(n.agendamento_id, n.tipo), n.variaveis)
   where n.status = 'pendente' and n.agendamento_id is not null
     and n.tipo in ('confirmacao','lembrete','novo');
  get diagnostics v_n = row_count; v_refeitas := v_refeitas + v_n;
  update public.notificacoes n
     set modelo    = public.modelo_de(n.tipo),
         corpo     = coalesce(public.texto_lembrete_equipe(n.agendamento_id, n.profissional_id), n.corpo),
         variaveis = coalesce(public.variaveis_lembrete_equipe(n.agendamento_id, n.profissional_id), n.variaveis)
   where n.status = 'pendente' and n.agendamento_id is not null and n.tipo = 'lembrete_equipe';
  get diagnostics v_n = row_count; v_refeitas := v_refeitas + v_n;
  return jsonb_build_object('ligado', public.mensagens_com_pagamento(), 'refeitas', v_refeitas);
end $$;
create or replace function public.ajustes_da_plataforma()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê os ajustes.' using errcode = 'insufficient_privilege';
  end if;
  return jsonb_build_object('mensagensComPagamento', public.mensagens_com_pagamento(),
    'mensagensPacote', coalesce((select a.valor = 'true'::jsonb from public.plataforma_ajustes a
                                  where a.chave = 'mensagensPacote'), false));
end $$;
revoke all on function public.definir_mensagens_com_pagamento(boolean) from public, anon;
revoke all on function public.ajustes_da_plataforma() from public, anon;
grant execute on function public.definir_mensagens_com_pagamento(boolean) to authenticated;
grant execute on function public.ajustes_da_plataforma() to authenticated;
revoke all on function public.linha_pagamento(jsonb) from public, anon, authenticated;
revoke all on function public.mensagens_com_pagamento() from public, anon;
grant execute on function public.mensagens_com_pagamento() to authenticated;
revoke all on function public.variaveis_pagamento(jsonb) from public, anon, authenticated;
create or replace function public.variaveis_lembrete_equipe(
  p_agendamento uuid, p_destinatario uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare j jsonb; v_quem text;
begin
  j := public.pecas_agendamento(p_agendamento);
  if j is null then return null; end if;
  select coalesce(nullif(btrim(pr.apelido), ''), pr.nome) into v_quem
    from public.profissionais pr where pr.id = p_destinatario;
  return jsonb_build_array(
    public.variavel_limpa(coalesce(nullif(split_part(btrim(coalesce(v_quem, '')), ' ', 1), ''),
                                   'equipe')),
    public.variavel_limpa(j->>'cliente'), public.variavel_limpa(j->>'servico'),
    public.variavel_limpa(j->>'prof'),    public.variavel_limpa(j->>'data'),
    public.variavel_limpa(j->>'hora'),    public.variavel_limpa(j->>'casa'))
    || public.variaveis_pagamento(j);
end $$;
create or replace function public.texto_lembrete_equipe(
  p_agendamento uuid, p_destinatario uuid)
returns text language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  v := public.variaveis_lembrete_equipe(p_agendamento, p_destinatario);
  if v is null then return null; end if;
  return format(
    'Olá, %s. Lembrete de um horário agendado.'
    || E'\n\n👤 Cliente: %s'
    || E'\n✂️ Serviço: %s'
    || E'\n💼 Profissional: %s'
    || E'\n📅 Data: %s'
    || E'\n🕐 Horário: %s'
    || E'\n🏪 Local: %s%s'
    || E'\n\nAviso automático do sistema de agendamento.',
    v->>0, v->>1, v->>2, v->>3, v->>4, v->>5, v->>6,
    case when jsonb_array_length(v) > 8
         then E'\n💰 Valor: ' || (v->>7) || E'\n💳 Pagamento: ' || (v->>8) else '' end);
end $$;
create or replace function public.refazer_lembrete_equipe(p_agendamento uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  a        public.agendamentos%rowtype;
  v_min    int;
  v_quando timestamptz;
  v_para   text;
  v_ids    uuid[] := '{}';
  v_tels   text[] := '{}';
  v_chaves text[] := '{}';
  v_id     uuid;
  v_tel    text;
  v_chegou boolean := false;
  i        int;
begin
  select * into a from public.agendamentos where id = p_agendamento;
  if a.id is null then return; end if;
  if a.status = 'confirmado' and a.arquivado_em is null and a.inicio > now()
     and public.notif_liga(a.salao_id, 'notifLembreteEquipe', false) then
    v_min    := greatest(0, least(1440,
                  public.notif_num(a.salao_id, 'notifLembreteEquipeMin', 60)));
    v_quando := a.inicio - make_interval(mins => v_min);
    v_chegou := v_quando <= now();
    if v_min > 0 then
      select coalesce(cfg->>'notifLembreteEquipePara', 'atende') into v_para
        from public.saloes where id = a.salao_id;
      if v_para not in ('atende', 'dono', 'ambos') then v_para := 'atende'; end if;
      if v_para in ('atende', 'ambos') then
        select pr.id, public.so_digitos(pr.telefone) into v_id, v_tel
          from public.profissionais pr
         where pr.id = a.profissional_id and pr.notif_lembrete;
        if v_tel is not null then
          v_ids := v_ids || v_id; v_tels := v_tels || v_tel;
        end if;
      end if;
      if v_para in ('dono', 'ambos') then
        v_id := null; v_tel := null;
        select pr.id, public.so_digitos(pr.telefone) into v_id, v_tel
          from public.profissionais pr
          join public.vinculos v on v.perfil_id = pr.perfil_id
                                and v.salao_id  = pr.salao_id
         where pr.salao_id = a.salao_id and pr.notif_lembrete
           and v.papel in ('dono', 'admin') and v.status = 'ativo'
           and public.so_digitos(pr.telefone) is not null
         order by (v.papel = 'dono') desc
         limit 1;
        if v_tel is not null and not (v_tel = any(v_tels)) then
          v_ids := v_ids || v_id; v_tels := v_tels || v_tel;
        end if;
      end if;
      for i in 1 .. coalesce(array_length(v_tels, 1), 0) loop
        v_chaves := v_chaves || ('lembrete_equipe:' || a.id || ':' || v_tels[i] || ':'
                    || to_char(v_quando at time zone 'UTC', 'YYYYMMDDHH24MI'));
      end loop;
    end if;
  end if;
  update public.notificacoes n
     set status = 'cancelado',
         motivo = 'o horário, quem atende ou o ajuste do lembrete mudou'
   where n.agendamento_id = a.id and n.tipo = 'lembrete_equipe'
     and n.status = 'pendente'
     and not (n.chave = any(v_chaves))
     and not (v_chegou and n.destino = any(v_tels));
  if v_chegou then
    update public.notificacoes n
       set status = 'pendente', motivo = null, tentativas = 0, proxima_em = null,
           erro_codigo = null, erro_msg = null
     where n.agendamento_id = a.id and n.tipo = 'lembrete_equipe'
       and n.status = 'cancelado' and n.chave = any(v_chaves)
       and n.motivo = 'o horário, quem atende ou o ajuste do lembrete mudou';
    update public.notificacoes n
       set quando = now(),
           corpo = coalesce(public.texto_lembrete_equipe(a.id, n.profissional_id), n.corpo),
           variaveis = coalesce(public.variaveis_lembrete_equipe(a.id, n.profissional_id), n.variaveis),
           modelo = public.modelo_de('lembrete_equipe')
     where n.agendamento_id = a.id and n.tipo = 'lembrete_equipe'
       and n.status = 'pendente' and n.destino = any(v_tels) and n.quando > now();
    return;
  end if;
  for i in 1 .. coalesce(array_length(v_tels, 1), 0) loop
    insert into public.notificacoes
      (salao_id, tipo, destino, profissional_id, agendamento_id, quando, corpo,
       chave, modelo, variaveis)
    values (a.salao_id, 'lembrete_equipe', v_tels[i], v_ids[i], a.id, v_quando,
            coalesce(public.texto_lembrete_equipe(a.id, v_ids[i]), 'Lembrete de horário'),
            v_chaves[i], public.modelo_de('lembrete_equipe'),
            public.variaveis_lembrete_equipe(a.id, v_ids[i]))
    on conflict (salao_id, chave) do update
       set status = 'pendente', motivo = null, tentativas = 0, proxima_em = null,
           erro_codigo = null, erro_msg = null,
           corpo = excluded.corpo, variaveis = excluded.variaveis,
           profissional_id = excluded.profissional_id
     where public.notificacoes.status = 'cancelado';
  end loop;
end $$;
create or replace function public.gerar_lembretes_equipe()
returns int language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in
    select a.id
      from public.agendamentos a
     where a.status = 'confirmado' and a.arquivado_em is null
       and a.inicio > now() and a.inicio <= now() + interval '25 hours'
       and public.notif_liga(a.salao_id, 'notifLembreteEquipe', false)
       and not exists (select 1 from public.notificacoes n
                        where n.agendamento_id = a.id and n.tipo = 'lembrete_equipe'
                          and n.status <> 'cancelado')
    union
    select distinct n.agendamento_id
      from public.notificacoes n
     where n.tipo = 'lembrete_equipe' and n.status = 'pendente'
       and n.agendamento_id is not null
  loop
    perform public.refazer_lembrete_equipe(r.id);
    n := n + 1;
  end loop;
  return n;
end $$;
create or replace function public.refazer_lembrete_cliente(p_agendamento uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  a        public.agendamentos%rowtype;
  v_min    int;
  v_quando timestamptz;
  v_tel    text;
  v_corpo  text;
begin
  select * into a from public.agendamentos where id = p_agendamento;
  if a.id is null then return; end if;
  v_min := public.lembrete_minutos(a.salao_id);
  if v_min <= 0 then
    update public.notificacoes
       set status = 'cancelado', motivo = 'o lembrete foi desligado no restaurante'
     where agendamento_id = a.id and tipo = 'lembrete' and status = 'pendente';
    return;
  end if;
  if a.status <> 'confirmado' or a.arquivado_em is not null or a.inicio <= now() then
    return;
  end if;
  v_quando := a.inicio - make_interval(mins => v_min);
  if v_quando <= now() then return; end if;
  select public.so_digitos(c.telefone) into v_tel
    from public.clientes c where c.id = a.cliente_id;
  if v_tel is null then return; end if;
  v_corpo := public.texto_agendamento(a.id, 'lembrete');
  if v_corpo is null then return; end if;
  insert into public.notificacoes
    (salao_id, tipo, destino, cliente_id, agendamento_id, quando, corpo,
     chave, modelo, variaveis)
  values (a.salao_id, 'lembrete', v_tel, a.cliente_id, a.id, v_quando, v_corpo,
          'lembrete:' || a.id, public.modelo_de('lembrete'),
          public.variaveis_agendamento(a.id, 'lembrete'))
  on conflict (salao_id, chave) do update
     set quando = excluded.quando, destino = excluded.destino,
         status = 'pendente', motivo = null, tentativas = 0, proxima_em = null,
         erro_codigo = null, erro_msg = null,
         corpo = excluded.corpo, modelo = excluded.modelo, variaveis = excluded.variaveis
   where public.notificacoes.status = 'cancelado'
      or (public.notificacoes.status = 'pendente'
          and public.notificacoes.quando is distinct from excluded.quando);
end $$;
create or replace function public.gerar_lembretes_cliente()
returns int language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in
    select a.id
      from public.agendamentos a
      join public.clientes c on c.id = a.cliente_id
      cross join lateral (select public.lembrete_minutos(a.salao_id) as m) l
     where a.status = 'confirmado' and a.arquivado_em is null
       and a.inicio > now() and a.inicio <= now() + interval '25 hours'
       and public.so_digitos(c.telefone) is not null
       and (
         (l.m = 0 and exists (select 1 from public.notificacoes n
                               where n.agendamento_id = a.id and n.tipo = 'lembrete'
                                 and n.status = 'pendente'))
         or
         (l.m > 0 and a.inicio - make_interval(mins => l.m) > now()
          and not exists (select 1 from public.notificacoes n
                           where n.agendamento_id = a.id and n.tipo = 'lembrete'
                             and (n.status not in ('pendente', 'cancelado')
                                  or (n.status = 'pendente'
                                      and n.quando = a.inicio - make_interval(mins => l.m)))))
       )
  loop
    perform public.refazer_lembrete_cliente(r.id);
    n := n + 1;
  end loop;
  return n;
end $$;
create or replace function public.gerar_resumos(p_agora timestamptz default now())
returns int language plpgsql security definer set search_path = public as $$
declare
  s record;
  pr record;
  v_fuso    text;
  v_hoje    date;
  v_hora    int;
  v_periodo text;
  v_corpo   text;
  v_tel     text;
  v_quem    text;
  n int := 0;
begin
  perform public.gerar_lembretes_equipe();
  perform public.gerar_lembretes_cliente();
  perform public.liberar_sinais_vencidos();
  for s in select id, coalesce(fuso, 'America/Sao_Paulo') as fuso from public.saloes
            where status = 'ativo'
  loop
    if not public.notif_liga(s.id, 'notifResumo', false) then continue; end if;
    v_fuso := s.fuso;
    v_hoje := (p_agora at time zone v_fuso)::date;
    v_hora := public.notif_num(s.id, 'notifResumoHora', 8);
    if extract(hour from (p_agora at time zone v_fuso))::int < v_hora then
      continue;
    end if;
    v_periodo := coalesce(
      (select cfg->>'notifResumoPeriodo' from public.saloes where id = s.id), 'dia');
    if v_periodo not in ('dia','manha','tarde') then v_periodo := 'dia'; end if;
    v_corpo := public.texto_resumo(s.id, null, v_hoje, v_periodo);
    if v_corpo is not null then
      select public.so_digitos(pr2.telefone), coalesce(nullif(pr2.apelido, ''), pr2.nome)
        into v_tel, v_quem
        from public.profissionais pr2
        join public.vinculos v on v.perfil_id = pr2.perfil_id
                              and v.salao_id = pr2.salao_id
       where pr2.salao_id = s.id and pr2.ativo and pr2.notif_resumo
         and v.papel in ('dono','admin') and v.status = 'ativo'
       limit 1;
      if v_tel is not null then
        insert into public.notificacoes
          (salao_id, tipo, destino, quando, corpo, chave, modelo, variaveis)
        values (s.id, 'resumo', v_tel, p_agora, v_corpo,
                'resumo:casa:' || v_hoje, public.modelo_de('resumo'),
                public.variaveis_resumo(s.id, null, v_hoje, v_periodo, v_quem))
        on conflict (salao_id, chave) do nothing;
        n := n + 1;
      end if;
    end if;
    if (select count(*) from public.profissionais
         where salao_id = s.id and ativo) > 1 then
      for pr in select id, telefone, coalesce(nullif(apelido, ''), nome) as quem
                  from public.profissionais
                 where salao_id = s.id and ativo and notif_resumo
                   and telefone is not null
      loop
        v_corpo := public.texto_resumo(s.id, pr.id, v_hoje, v_periodo);
        v_tel   := public.so_digitos(pr.telefone);
        if v_corpo is not null and v_tel is not null then
          insert into public.notificacoes
            (salao_id, tipo, destino, profissional_id, quando, corpo, chave,
             modelo, variaveis)
          values (s.id, 'resumo', v_tel, pr.id, p_agora, v_corpo,
                  'resumo:' || pr.id || ':' || v_hoje,
                  public.modelo_de('resumo'),
                  public.variaveis_resumo(s.id, pr.id, v_hoje, v_periodo, pr.quem))
          on conflict (salao_id, chave) do nothing;
          n := n + 1;
        end if;
      end loop;
    end if;
  end loop;
  return n;
end $$;
revoke all on function public.gerar_resumos(timestamptz) from public, anon, authenticated;
grant execute on function public.gerar_resumos(timestamptz) to service_role;
revoke all on function public.pecas_agendamento(uuid)
  from public, anon, authenticated;
revoke all on function public.texto_agendamento(uuid, text)
  from public, anon, authenticated;
revoke all on function public.variaveis_agendamento(uuid, text)
  from public, anon, authenticated;
revoke all on function public.texto_resumo(uuid, uuid, date, text)
  from public, anon, authenticated;
revoke all on function public.variaveis_resumo(uuid, uuid, date, text, text)
  from public, anon, authenticated;
revoke all on function public.variaveis_lembrete_equipe(uuid, uuid)
  from public, anon, authenticated;
revoke all on function public.texto_lembrete_equipe(uuid, uuid)
  from public, anon, authenticated;
revoke all on function public.refazer_lembrete_equipe(uuid)
  from public, anon, authenticated;
revoke all on function public.gerar_lembretes_equipe()
  from public, anon, authenticated;
revoke all on function public.refazer_lembrete_cliente(uuid)
  from public, anon, authenticated;
revoke all on function public.gerar_lembretes_cliente()
  from public, anon, authenticated;
comment on table public.notificacoes is
  'Fila das mensagens que nascem da agenda: confirmação, lembrete, resumo e aviso ao profissional.';
comment on function public.gerar_resumos(timestamptz) is
  'Põe o resumo do dia na fila para os restaurantes cuja hora já chegou. Idempotente por dia.';

update public.planos set recursos = recursos || jsonb_build_object(
    'max_clientes',   30, 'max_servicos',   5, 'mensagens_mes',   0,
    'agendamentos_mes', 20)
  where codigo = 'gratuito';
create or replace function public.exigir_recurso(p_salao uuid, p_chave text, p_nome text)
returns void language plpgsql stable set search_path = public as $$
begin
  if not coalesce(public.recurso_bool(p_salao, p_chave), false) then
    raise exception '% está disponível a partir do plano Básico.', p_nome
      using errcode = 'check_violation';
  end if;
end $$;
create or replace view public.minha_assinatura
with (security_invoker = true) as
  select a.salao_id,
         s.nome        as salao_nome,
         s.slug,
         s.tipo,
         a.plano,
         pl.nome       as plano_nome,
         pl.preco_mes,
         pl.max_profissionais,
         a.status,
         a.trial_ate,
         a.vence_em,
         (select count(*) from public.profissionais p
           where p.salao_id = a.salao_id and p.ativo) as profissionais_ativos,
         case when a.status = 'trial' and a.trial_ate is not null
              then greatest(a.trial_ate - (now() at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date, 0)
         end as dias_de_teste
    from public.assinaturas a
    join public.saloes s  on s.id = a.salao_id
    join public.planos pl on pl.codigo = a.plano;
grant select on public.minha_assinatura to authenticated;
create or replace function public.plano_do_salao(p_salao uuid)
returns text language sql stable security definer set search_path = public as $$
  select case when public.e_equipe(p_salao) then public.plano_efetivo(p_salao) end
$$;
revoke all on function public.plano_do_salao(uuid) from public, anon;
grant execute on function public.plano_do_salao(uuid) to authenticated;
insert into public.planos (codigo, nome, max_profissionais, preco_mes, ordem, recursos)
values ('basico', 'Básico', 1, 49.90, 2, '{}'::jsonb)
on conflict (codigo) do update set nome = excluded.nome;
update public.planos set recursos = recursos || jsonb_build_object(
    'max_clientes',  500, 'max_servicos',  50, 'mensagens_mes', 0,
    'agenda_online', true, 'lembrete_whatsapp', false)
  where codigo = 'basico';
update public.planos set recursos = recursos || jsonb_build_object(
    'caixa', true, 'relatorios', true, 'loja', true,
    'pacotes', true, 'cupons', true, 'aparencia', true)
  where codigo <> 'gratuito';
update public.planos set recursos = recursos || jsonb_build_object(
    'caixa', false, 'relatorios', false, 'loja', false,
    'pacotes', false, 'cupons', false, 'aparencia', false)
  where codigo = 'gratuito';
update public.planos set recursos = recursos || jsonb_build_object(
    'max_clientes',  500, 'max_servicos',  50, 'mensagens_mes', 100)
  where codigo = 'trial';
update public.planos set recursos = recursos || jsonb_build_object(
    'max_clientes',  500, 'max_servicos',  50, 'mensagens_mes', 500)
  where codigo = 'individual';
update public.planos set recursos = recursos || jsonb_build_object(
    'max_clientes', 1000, 'max_servicos', 100, 'mensagens_mes', 800)
  where codigo = 'duo';
update public.planos set recursos = recursos || jsonb_build_object(
    'max_clientes', 2000, 'max_servicos', 200, 'mensagens_mes',1100)
  where codigo = 'time';
update public.planos set recursos = recursos || jsonb_build_object(
    'max_clientes', 3500, 'max_servicos', 350, 'mensagens_mes',2000)
  where codigo = 'equipe';
update public.planos set recursos = recursos || jsonb_build_object(
    'max_clientes', 5000, 'max_servicos', 500, 'mensagens_mes',3600)
  where codigo = 'salao';
do $$
declare v_estourando int;
begin
  select count(*) into v_estourando from (
    select a.salao_id
      from public.assinaturas a
      join public.profissionais pr on pr.salao_id = a.salao_id and pr.ativo
     where a.plano = 'salao'
     group by a.salao_id
    having count(*) > 12) x;
  if v_estourando > 0 then
    raise exception '%',
      'Há ' || v_estourando || ' restaurante(ões) no plano Restaurante com mais de 12 '
      || 'profissionais ativos. Reduzir a vaga agora os deixaria acima do '
      || 'teto. Resolva com eles antes, ou mantenha 20 vagas e ajuste só o '
      || 'preço.'
      using errcode = 'check_violation';
  end if;
end $$;
update public.planos set nome = 'Essencial', preco_mes = 97.00
 where codigo = 'individual' and preco_mes = 57.00;
update public.planos set nome = 'Dupla', preco_mes = 157.00
 where codigo = 'duo' and preco_mes = 87.00;
update public.planos set preco_mes = 197.00
 where codigo = 'time' and preco_mes = 127.00;
update public.planos set preco_mes = 297.00, max_profissionais = 6
 where codigo = 'equipe' and preco_mes = 187.00;
update public.planos set preco_mes = 497.00, max_profissionais = 12
 where codigo = 'salao' and preco_mes = 297.00;
create or replace function public.ciclo_mensagens(p_salao uuid, p_hoje date default null)
returns table (ini timestamptz, fim timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso   text;
  v_hoje   date;
  v_ancora date;
  v_ini    date;
  v_fim    date;
  k        int;
begin
  select coalesce(s.fuso, 'America/Sao_Paulo') into v_fuso
    from public.saloes s where s.id = p_salao;
  v_fuso := coalesce(v_fuso, 'America/Sao_Paulo');
  v_hoje := coalesce(p_hoje, (now() at time zone v_fuso)::date);
  select case when a.status = 'ativa' then a.vence_em
              when a.status = 'trial' then a.trial_ate + 1 end
    into v_ancora
    from public.assinaturas a where a.salao_id = p_salao;
  if v_ancora is null then
    v_ini := date_trunc('month', v_hoje)::date;
    v_fim := (v_ini + interval '1 month')::date;
  else
    k := (extract(year from v_ancora)::int - extract(year from v_hoje)::int) * 12
       + extract(month from v_ancora)::int - extract(month from v_hoje)::int;
    v_ini := (v_ancora - make_interval(months => k))::date;
    if v_ini > v_hoje then
      k := k + 1;
      v_ini := (v_ancora - make_interval(months => k))::date;
    end if;
    v_fim := (v_ancora - make_interval(months => k - 1))::date;
  end if;
  return query select v_ini::timestamp at time zone v_fuso,
                      v_fim::timestamp at time zone v_fuso;
end $$;
revoke all on function public.ciclo_mensagens(uuid, date) from public, anon, authenticated;
create or replace function public.mensagens_no_mes(p_salao uuid)
returns int language sql stable security definer set search_path = public as $$
  with mes as (select c.ini from public.ciclo_mensagens(p_salao) c)
  select ((select count(*)
             from public.notificacoes n, mes
            where n.salao_id = p_salao
              and n.status in ('enviado','entregue','lido')
              and n.enviado_em >= mes.ini)
        + (select count(*)
             from public.campanha_destinatarios d, mes
            where d.salao_id = p_salao
              and d.status = 'enviado'
              and d.enviado_em >= mes.ini))::int
$$;
create or replace function public.teto_mensagens(p_salao uuid)
returns int language sql stable set search_path = public as $$
  select public.recurso_num(p_salao, 'mensagens_mes')
$$;
create or replace function public.pode_enviar(p_salao uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select case
    when public.teto_mensagens(p_salao) is null then true
    else public.mensagens_no_mes(p_salao) < public.teto_mensagens(p_salao)
  end
$$;
revoke all on function public.mensagens_no_mes(uuid) from public, anon, authenticated;
revoke all on function public.teto_mensagens(uuid)   from public, anon, authenticated;
revoke all on function public.pode_enviar(uuid)      from public, anon, authenticated;
grant execute on function public.mensagens_no_mes(uuid) to service_role;
grant execute on function public.teto_mensagens(uuid)   to service_role;
grant execute on function public.pode_enviar(uuid)      to service_role;
create or replace function public.teto_mensagens_salao(p_salao uuid)
returns int language sql stable set search_path = public as $$
  select case when x.t is null then null else floor(x.t * 0.9)::int end
    from (select public.teto_mensagens(p_salao) as t) x
$$;
create or replace function public.pode_enviar_tipo(p_salao uuid, p_tipo text)
returns boolean language sql stable security definer set search_path = public as $$
  select case
    when public.teto_mensagens(p_salao) is null then true
    when p_tipo in ('confirmacao', 'lembrete')
      then public.mensagens_no_mes(p_salao) < public.teto_mensagens(p_salao)
    else public.mensagens_no_mes(p_salao) < public.teto_mensagens_salao(p_salao)
  end
$$;
revoke all on function public.teto_mensagens_salao(uuid)   from public, anon, authenticated;
revoke all on function public.pode_enviar_tipo(uuid, text) from public, anon, authenticated;
create or replace function public.campanha_liberada(p_salao uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.recurso_bool(p_salao, 'campanhas_whatsapp')
     and public.pode_enviar_tipo(p_salao, 'campanha')
$$;
revoke all on function public.campanha_liberada(uuid) from public, anon, authenticated;
create or replace function public.checar_limite_clientes()
returns trigger language plpgsql security definer set search_path = public as $$
declare teto int; usados int;
begin
  teto := public.recurso_num(new.salao_id, 'max_clientes');
  if teto is null then return new; end if;
  select count(*) into usados from public.clientes where salao_id = new.salao_id;
  if usados >= teto then
    raise exception 'O seu plano cobre % clientes, e o restaurante já tem %. Mude de plano para cadastrar mais.',
      teto, usados using errcode = 'check_violation';
  end if;
  return new;
end $$;
drop trigger if exists tg_limite_clientes on public.clientes;
create trigger tg_limite_clientes before insert on public.clientes
  for each row execute function public.checar_limite_clientes();
create or replace function public.checar_limite_servicos()
returns trigger language plpgsql security definer set search_path = public as $$
declare teto int; usados int;
begin
  teto := public.recurso_num(new.salao_id, 'max_servicos');
  if teto is null then return new; end if;
  select count(*) into usados from public.servicos where salao_id = new.salao_id;
  if usados >= teto then
    raise exception 'O seu plano cobre % serviços, e o restaurante já tem %. Mude de plano para cadastrar mais.',
      teto, usados using errcode = 'check_violation';
  end if;
  return new;
end $$;
drop trigger if exists tg_limite_servicos on public.servicos;
create trigger tg_limite_servicos before insert on public.servicos
  for each row execute function public.checar_limite_servicos();
create or replace function public.uso_do_plano(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_plano text;
  v_nome  text;
  v_preco numeric;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  select a.plano, pl.nome, pl.preco_mes into v_plano, v_nome, v_preco
    from public.assinaturas a
    join public.planos pl on pl.codigo = a.plano
   where a.salao_id = p_salao;
  return jsonb_build_object(
    'plano', v_plano, 'nome', v_nome, 'precoMes', v_preco,
    'profissionais', jsonb_build_object(
      'usado', (select count(*) from public.profissionais
                 where salao_id = p_salao and ativo),
      'teto',  (select max_profissionais from public.planos where codigo = v_plano)),
    'clientes', jsonb_build_object(
      'usado', (select count(*) from public.clientes where salao_id = p_salao),
      'teto',  public.recurso_num(p_salao, 'max_clientes')),
    'servicos', jsonb_build_object(
      'usado', (select count(*) from public.servicos where salao_id = p_salao),
      'teto',  public.recurso_num(p_salao, 'max_servicos')),
    'mensagens', jsonb_build_object(
      'usado', public.mensagens_no_mes(p_salao),
      'teto',  public.teto_mensagens(p_salao),
      'tetoSalao', public.teto_mensagens_salao(p_salao)));
end $$;
revoke all on function public.uso_do_plano(uuid) from public, anon;
grant execute on function public.uso_do_plano(uuid) to authenticated;
drop function if exists public.notificacao_proxima(int);
create or replace function public.notificacao_proxima(p_lote int default 1)
returns table (id uuid, salao_id uuid, destino text, corpo text, tipo text,
               modelo text, variaveis jsonb)
language plpgsql security definer set search_path = public as $$
begin
  update public.notificacoes
     set status = 'cancelado', motivo = 'venceu antes de ser enviada'
   where status = 'pendente' and quando < now() - interval '6 hours';
  update public.notificacoes n
     set status = 'cancelado', motivo = 'o horário já passou'
    from public.agendamentos a
   where n.status = 'pendente'
     and n.tipo in ('confirmacao', 'lembrete', 'novo', 'lembrete_equipe')
     and n.agendamento_id = a.id
     and a.inicio <= now();
  update public.notificacoes
     set status = 'falhou', erro_codigo = 'sem_resposta',
         erro_msg = 'O envio começou e o servidor não respondeu. Não dá para '
                 || 'saber se chegou — por isso não foi repetida, para não '
                 || 'mandar duas vezes.'
   where status = 'enviando'
     and coalesce(proxima_em, quando + interval '1 hour') < now();
  return query
  with alvo as (
    select n.id
      from public.notificacoes n
     where n.status = 'pendente'
       and n.quando <= now()
       and (n.proxima_em is null or n.proxima_em <= now())
       and public.pode_enviar_tipo(n.salao_id, n.tipo)
       and not (n.agendamento_id is not null
                and n.quando > now() - interval '1 minute'
                and not exists (select 1 from public.agendamento_servicos s
                                 where s.agendamento_id = n.agendamento_id))
     order by n.quando
     limit greatest(1, p_lote)
     for update skip locked)
  update public.notificacoes n
     set status = 'enviando', tentativas = n.tentativas + 1,
         proxima_em = now() + interval '10 minutes'
    from alvo
   where n.id = alvo.id
  returning n.id, n.salao_id, n.destino, n.corpo, n.tipo,
            n.modelo, n.variaveis;
end $$;
create or replace function public.notificacao_resultado(
  p_id uuid, p_ok boolean, p_wam_id text default null,
  p_codigo text default null, p_msg text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v public.notificacoes%rowtype;
begin
  select * into v from public.notificacoes where id = p_id;
  if v.id is null then return; end if;
  if p_ok then
    update public.notificacoes
       set status = 'enviado', enviado_em = now(), wam_id = p_wam_id,
           erro_codigo = null, erro_msg = null
     where id = p_id;
  elsif v.tentativas >= 3 then
    update public.notificacoes
       set status = 'falhou', erro_codigo = p_codigo, erro_msg = p_msg
     where id = p_id;
  else
    update public.notificacoes
       set status = 'pendente', erro_codigo = p_codigo, erro_msg = p_msg,
           proxima_em = now() + make_interval(mins => v.tentativas * 5)
     where id = p_id;
  end if;
end $$;
drop function if exists public.notificacao_status(text, text);
create or replace function public.notificacao_status(
  p_wam_id text, p_status text,
  p_codigo text default null, p_msg text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_status = 'falhou' then
    update public.notificacoes
       set status = 'falhou', erro_codigo = p_codigo, erro_msg = p_msg
     where wam_id = p_wam_id and status = 'enviado';
    return;
  end if;
  if p_status not in ('entregue','lido') then return; end if;
  update public.notificacoes
     set status = p_status
   where wam_id = p_wam_id
     and status in ('enviado','entregue')
     and (p_status = 'lido' or status = 'enviado');
end $$;
revoke all on function public.notificacao_proxima(int)
  from public, anon, authenticated;
revoke all on function public.notificacao_resultado(uuid, boolean, text, text, text)
  from public, anon, authenticated;
revoke all on function public.notificacao_status(text, text, text, text)
  from public, anon, authenticated;
grant execute on function public.notificacao_proxima(int) to service_role;
grant execute on function public.notificacao_resultado(uuid, boolean, text, text, text)
  to service_role;
grant execute on function public.notificacao_status(text, text, text, text)
  to service_role;
comment on function public.uso_do_plano(uuid) is
  'Uso e teto de profissionais, clientes, serviços e mensagens do mês, num jsonb só.';
comment on function public.notificacao_proxima(int) is
  'Fila do worker. Só service_role: contorna o RLS para atender todos os restaurantes.';
comment on function public.notificacao_status(text, text, text, text) is
  'Webhook de status da Meta: entregue, lido e falhou, casados pelo wam_id. Nunca anda para trás.';

alter table public.cobrancas drop constraint if exists cobrancas_metodo_check;
alter table public.cobrancas
  add constraint cobrancas_metodo_check
  check (metodo in ('pix','boleto','cartao'));
drop index if exists public.ux_cobranca_aberta;
create unique index if not exists ux_cobranca_aberta
  on public.cobrancas(salao_id)
  where (status = 'pendente' and metodo <> 'cartao');
create or replace function public.minha_cobranca(p_salao uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  return jsonb_build_object(
    'aberta', (
      select to_jsonb(x) from (
        select c.id, c.plano, c.valor, c.metodo, c.vence_em, c.itens,
               c.pix_copia_cola, c.pix_qr_base64, c.boleto_url, c.linha_digitavel
          from public.cobrancas c
         where c.salao_id = p_salao and c.status = 'pendente'
           and c.metodo <> 'cartao'
           and c.vence_em > now()
         order by c.criada_em desc limit 1) x),
    'historico', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', h.id, 'plano', h.plano, 'valor', h.valor,
               'metodo', h.metodo, 'status', h.status, 'itens', h.itens,
               'pagaEm', h.paga_em, 'criadaEm', h.criada_em)
             order by h.criada_em desc)
        from (select * from public.cobrancas
               where salao_id = p_salao and status in ('paga','devolvida')
               order by criada_em desc limit 12) h), '[]'::jsonb));
end $$;
alter table public.assinaturas
  add column if not exists mp_preapproval text;
alter table public.assinaturas
  add column if not exists cartao_desde timestamptz;
create unique index if not exists ux_assinatura_preapproval
  on public.assinaturas(mp_preapproval)
  where mp_preapproval is not null;
create or replace function public.preparar_cartao(
  p_salao uuid, p_plano text, p_quem uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_preco numeric(10,2);
  v_nome  text;
  v_pre   text;
  v_pag   jsonb;
begin
  if p_quem is null then
    raise exception 'Assinatura sem responsável.' using errcode = 'check_violation';
  end if;
  if not exists (
        select 1 from public.vinculos v
         where v.perfil_id = p_quem and v.salao_id = p_salao
           and v.status = 'ativo' and v.papel in ('dono','admin'))
     and not public.is_super() then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  select preco_mes, nome into v_preco, v_nome
    from public.planos where codigo = p_plano;
  if v_preco is not null then v_preco := public.valor_da_mensalidade(p_salao, p_plano); end if;
  if v_preco is null then
    raise exception 'Plano não encontrado.' using errcode = 'check_violation';
  end if;
  if v_preco <= 0 then
    raise exception 'Este plano não é pago.' using errcode = 'check_violation';
  end if;
  select mp_preapproval into v_pre
    from public.assinaturas where salao_id = p_salao;
  if not found then
    raise exception 'Este restaurante não tem assinatura para renovar.'
      using errcode = 'check_violation';
  end if;
  v_pag := public.dados_do_pagador(p_salao);
  return jsonb_build_object(
    'plano',     p_plano,
    'nomePlano', v_nome,
    'valor',     v_preco,
    'email',     v_pag->>'email',
    'nome',      v_pag->>'nome',
    'jaLigado',  v_pre is not null);
end $$;
create or replace function public.ligar_cartao(
  p_salao uuid, p_preapproval text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_dono   uuid;
  v_atual  text;
  v_tocado uuid;
begin
  if p_salao is null or coalesce(p_preapproval,'') = '' then
    raise exception 'Faltou o restaurante ou a pré-aprovação.'
      using errcode = 'check_violation';
  end if;
  select salao_id into v_dono from public.assinaturas
   where mp_preapproval = p_preapproval;
  if v_dono is not null and v_dono <> p_salao then
    return jsonb_build_object('ok', false, 'motivo', 'preapproval_de_outro');
  end if;
  select mp_preapproval into v_atual from public.assinaturas
   where salao_id = p_salao;
  if v_atual is not null and v_atual <> p_preapproval then
    return jsonb_build_object('ok', false, 'motivo', 'ja_tem_outro');
  end if;
  update public.assinaturas
     set mp_preapproval = p_preapproval,
         cartao_desde   = coalesce(cartao_desde, now()),
         atualizado_em  = now()
   where salao_id = p_salao
  returning salao_id into v_tocado;
  if v_tocado is null then
    return jsonb_build_object('ok', false, 'motivo', 'salao_sem_assinatura');
  end if;
  return jsonb_build_object('ok', true, 'salao', p_salao);
end $$;
create or replace function public.cartao_do_salao(p_salao uuid, p_quem uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_pre text;
begin
  if p_quem is null then
    raise exception 'Consulta sem responsável.' using errcode = 'check_violation';
  end if;
  if not exists (
        select 1 from public.vinculos v
         where v.perfil_id = p_quem and v.salao_id = p_salao
           and v.status = 'ativo' and v.papel in ('dono','admin'))
     and not public.is_super() then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  select mp_preapproval into v_pre
    from public.assinaturas where salao_id = p_salao;
  return jsonb_build_object(
    'ligado', v_pre is not null, 'preapproval', v_pre);
end $$;
create or replace function public.cancelar_cartao(p_salao uuid, p_quem uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_tocado uuid;
begin
  if p_quem is null then
    raise exception 'Cancelamento sem responsável.' using errcode = 'check_violation';
  end if;
  if not exists (
        select 1 from public.vinculos v
         where v.perfil_id = p_quem and v.salao_id = p_salao
           and v.status = 'ativo' and v.papel in ('dono','admin'))
     and not public.is_super() then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  update public.assinaturas
     set mp_preapproval = null,
         cartao_desde   = null,
         atualizado_em  = now()
   where salao_id = p_salao
  returning salao_id into v_tocado;
  if v_tocado is null then
    return jsonb_build_object('ok', false, 'motivo', 'salao_sem_assinatura');
  end if;
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.desligar_cartao(p_preapproval text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_salao uuid;
begin
  if coalesce(p_preapproval,'') = '' then
    return jsonb_build_object('ok', false, 'motivo', 'sem_preapproval');
  end if;
  update public.assinaturas
     set mp_preapproval = null,
         cartao_desde   = null,
         atualizado_em  = now()
   where mp_preapproval = p_preapproval
  returning salao_id into v_salao;
  if v_salao is null then
    return jsonb_build_object('ok', true, 'motivo', 'nada_a_desligar');
  end if;
  return jsonb_build_object('ok', true, 'salao', v_salao);
end $$;
create or replace function public.registrar_recorrencia(
  p_preapproval text, p_mp_id text, p_valor numeric, p_status text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  a public.assinaturas;
  v_preco numeric(10,2);
  v_itens jsonb;
begin
  select * into a from public.assinaturas
   where mp_preapproval = p_preapproval
   for update;
  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'preapproval_desconhecida');
  end if;
  if exists (select 1 from public.cobrancas where mp_id = p_mp_id) then
    return jsonb_build_object('ok', true, 'motivo', 'ja_registrada');
  end if;
  if coalesce(public.preco_do_plano(a.salao_id, a.plano), 0) <= 0 then
    return jsonb_build_object('ok', false, 'motivo', 'plano_sem_preco');
  end if;
  v_itens := public.itens_que_batem(a.salao_id, a.plano, p_valor);
  v_preco := public.soma_dos_itens(v_itens);
  insert into public.cobrancas
    (salao_id, plano, valor, metodo, status, vence_em, mp_id, mp_status, itens)
  values (a.salao_id, a.plano, v_preco, 'cartao', 'pendente',
          now() + interval '7 days', p_mp_id, p_status, v_itens);
  return public.registrar_pagamento(p_mp_id, p_valor, p_status);
end $$;
create or replace function public.assinaturas_a_vencer(p_dias int default 5)
returns table (salao_id uuid, salao text, whatsapp text, plano text,
               valor numeric, vence_em date)
language sql security definer set search_path = public as $$
  select a.salao_id, s.nome, s.whatsapp, a.plano, pl.preco_mes, a.vence_em
    from public.assinaturas a
    join public.saloes s  on s.id = a.salao_id
    join public.planos pl on pl.codigo = a.plano
   where a.status = 'ativa'
     and a.vence_em is not null
     and a.vence_em <= current_date + p_dias
     and pl.preco_mes > 0
     and a.mp_preapproval is null
     and not exists (
       select 1 from public.cobrancas c
        where c.salao_id = a.salao_id and c.status = 'pendente'
          and c.metodo <> 'cartao'
          and c.vence_em > now())
   order by a.vence_em;
$$;
create or replace function public.meu_cartao(p_salao uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare a public.assinaturas;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  select * into a from public.assinaturas where salao_id = p_salao;
  if a.salao_id is null then return jsonb_build_object('ligado', false); end if;
  return jsonb_build_object(
    'ligado',   a.mp_preapproval is not null,
    'desde',    a.cartao_desde,
    'proxima',  a.vence_em,
    'plano',    a.plano);
end $$;
revoke all on function public.preparar_cartao(uuid, text, uuid)
  from public, anon, authenticated;
revoke all on function public.cartao_do_salao(uuid, uuid)
  from public, anon, authenticated;
revoke all on function public.ligar_cartao(uuid, text) from public, anon, authenticated;
revoke all on function public.cancelar_cartao(uuid, uuid) from public, anon, authenticated;
revoke all on function public.desligar_cartao(text) from public, anon, authenticated;
revoke all on function public.registrar_recorrencia(text, text, numeric, text)
  from public, anon, authenticated;
grant execute on function public.preparar_cartao(uuid, text, uuid) to service_role;
grant execute on function public.cartao_do_salao(uuid, uuid) to service_role;
grant execute on function public.ligar_cartao(uuid, text) to service_role;
grant execute on function public.cancelar_cartao(uuid, uuid) to service_role;
grant execute on function public.desligar_cartao(text) to service_role;
grant execute on function public.registrar_recorrencia(text, text, numeric, text)
  to service_role;
revoke all on function public.meu_cartao(uuid) from public, anon;
grant execute on function public.meu_cartao(uuid) to authenticated, service_role;
comment on function public.registrar_recorrencia(text, text, numeric, text) is
  'A cobrança mensal do cartão: cria a linha do mês e entrega ao registrar_pagamento.';
comment on function public.meu_cartao(uuid) is
  'Se o restaurante está no cartão e quando é a próxima. Não devolve o id da pré-aprovação.';

alter table public.produtos add column if not exists foto text;
alter table public.produtos add column if not exists descricao text;
alter table public.produtos add column if not exists categoria text;
alter table public.produtos
  add column if not exists venda_online boolean not null default false;
create index if not exists ix_produto_salao
  on public.produtos(salao_id) where ativo;
comment on column public.produtos.venda_online is
  'Se aparece na loja da página pública. Nasce falso de propósito.';
update public.planos set recursos = recursos || jsonb_build_object('max_produtos', 0)
  where codigo = 'gratuito';
update public.planos set recursos = recursos || jsonb_build_object('max_produtos', 50)
  where codigo in ('trial','individual','basico');
update public.planos set recursos = recursos || jsonb_build_object('max_produtos', 100)
  where codigo = 'duo';
update public.planos set recursos = recursos || jsonb_build_object('max_produtos', 200)
  where codigo = 'time';
update public.planos set recursos = recursos || jsonb_build_object('max_produtos', 350)
  where codigo = 'equipe';
update public.planos set recursos = recursos || jsonb_build_object('max_produtos', 500)
  where codigo = 'salao';
create or replace function public.checar_limite_produtos()
returns trigger language plpgsql security definer set search_path = public as $$
declare teto int; usados int;
begin
  teto := public.recurso_num(new.salao_id, 'max_produtos');
  if teto is null then return new; end if;
  select count(*) into usados from public.produtos where salao_id = new.salao_id;
  if usados >= teto then
    raise exception 'O seu plano cobre % produtos, e o restaurante já tem %. Mude de plano para cadastrar mais.',
      teto, usados using errcode = 'check_violation';
  end if;
  return new;
end $$;
drop trigger if exists tg_limite_produtos on public.produtos;
create trigger tg_limite_produtos before insert on public.produtos
  for each row execute function public.checar_limite_produtos();
create or replace function public.uso_do_plano(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_plano text;
  v_nome  text;
  v_preco numeric;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  select a.plano, pl.nome, pl.preco_mes into v_plano, v_nome, v_preco
    from public.assinaturas a
    join public.planos pl on pl.codigo = a.plano
   where a.salao_id = p_salao;
  return jsonb_build_object(
    'plano', v_plano, 'nome', v_nome, 'precoMes', v_preco,
    'profissionais', jsonb_build_object(
      'usado', (select count(*) from public.profissionais
                 where salao_id = p_salao and ativo),
      'teto',  (select max_profissionais from public.planos where codigo = v_plano)),
    'clientes', jsonb_build_object(
      'usado', (select count(*) from public.clientes where salao_id = p_salao),
      'teto',  public.recurso_num(p_salao, 'max_clientes')),
    'servicos', jsonb_build_object(
      'usado', (select count(*) from public.servicos where salao_id = p_salao),
      'teto',  public.recurso_num(p_salao, 'max_servicos')),
    'produtos', jsonb_build_object(
      'usado', (select count(*) from public.produtos where salao_id = p_salao),
      'teto',  public.recurso_num(p_salao, 'max_produtos')),
    'mensagens', jsonb_build_object(
      'usado', public.mensagens_no_mes(p_salao),
      'teto',  public.teto_mensagens(p_salao),
      'tetoSalao', public.teto_mensagens_salao(p_salao),
      'renovaEm', (select (c.fim at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date
                     from public.ciclo_mensagens(p_salao) c, public.saloes s
                    where s.id = p_salao
                      and not exists (select 1 from public.assinaturas a
                                       where a.salao_id = p_salao and a.status = 'trial'))));
end $$;
revoke all on function public.uso_do_plano(uuid) from public, anon;
grant execute on function public.uso_do_plano(uuid) to authenticated;
revoke all on function public.checar_limite_produtos() from public, anon, authenticated;

alter table public.servicos
  add column if not exists dias smallint[];
create table if not exists public.precos_regras (
  id              uuid primary key default gen_random_uuid(),
  salao_id        uuid not null references public.saloes(id) on delete cascade,
  servico_id      uuid not null references public.servicos(id) on delete cascade,
  profissional_id uuid references public.profissionais(id) on delete cascade,
  preco           numeric(10,2) not null check (preco >= 0),
  de              date,
  ate             date,
  dias            smallint[],
  hora_ini        int,
  hora_fim        int,
  ativo           boolean not null default true,
  criado_em       timestamptz not null default now(),
  constraint preco_regra_vigencia  check (de is null or ate is null or ate >= de),
  constraint preco_regra_faixa     check (
    (hora_ini is null and hora_fim is null)
    or (hora_ini is not null and hora_fim is not null
        and hora_ini >= 0 and hora_fim <= 1440 and hora_fim > hora_ini)),
  constraint preco_regra_dias      check (
    dias is null or (array_length(dias, 1) between 1 and 7
                     and 0 <= all(dias) and 7 > all(dias)))
);
alter table public.produtos
  add column if not exists preco_visivel boolean not null default true;
create or replace function public.vitrine(p_slug text)
returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'salao', jsonb_build_object(
      'id', s.id, 'slug', s.slug, 'nome', s.nome, 'tipo', s.tipo,
      'selo', not coalesce(public.recurso_bool(s.id, 'aparencia'), false),
      'logo', s.logo, 'capa', s.capa,
      'telefone', s.telefone, 'whatsapp', s.whatsapp,
      'endereco', s.endereco, 'fuso', s.fuso,
      'diasLiberados', public.dias_liberados(s.id),
      'cor',  c.cfg->>'cor',
      'tema', c.cfg->>'tema',
      'precoNaCapa', lower(btrim(coalesce(c.cfg->>'precoNaCapa', 'false')))
                       in ('true', 't', '1', 'yes', 'sim'),
      'fundo', c.cfg->>'fundo',
      'brilho', lower(btrim(coalesce(c.cfg->>'brilho', 'true')))
                  not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'letra', c.cfg->>'letra',
      'slideDe', c.cfg->>'slideDe',
      'galeria', coalesce(c.cfg->'galeria', '[]'::jsonb),
      'capaFoco', case when c.cfg->>'capaFoco' ~ '^[0-9]+$'
                       then (c.cfg->>'capaFoco')::int end,
      'veu', case when c.cfg->>'veu' ~ '^[0-9]+$'
                  then (c.cfg->>'veu')::int end,
      'cartoes', c.cfg->>'cartoes',
      'moldura', coalesce(c.cfg->>'moldura', 'reta'),
      'loja', lower(btrim(coalesce(c.cfg->>'loja', 'true')))
                not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'usaServicos', lower(btrim(coalesce(c.cfg->>'usaServicos', 'true')))
                       not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'destaques', coalesce(c.cfg->'destaques', '[]'::jsonb),
      'passoHorarios', case
        when c.cfg->>'passoHorarios' in ('15','30','60')
          then (c.cfg->>'passoHorarios')::int else 15 end,
      'exigeSenha', lower(btrim(coalesce(c.cfg->>'exigeSenha', 'false')))
                      in ('true', 't', '1', 'sim', 'yes'),
      'cores',     coalesce(c.cfg->'cores', '{}'::jsonb),
      'modo',      coalesce(c.cfg->>'modo', 'atual'),
      'logoForma', coalesce(c.cfg->>'logoForma', 'circular'),
      'logoBorda', coalesce(c.cfg->>'logoBorda', 'media'),
      'slideForma', coalesce(c.cfg->>'slideForma', 'panoramico'),
      'fitaMetal',  coalesce(c.cfg->>'fitaMetal', 'media'),
      'fitaBrilho', lower(btrim(coalesce(c.cfg->>'fitaBrilho', 'true')))
                      not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'fitaTempo',  coalesce(c.cfg->>'fitaTempo', 'media'),
      'fitaCor',    c.cfg->>'fitaCor',
      'fitaBorda',  coalesce(c.cfg->>'fitaBorda', 'reta'),
      'fundoTipo', coalesce(c.cfg->>'fundoTipo', 'cor'),
      'gradiente', c.cfg->>'gradiente'
    )
    || jsonb_build_object(
      'funcionamento', case when jsonb_typeof(c.cfg->'funcionamento') = 'object'
                            then c.cfg->'funcionamento' end,
      'pagamentos',    case when jsonb_typeof(c.cfg->'pagamentos') = 'object'
                            then c.cfg->'pagamentos' end,
      'sobre',     nullif(left(btrim(coalesce(c.cfg->>'sobre', '')), 600), ''),
      'instagram', nullif(left(regexp_replace(coalesce(c.cfg->>'instagram', ''),
                                              '[^A-Za-z0-9._]', '', 'g'), 30), ''),
      'capaForma', case when c.cfg->>'capaForma' = 'reta' then 'reta' end,
      'atalhos', case when jsonb_typeof(c.cfg->'atalhos') = 'object'
                      then c.cfg->'atalhos' end,
      'rodape', case when jsonb_typeof(c.cfg->'rodape') = 'object'
                     then c.cfg->'rodape' end,
      'botaoProdutos', case when c.cfg->>'botaoProdutos' = 'metal' then 'metal' end,
      'pularComQuem', lower(btrim(coalesce(c.cfg->>'pularComQuem', 'false')))
                        in ('true', 't', '1', 'yes', 'sim'),
      'intro', case when jsonb_typeof(c.cfg->'intro') = 'object'
                    then c.cfg->'intro' end
    ),
    'produtos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', pr.id, 'nome', pr.nome, 'marca', pr.marca,
               'descricao', pr.descricao, 'foto', pr.foto,
               'categoria', nullif(btrim(pr.categoria), ''),
               'preco', case when pr.preco_visivel then pr.preco else null end)
             order by pr.nome)
        from public.produtos pr
       where pr.salao_id = s.id and pr.ativo and pr.venda_online
         and lower(btrim(coalesce(c.cfg->>'loja', 'true')))
               not in ('false', 'f', '0', 'no', 'nao', 'não')), '[]'::jsonb),
    'servicos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', v.id, 'nome', v.nome, 'categoria', v.categoria,
               'descricao', v.descricao, 'duracaoMin', v.duracao_min,
               'preco', v.preco, 'foto', v.foto,
               'dias', case when v.dias is null or cardinality(v.dias) = 0
                            then null else to_jsonb(v.dias) end,
               'precoPorProf', (
                 select jsonb_object_agg(sp.profissional_id, sp.preco)
                   from public.servicos_profissionais sp
                   join public.profissionais p2 on p2.id = sp.profissional_id
                  where sp.servico_id = v.id and sp.preco is not null
                    and sp.preco <> v.preco and p2.ativo and p2.aceita_online),
               'regras', (
                 select jsonb_agg(jsonb_build_object(
                          'profissionalId', r.profissional_id, 'preco', r.preco,
                          'de', r.de, 'ate', r.ate,
                          'dias', case when r.dias is null
                                         or cardinality(r.dias) = 0
                                       then null else to_jsonb(r.dias) end,
                          'horaIni', r.hora_ini, 'horaFim', r.hora_fim)
                        order by (case when r.profissional_id is not null then 8 else 0 end)
                               + (case when r.dias is not null
                                        and cardinality(r.dias) > 0 then 4 else 0 end)
                               + (case when r.hora_ini is not null then 2 else 0 end)
                               + (case when r.de is not null or r.ate is not null
                                       then 1 else 0 end) desc,
                                 r.criado_em desc, r.id desc)
                   from public.precos_regras r
                  where r.servico_id = v.id and r.ativo
                    and (r.ate is null or r.ate >= public.hoje_no_salao(s.id))
                    and (r.de  is null or r.de  <= public.hoje_no_salao(s.id)
                                               + public.dias_liberados(s.id))),
               'precoMin', least(
                 v.preco,
                 (select min(r2.preco) from public.precos_regras r2
                   where r2.ativo and r2.servico_id = v.id
                     and (r2.de  is null or r2.de  <= public.hoje_no_salao(s.id)
                                                    + public.dias_liberados(s.id))
                     and (r2.ate is null or r2.ate >= public.hoje_no_salao(s.id))),
                 (select min(sp.preco) from public.servicos_profissionais sp
                   join public.profissionais p3 on p3.id = sp.profissional_id
                  where sp.servico_id = v.id and sp.preco is not null
                    and p3.ativo and p3.aceita_online)))
             order by v.categoria nulls last, v.nome)
        from public.servicos v
       where v.salao_id = s.id and v.ativo and v.aceita_online
         and lower(btrim(coalesce(c.cfg->>'usaServicos', 'true')))
               not in ('false', 'f', '0', 'no', 'nao', 'não')), '[]'::jsonb),
    'profissionais', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'nome', coalesce(p.apelido, p.nome),
               'foto', p.foto,
               'servicos', (select coalesce(jsonb_agg(sp.servico_id), '[]'::jsonb)
                              from public.servicos_profissionais sp
                             where sp.profissional_id = p.id))
             order by p.criado_em, p.id)
        from public.profissionais p
       where p.salao_id = s.id and p.ativo and p.aceita_online
         and public.profissional_na_cota(p.id)), '[]'::jsonb)
  )
  from public.saloes s
  cross join lateral (select
      case when coalesce(public.recurso_bool(s.id, 'aparencia'), false) then coalesce(s.cfg, '{}'::jsonb)
           else coalesce(s.cfg, '{}'::jsonb) - array[
             'atalhos','botaoProdutos','brilho','capaFoco','capaForma','cartoes','cor',
             'cores','fitaBorda','fitaBrilho','fitaCor','fitaMetal','fitaTempo','fundo',
             'fundoTipo','galeria','gradiente','intro','letra','logoBorda','logoForma',
             'modo','moldura','rodape','slideDe','slideForma','tema','veu']
      end
      || case when coalesce(public.recurso_bool(s.id, 'loja'), false) then '{}'::jsonb
              else '{"loja": "false"}'::jsonb end as cfg) c
  where s.slug = p_slug and s.status = 'ativo'
$$;

create or replace function public.tg_comanda_estoque()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_sinal int;
begin
  if old.status <> 'fechada' and new.status = 'fechada' then
    v_sinal := -1;
  elsif old.status = 'fechada' and new.status <> 'fechada' then
    v_sinal := 1;
  else
    return null;
  end if;
  update public.produtos p
     set estoque = p.estoque + v_sinal * i.total_qtd
    from (select ci.produto_id, sum(ci.qtd) as total_qtd
            from public.comanda_itens ci
           where ci.comanda_id = new.id
             and ci.tipo = 'produto'
             and ci.produto_id is not null
           group by ci.produto_id) i
   where p.id = i.produto_id;
  return null;
end $$;
drop trigger if exists tg_comanda_estoque on public.comandas;
create trigger tg_comanda_estoque
  after update of status on public.comandas
  for each row execute function public.tg_comanda_estoque();
revoke all on function public.tg_comanda_estoque() from public, anon, authenticated;
comment on function public.tg_comanda_estoque() is
  'Baixa o estoque ao fechar a comanda e devolve ao reabrir. Nunca recusa o fechamento.';

create table if not exists public.pacotes (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  nome          text not null,
  descricao     text,
  preco         numeric(10,2) not null default 0,
  sessoes       int not null,
  validade_dias int not null default 90,
  dias          smallint[] not null default '{0,1,2,3,4,5,6}',
  so_nos_dias   boolean not null default false,
  ativo         boolean not null default true,
  criado_em     timestamptz not null default now(),
  constraint pacotes_sessoes_check   check (sessoes between 1 and 365),
  constraint pacotes_validade_check  check (validade_dias between 1 and 3650),
  constraint pacotes_preco_check     check (preco >= 0),
  constraint pacotes_dias_check      check (
    array_length(dias, 1) between 1 and 7
    and dias <@ array[0,1,2,3,4,5,6]::smallint[])
);
create index if not exists ix_pacote_salao on public.pacotes(salao_id) where ativo;
alter table public.pacotes
  add column if not exists so_nos_dias boolean not null default false;
create table if not exists public.pacote_servicos (
  id         uuid not null default gen_random_uuid(),
  pacote_id  uuid not null references public.pacotes(id)  on delete cascade,
  servico_id uuid not null references public.servicos(id) on delete cascade,
  primary key (pacote_id, servico_id)
);
create unique index if not exists ux_pacserv_id on public.pacote_servicos(id);
create table if not exists public.pacote_clientes (
  id           uuid primary key default gen_random_uuid(),
  pacote_id    uuid not null references public.pacotes(id)  on delete cascade,
  cliente_id   uuid not null references public.clientes(id) on delete cascade,
  sessoes      int  not null,
  vence_em     date not null,
  criado_em    timestamptz not null default now(),
  cancelado_em timestamptz,
  constraint pacote_clientes_sessoes_check check (sessoes between 1 and 365)
);
create index if not exists ix_pacote_cliente
  on public.pacote_clientes(cliente_id) where cancelado_em is null;
alter table public.agendamentos
  add column if not exists pacote_cliente_id uuid
    references public.pacote_clientes(id) on delete set null;
create index if not exists ix_agend_pacote
  on public.agendamentos(pacote_cliente_id)
  where pacote_cliente_id is not null;
create or replace function public.pacote_sessoes_restantes(p_pacote_cliente uuid)
returns int language sql stable security definer set search_path = public as $$
  select greatest(0, pc.sessoes - (
      select count(*) from public.agendamentos a
       where a.pacote_cliente_id = pc.id
         and a.status in ('pendente','confirmado','em_atendimento','concluido','faltou')
         and a.arquivado_em is null))
    from public.pacote_clientes pc
   where pc.id = p_pacote_cliente
$$;
create or replace function public.pacote_que_cobre(
  p_cliente uuid, p_servicos uuid[], p_quando timestamptz)
returns uuid language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso text;
  v_data date;
  v_dia  smallint;
  v_id   uuid;
begin
  if p_cliente is null or p_servicos is null or cardinality(p_servicos) = 0 then
    return null;
  end if;
  select sa.fuso into v_fuso
    from public.clientes c
    join public.saloes sa on sa.id = c.salao_id
   where c.id = p_cliente;
  if v_fuso is null then return null; end if;
  v_data := (p_quando at time zone v_fuso)::date;
  v_dia  := extract(dow from v_data)::smallint;
  select pc.id into v_id
    from public.pacote_clientes pc
    join public.pacotes p on p.id = pc.pacote_id
   where pc.cliente_id = p_cliente
     and pc.cancelado_em is null
     and pc.vence_em >= v_data
     and p.ativo
     and v_dia = any(p.dias)
     and not exists (
       select 1 from unnest(p_servicos) as pedido(id)
        where not exists (
          select 1 from public.pacote_servicos ps
           where ps.pacote_id = p.id and ps.servico_id = pedido.id))
     and public.pacote_sessoes_restantes(pc.id) > 0
   order by pc.vence_em, pc.criado_em
   limit 1;
  return v_id;
end $$;
create or replace function public.dias_por_extenso(p_dias smallint[])
returns text language plpgsql immutable set search_path = public as $$
declare v_nomes text[]; v_n int;
begin
  select array_agg(x.nome order by x.d) into v_nomes
    from (select distinct d,
                 (array['domingo','segunda','terça','quarta',
                        'quinta','sexta','sábado'])[d + 1] as nome
            from unnest(coalesce(p_dias, '{}'::smallint[])) as d
           where d between 0 and 6) x;
  v_n := coalesce(array_length(v_nomes, 1), 0);
  if v_n = 0 then return ''; end if;
  if v_n = 1 then return v_nomes[1]; end if;
  return array_to_string(v_nomes[1:v_n - 1], ', ') || ' e ' || v_nomes[v_n];
end $$;
create or replace function public.pacote_fora_do_dia(
  p_cliente uuid, p_servicos uuid[], p_quando timestamptz)
returns text language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso text;
  v_data date;
  v_dia  smallint;
  v_nome text;
  v_dias smallint[];
begin
  if p_cliente is null or p_servicos is null or cardinality(p_servicos) = 0 then
    return null;
  end if;
  select sa.fuso into v_fuso
    from public.clientes c
    join public.saloes sa on sa.id = c.salao_id
   where c.id = p_cliente;
  if v_fuso is null then return null; end if;
  v_data := (p_quando at time zone v_fuso)::date;
  v_dia  := extract(dow from v_data)::smallint;
  select p.nome, p.dias into v_nome, v_dias
    from public.pacote_clientes pc
    join public.pacotes p on p.id = pc.pacote_id
   where pc.cliente_id = p_cliente
     and pc.cancelado_em is null
     and pc.vence_em >= v_data
     and p.ativo
     and p.so_nos_dias
     and not (v_dia = any(p.dias))
     and not exists (
       select 1 from unnest(p_servicos) as pedido(id)
        where not exists (
          select 1 from public.pacote_servicos ps
           where ps.pacote_id = p.id and ps.servico_id = pedido.id))
     and public.pacote_sessoes_restantes(pc.id) > 0
   order by pc.vence_em, pc.criado_em
   limit 1;
  if v_nome is null then return null; end if;
  return format(
    'Seu pacote %s vale %s. Para marcar fora desses dias, chame o restaurante no '
    || 'WhatsApp — dá para atender pagando.',
    v_nome, public.dias_por_extenso(v_dias));
end $$;
drop function if exists public.meus_pacotes(uuid);
create or replace function public.meus_pacotes(p_salao uuid)
returns table (id uuid, nome text, servicos uuid[], dias smallint[],
               vence_em date, restantes int, so_nos_dias boolean)
language sql stable security definer set search_path = public as $$
  select pc.id, p.nome,
         (select coalesce(array_agg(ps.servico_id), '{}')
            from public.pacote_servicos ps where ps.pacote_id = p.id),
         p.dias, pc.vence_em, public.pacote_sessoes_restantes(pc.id),
         p.so_nos_dias
    from public.pacote_clientes pc
    join public.pacotes  p on p.id = pc.pacote_id
    join public.clientes c on c.id = pc.cliente_id
   where c.salao_id = p_salao
     and c.perfil_id = auth.uid()
     and auth.uid() is not null
     and pc.cancelado_em is null
     and pc.vence_em >= public.hoje_no_salao(p_salao)
     and p.ativo
     and public.pacote_sessoes_restantes(pc.id) > 0
   order by pc.vence_em
$$;
create or replace function public.vender_pacote(p_pacote uuid, p_cliente uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_salao uuid; v_sess int; v_val int; v_id uuid;
begin
  select p.salao_id, p.sessoes, p.validade_dias into v_salao, v_sess, v_val
    from public.pacotes p where p.id = p_pacote and p.ativo;
  if v_salao is null then
    raise exception 'Pacote não encontrado ou desativado.'
      using errcode = 'check_violation';
  end if;
  if not public.e_gestor(v_salao) then
    raise exception 'Só o proprietário ou um administrador pode vender pacote.'
      using errcode = 'insufficient_privilege';
  end if;
  perform public.exigir_recurso(v_salao, 'pacotes', 'Vender pacote');
  if not exists (select 1 from public.clientes c
                  where c.id = p_cliente and c.salao_id = v_salao) then
    raise exception 'Esta cliente não é deste restaurante.'
      using errcode = 'check_violation';
  end if;
  insert into public.pacote_clientes (pacote_id, cliente_id, sessoes, vence_em)
       values (p_pacote, p_cliente, v_sess,
               public.hoje_no_salao(v_salao) + v_val)
    returning pacote_clientes.id into v_id;
  return v_id;
end $$;
create or replace function public.cancelar_pacote_cliente(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_salao uuid;
begin
  select c.salao_id into v_salao
    from public.pacote_clientes pc
    join public.clientes c on c.id = pc.cliente_id
   where pc.id = p_id;
  if v_salao is null then return; end if;
  if not public.e_gestor(v_salao) then
    raise exception 'Só o proprietário ou um administrador pode cancelar pacote.'
      using errcode = 'insufficient_privilege';
  end if;
  update public.pacote_clientes set cancelado_em = now()
   where id = p_id and cancelado_em is null;
  update public.agendamentos
     set status = 'cancelado', cancelado_motivo = 'pacote cancelado'
   where pacote_cliente_id = p_id
     and status in ('pendente', 'confirmado')
     and inicio > now();
end $$;
alter table public.pacotes          enable row level security;
alter table public.pacote_servicos  enable row level security;
alter table public.pacote_clientes  enable row level security;
create or replace function public.tg_pacote_do_plano() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.exigir_recurso(new.salao_id, 'pacotes', 'Pacote');
  return new;
end $$;
drop trigger if exists tg_pacote_do_plano on public.pacotes;
create trigger tg_pacote_do_plano before insert on public.pacotes
  for each row execute function public.tg_pacote_do_plano();
drop policy if exists pacotes_ler on public.pacotes;
create policy pacotes_ler on public.pacotes
  for select using (public.e_equipe(salao_id));
drop policy if exists pacotes_escrever on public.pacotes;
create policy pacotes_escrever on public.pacotes
  for all using (public.e_gestor(salao_id)) with check (public.e_gestor(salao_id));
drop policy if exists pservicos_ler on public.pacote_servicos;
create policy pservicos_ler on public.pacote_servicos
  for select using (exists (select 1 from public.pacotes p
                             where p.id = pacote_id and public.e_equipe(p.salao_id)));
drop policy if exists pservicos_escrever on public.pacote_servicos;
create policy pservicos_escrever on public.pacote_servicos
  for all using (exists (select 1 from public.pacotes p
                          where p.id = pacote_id and public.e_gestor(p.salao_id)))
  with check (exists (select 1 from public.pacotes p
                       where p.id = pacote_id and public.e_gestor(p.salao_id)));
drop policy if exists pclientes_ler on public.pacote_clientes;
create policy pclientes_ler on public.pacote_clientes
  for select using (exists (select 1 from public.clientes c
                             where c.id = cliente_id and public.e_equipe(c.salao_id)));
drop policy if exists pclientes_escrever on public.pacote_clientes;
create policy pclientes_escrever on public.pacote_clientes
  for all using (exists (select 1 from public.clientes c
                          where c.id = cliente_id and public.e_gestor(c.salao_id)))
  with check (exists (select 1 from public.clientes c
                       where c.id = cliente_id and public.e_gestor(c.salao_id)));
grant select, insert, update, delete on public.pacotes         to authenticated;
grant select, insert, update, delete on public.pacote_servicos to authenticated;
grant select, insert, update, delete on public.pacote_clientes to authenticated;
revoke all on function public.pacote_sessoes_restantes(uuid) from public, anon;
revoke all on function public.pacote_que_cobre(uuid, uuid[], timestamptz) from public, anon;
revoke all on function public.pacote_fora_do_dia(uuid, uuid[], timestamptz) from public, anon;
revoke all on function public.meus_pacotes(uuid)              from public, anon;
revoke all on function public.vender_pacote(uuid, uuid)       from public, anon;
revoke all on function public.cancelar_pacote_cliente(uuid)   from public, anon;
grant execute on function public.pacote_sessoes_restantes(uuid) to authenticated;
grant execute on function public.meus_pacotes(uuid)             to authenticated;
grant execute on function public.vender_pacote(uuid, uuid)      to authenticated;
grant execute on function public.cancelar_pacote_cliente(uuid)  to authenticated;
comment on function public.pacote_que_cobre(uuid, uuid[], timestamptz) is
  'Qual pacote da cliente cobre estes serviços neste dia. NÃO confere identidade — quem chama é que exige perfil_id = auth.uid().';
comment on function public.pacote_fora_do_dia(uuid, uuid[], timestamptz) is
  'Frase de recusa quando o pacote tem so_nos_dias e o dia está fora da lista. NULL quando não há nada a barrar. Só o link usa: a recepção marca por fora.';
comment on table public.pacotes is
  'Pacotes que o restaurante vende. `dias` no padrão do Postgres: 0=domingo. `so_nos_dias` faz o link recusar fora dos dias; o painel marca assim mesmo.';

create or replace function public.usa_comanda(p_salao uuid)
returns boolean language sql stable set search_path = public as $$
  select coalesce(
    (select lower(btrim(coalesce(sa.cfg->>'usaComanda', 'true')))
              not in ('false', 'f', '0', 'no', 'nao', 'não')
       from public.saloes sa where sa.id = p_salao),
    true)
    and coalesce(public.recurso_bool(p_salao, 'caixa'), false)
$$;
comment on function public.usa_comanda(uuid) is
  'O restaurante trabalha com comanda e caixa? cfg.usaComanda, padrão LIGADO. Desligado, o atendimento concluído vira comanda sozinho.';
do $$
declare v_nome text;
begin
  select con.conname into v_nome
    from pg_constraint con
   where con.conrelid = 'public.pagamentos'::regclass
     and con.contype = 'c'
     and con.conkey = array[(select a.attnum from pg_attribute a
                              where a.attrelid = 'public.pagamentos'::regclass
                                and a.attname = 'forma')]
   limit 1;
  if v_nome is not null then
    execute format('alter table public.pagamentos drop constraint %I', v_nome);
  end if;
end $$;
alter table public.pagamentos
  add constraint pagamentos_forma_check
  check (forma in ('dinheiro','pix','debito','credito',
                   'transferencia','cortesia','pacote','nao_informado',
                   'crediario'));
alter table public.comandas
  add column if not exists automatica boolean not null default false;
comment on column public.comandas.automatica is
  'Nasceu sozinha ao concluir o atendimento, num restaurante sem comanda. Desmarcar o atendimento a apaga.';
create or replace function public.tg_agendamento_sem_comanda()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_comanda uuid;
  v_total   numeric(10,2);
begin
  if coalesce(old.status, '') = 'concluido' and new.status <> 'concluido' then
    delete from public.comandas c
     where c.agendamento_id = new.id and c.automatica;
    return new;
  end if;
  if new.status <> 'concluido' or coalesce(old.status, '') = 'concluido' then
    return new;
  end if;
  if public.usa_comanda(new.salao_id) then return new; end if;
  if new.cliente_id is null then return new; end if;
  if new.pacote_cliente_id is not null then return new; end if;
  if exists (select 1 from public.comandas c
              where c.agendamento_id = new.id) then return new; end if;
  select round(coalesce(sum(s.preco), 0), 2) into v_total
    from public.agendamento_servicos s
   where s.agendamento_id = new.id;
  v_total := v_total - least(coalesce(new.desconto, 0), coalesce(v_total, 0));
  if v_total is null or v_total <= 0 then return new; end if;
  insert into public.comandas (salao_id, agendamento_id, cliente_id, automatica,
                               desconto, desconto_motivo)
       values (new.salao_id, new.id, new.cliente_id, true, coalesce(new.desconto, 0),
               (select 'Cupom ' || cp.codigo from public.cupons cp where cp.id = new.cupom_id))
    returning id into v_comanda;
  insert into public.comanda_itens (comanda_id, tipo, servico_id, descricao,
                                    qtd, preco_unit, profissional_id)
  select v_comanda, 'servico', s.servico_id,
         coalesce(sv.nome, 'Serviço'), 1, s.preco, new.profissional_id
    from public.agendamento_servicos s
    left join public.servicos sv on sv.id = s.servico_id
   where s.agendamento_id = new.id
   order by s.ordem;
  insert into public.pagamentos (comanda_id, forma, valor)
       values (v_comanda, 'nao_informado', v_total);
  update public.comandas
     set status = 'fechada', fechada_em = now()
   where id = v_comanda;
  return new;
end $$;
drop trigger if exists tg_agend_sem_comanda on public.agendamentos;
create trigger tg_agend_sem_comanda
  after update of status on public.agendamentos
  for each row execute function public.tg_agendamento_sem_comanda();
revoke all on function public.usa_comanda(uuid) from public, anon, authenticated;
grant execute on function public.usa_comanda(uuid) to service_role;

create or replace function public.confirma_automatico(p_salao uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(
    (select lower(btrim(coalesce(sa.cfg->>'confirmaAuto', 'true')))
              not in ('false', 'f', '0', 'no', 'nao', 'não')
       from public.saloes sa where sa.id = p_salao),
    true)
$$;
comment on function public.confirma_automatico(uuid) is
  'O link confirma sozinho? cfg.confirmaAuto, padrão SIM. Desligado, o agendamento nasce pendente e espera o restaurante.';
drop trigger if exists tg_notif_agend_confirmado on public.agendamentos;
create trigger tg_notif_agend_confirmado
  after update of status on public.agendamentos
  for each row
  when (new.status = 'confirmado' and old.status is distinct from 'confirmado')
  execute function public.tg_notificar_agendamento();
revoke all on function public.confirma_automatico(uuid) from public;
grant execute on function public.confirma_automatico(uuid) to anon, authenticated;

create or replace function public.painel_grafico(p_salao uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso  text;
  v_hoje  date;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  select fuso into v_fuso from public.saloes where id = p_salao;
  v_fuso := coalesce(v_fuso, 'America/Sao_Paulo');
  v_hoje := (now() at time zone v_fuso)::date;
  return jsonb_build_object(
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
    'pendentes', (
      select count(*) from public.agendamentos a
       where a.salao_id = p_salao and a.status = 'pendente'
         and (a.inicio at time zone v_fuso)::date >= v_hoje),
    'hojeRestam', (
      select count(*) from public.agendamentos a
       where a.salao_id = p_salao
         and a.status in ('pendente','confirmado','em_atendimento')
         and (a.inicio at time zone v_fuso)::date = v_hoje),
    'topServicos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'nome', x.nome, 'qtd', x.qtd, 'valor', x.valor)
             order by x.valor desc)
        from (select coalesce(s.nome, i.descricao, 'Serviço') as nome,
                     count(*) as qtd,
                     round(sum(i.total), 2) as valor
                from public.comanda_itens i
                join public.comandas c on c.id = i.comanda_id
                left join public.servicos s on s.id = i.servico_id
               where c.salao_id = p_salao and c.status = 'fechada'
                 and i.tipo = 'servico'
                 and (c.fechada_em at time zone v_fuso)::date >= v_hoje - 90
               group by 1
               order by 3 desc
               limit 5) x), '[]'::jsonb),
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
revoke all on function public.painel_grafico(uuid) from public, anon;
grant execute on function public.painel_grafico(uuid) to authenticated;

comment on column public.servicos.dias is
  'Dias da semana em que o LINK oferece este serviço (0=domingo). NULL ou vazio = todos os dias. A recepção nunca é limitada por isto.';
create or replace function public.servico_fora_do_dia(
  p_servicos uuid[], p_data date)
returns text language plpgsql stable security definer set search_path = public as $$
declare
  v_dia   smallint;
  v_nome  text;
  v_dias  smallint[];
begin
  if p_servicos is null or cardinality(p_servicos) = 0 or p_data is null then
    return null;
  end if;
  v_dia := extract(dow from p_data)::smallint;
  select s.nome, s.dias into v_nome, v_dias
    from public.servicos s
   where s.id = any(p_servicos)
     and s.dias is not null
     and cardinality(s.dias) > 0
     and not (v_dia = any(s.dias))
   order by s.nome
   limit 1;
  if v_nome is null then return null; end if;
  return format(
    '%s: só %s. Escolha um desses dias, tire este serviço do pedido, '
    || 'ou chame o restaurante no WhatsApp.',
    v_nome, public.dias_por_extenso(v_dias));
end $$;
comment on function public.servico_fora_do_dia(uuid[], date) is
  'Frase de recusa quando algum serviço do pedido não é feito no dia da semana pedido. NULL quando não há nada a barrar. Só o link usa: a recepção marca por fora.';
revoke all on function public.servico_fora_do_dia(uuid[], date) from public;
create or replace function public.servico_fora_do_periodo(
  p_servicos uuid[], p_de date, p_ate date)
returns text language plpgsql stable security definer set search_path = public as $$
declare v_dia date;
begin
  if p_servicos is null or cardinality(p_servicos) = 0
     or p_de is null or p_ate is null or p_ate < p_de then
    return null;
  end if;
  for v_dia in select d::date from generate_series(p_de, p_ate, interval '1 day') d
  loop
    if public.servico_fora_do_dia(p_servicos, v_dia) is null then
      return null;
    end if;
  end loop;
  return public.servico_fora_do_dia(p_servicos, p_de);
end $$;
comment on function public.servico_fora_do_periodo(uuid[], date, date) is
  'Frase de recusa quando NENHUM dia do período serve para os serviços pedidos. NULL quando pelo menos um serve. Usada pela lista de espera.';
revoke all on function public.servico_fora_do_periodo(uuid[], date, date) from public;
create or replace function public.porque_nao_agenda(
  p_profissional uuid, p_data date, p_servicos uuid[])
returns text language plpgsql stable security definer set search_path = public as $$
declare
  v_salao   uuid;
  v_hoje    date;
  v_jornada int;
  v_online  int;
  v_pedido  int;
  v_motivo  text;
begin
  if p_servicos is null or cardinality(p_servicos) = 0 then
    return 'Escolha pelo menos um serviço.';
  end if;
  select p.salao_id into v_salao
    from public.profissionais p
    join public.saloes sa on sa.id = p.salao_id
   where p.id = p_profissional
     and p.ativo and p.aceita_online
     and sa.status = 'ativo';
  if v_salao is null then
    return 'Este profissional não está atendendo pela agenda online.';
  end if;
  if not public.profissional_na_cota(p_profissional) then
    return 'Este profissional não está atendendo pela agenda online.';
  end if;
  if not public.recurso_bool(v_salao, 'agenda_online') then
    return 'Este restaurante não está aceitando marcação pela internet.';
  end if;
  if exists (
    select 1 from unnest(p_servicos) as pedido(id)
     where not exists (
       select 1 from public.servicos s
        where s.id = pedido.id and s.salao_id = v_salao
          and s.ativo and s.aceita_online))
  then
    return 'Um dos serviços escolhidos não está disponível.';
  end if;
  if not public.profissional_faz(p_profissional, p_servicos) then
    return 'Este profissional não faz todos os serviços escolhidos.';
  end if;
  v_hoje := public.hoje_no_salao(v_salao);
  if p_data < v_hoje then
    return 'Essa data já passou.';
  end if;
  if p_data > v_hoje + public.dias_liberados(v_salao) then
    return format('A agenda está liberada até %s.',
                  to_char(v_hoje + public.dias_liberados(v_salao), 'DD/MM/YYYY'));
  end if;
  v_motivo := public.servico_fora_do_dia(p_servicos, p_data);
  if v_motivo is not null then
    return v_motivo;
  end if;
  v_jornada := public.minutos_de_jornada(p_profissional, p_data);
  if v_jornada > 0 then
    v_online := public.minutos_online_no_dia(p_profissional, p_data);
    v_pedido := public.duracao_dos_servicos(p_profissional, p_servicos);
    if (v_online + v_pedido) * 100 > v_jornada * public.teto_online_pct(v_salao) then
      return 'Este dia já está quase todo marcado. '
          || 'Chame o restaurante no WhatsApp que a gente encaixa você.';
    end if;
  end if;
  if public.rajada_online(v_salao) >= public.teto_online_rajada(v_salao) then
    return 'A marcação pela internet está congestionada agora. '
        || 'Tente daqui a pouco, ou chame o restaurante no WhatsApp.';
  end if;
  return null;
end $$;

comment on column public.produtos.preco_visivel is
  'O preço aparece na loja do link? Padrão true — o que a loja sempre fez. False mostra o produto sem o valor, e a cliente pergunta no WhatsApp.';
create table if not exists public.produtos_profissionais (
  id             uuid primary key default gen_random_uuid(),
  produto_id     uuid not null references public.produtos(id) on delete cascade,
  profissional_id uuid not null references public.profissionais(id) on delete cascade,
  comissao_pct   numeric(5,2) check (comissao_pct between 0 and 100),
  comissao_fixa  numeric(10,2) check (comissao_fixa >= 0),
  unique (produto_id, profissional_id)
);
comment on table public.produtos_profissionais is
  'Exceção de comissão de um produto para um profissional. Linha ausente = usa a comissão do produto. Espelho de servicos_profissionais.';
alter table public.produtos_profissionais enable row level security;
drop policy if exists pp_ler on public.produtos_profissionais;
create policy pp_ler on public.produtos_profissionais for select to authenticated
  using ( exists (select 1 from public.produtos p
                   where p.id = produto_id and e_equipe(p.salao_id)) );
drop policy if exists pp_gerir on public.produtos_profissionais;
create policy pp_gerir on public.produtos_profissionais for all to authenticated
  using ( exists (select 1 from public.produtos p
                   where p.id = produto_id and e_gestor(p.salao_id)) )
  with check ( exists (select 1 from public.produtos p
                        where p.id = produto_id and e_gestor(p.salao_id)) );
grant select, insert, update, delete on public.produtos_profissionais to authenticated;
create or replace function public.comissao_de(
  p_tipo text, p_servico uuid, p_produto uuid, p_profissional uuid,
  out pct numeric, out fixa numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if p_tipo = 'servico' and p_servico is not null and p_profissional is not null then
    select sp.comissao_pct, sp.comissao_fixa into pct, fixa
      from public.servicos_profissionais sp
     where sp.servico_id = p_servico and sp.profissional_id = p_profissional
       and (sp.comissao_pct is not null or sp.comissao_fixa is not null);
    if found then
      return;
    end if;
  elsif p_tipo = 'produto' and p_produto is not null and p_profissional is not null then
    select pp.comissao_pct, pp.comissao_fixa into pct, fixa
      from public.produtos_profissionais pp
     where pp.produto_id = p_produto and pp.profissional_id = p_profissional
       and (pp.comissao_pct is not null or pp.comissao_fixa is not null);
    if found then
      return;
    end if;
  end if;
  if p_tipo = 'servico' and p_servico is not null then
    select sv.comissao_pct, sv.comissao_fixa into pct, fixa
      from public.servicos sv
     where sv.id = p_servico
       and (sv.comissao_pct is not null or sv.comissao_fixa is not null);
    if found then
      return;
    end if;
  elsif p_tipo = 'produto' and p_produto is not null then
    select pd.comissao_pct, pd.comissao_fixa into pct, fixa
      from public.produtos pd
     where pd.id = p_produto;
    if found then
      return;
    end if;
  end if;
  if p_profissional is not null then
    select pr.comissao_pct, pr.comissao_fixa into pct, fixa
      from public.profissionais pr
     where pr.id = p_profissional;
    if found then
      return;
    end if;
  end if;
  pct := 0; fixa := 0;
end $$;
comment on function public.comissao_de(text, uuid, uuid, uuid) is
  'A escada: par, catálogo, pessoa, zero. Vale para serviço e para produto. Não aceita taxa por parâmetro.';
revoke all on function public.comissao_de(text, uuid, uuid, uuid)
  from public, anon, authenticated;
create table if not exists public.estoque_mov (
  id         uuid primary key default gen_random_uuid(),
  produto_id uuid not null references public.produtos(id) on delete cascade,
  de         numeric(10,2) not null,
  para       numeric(10,2) not null,
  motivo     text not null default 'ajuste',
  comanda_id uuid references public.comandas(id) on delete set null,
  quem       uuid references public.perfis(id) on delete set null,
  criado_em  timestamptz not null default now()
);
create index if not exists ix_estoque_mov_produto
  on public.estoque_mov (produto_id, criado_em desc);
comment on table public.estoque_mov is
  'Toda mudança de produtos.estoque, com de/para e o motivo. Escrita só pelo gatilho tg_produto_estoque_mov.';
alter table public.estoque_mov enable row level security;
drop policy if exists em_ler on public.estoque_mov;
create policy em_ler on public.estoque_mov for select to authenticated
  using ( exists (select 1 from public.produtos p
                   where p.id = produto_id and e_equipe(p.salao_id)) );
grant select on public.estoque_mov to authenticated;
create or replace function public.tg_produto_estoque_mov()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_motivo  text;
  v_comanda uuid;
begin
  if new.estoque is not distinct from old.estoque then
    return null;
  end if;
  v_motivo  := coalesce(nullif(current_setting('pedihub.mov_motivo', true), ''), 'ajuste');
  v_comanda := nullif(current_setting('pedihub.mov_comanda', true), '')::uuid;
  insert into public.estoque_mov (produto_id, de, para, motivo, comanda_id, quem)
  values (new.id, old.estoque, new.estoque, v_motivo, v_comanda, auth.uid());
  return null;
end $$;
drop trigger if exists tg_produto_estoque_mov on public.produtos;
create trigger tg_produto_estoque_mov
  after update of estoque on public.produtos
  for each row execute function public.tg_produto_estoque_mov();
revoke all on function public.tg_produto_estoque_mov() from public, anon, authenticated;
create or replace function public.tg_comanda_estoque()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_sinal int;
begin
  if old.status <> 'fechada' and new.status = 'fechada' then
    v_sinal := -1;
  elsif old.status = 'fechada' and new.status <> 'fechada' then
    v_sinal := 1;
  else
    return null;
  end if;
  perform set_config('pedihub.mov_motivo',
                     case when v_sinal < 0 then 'venda' else 'devolucao' end, true);
  perform set_config('pedihub.mov_comanda', new.id::text, true);
  update public.produtos p
     set estoque = p.estoque + v_sinal * i.total_qtd
    from (select ci.produto_id, sum(ci.qtd) as total_qtd
            from public.comanda_itens ci
           where ci.comanda_id = new.id
             and ci.tipo = 'produto'
             and ci.produto_id is not null
           group by ci.produto_id) i
   where p.id = i.produto_id;
  perform set_config('pedihub.mov_motivo', '', true);
  perform set_config('pedihub.mov_comanda', '', true);
  return null;
end $$;
comment on function public.tg_comanda_estoque() is
  'Baixa o estoque ao fechar a comanda e devolve ao reabrir. Nunca recusa o fechamento. Marca o motivo para o histórico.';
create or replace function public.estoque_historico(p_produto uuid, p_limite int default 50)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_salao uuid;
begin
  select salao_id into v_salao from public.produtos where id = p_produto;
  if v_salao is null then
    raise exception 'Produto não encontrado.' using errcode = 'no_data_found';
  end if;
  if not public.e_gestor(v_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'quando', m.criado_em,
             'de', m.de, 'para', m.para,
             'delta', m.para - m.de,
             'motivo', m.motivo,
             'quem', coalesce(pf.nome, '—'))
           order by m.criado_em desc)
      from (select * from public.estoque_mov
             where produto_id = p_produto
             order by criado_em desc
             limit greatest(1, least(coalesce(p_limite, 50), 200))) m
      left join public.perfis pf on pf.id = m.quem), '[]'::jsonb);
end $$;
revoke all on function public.estoque_historico(uuid, int) from public, anon;
grant execute on function public.estoque_historico(uuid, int) to authenticated;
comment on function public.estoque_historico(uuid, int) is
  'As últimas movimentações de estoque de um produto, mais recentes primeiro. Gestão only.';

create table if not exists public.precos_regras (
  id              uuid primary key default gen_random_uuid(),
  salao_id        uuid not null references public.saloes(id) on delete cascade,
  servico_id      uuid not null references public.servicos(id) on delete cascade,
  profissional_id uuid references public.profissionais(id) on delete cascade,
  preco           numeric(10,2) not null check (preco >= 0),
  de              date,
  ate             date,
  dias            smallint[],
  hora_ini        int,
  hora_fim        int,
  ativo           boolean not null default true,
  criado_em       timestamptz not null default now(),
  constraint preco_regra_vigencia  check (de is null or ate is null or ate >= de),
  constraint preco_regra_faixa     check (
    (hora_ini is null and hora_fim is null)
    or (hora_ini is not null and hora_fim is not null
        and hora_ini >= 0 and hora_fim <= 1440 and hora_fim > hora_ini)),
  constraint preco_regra_dias      check (
    dias is null or (array_length(dias, 1) between 1 and 7
                     and 0 <= all(dias) and 7 > all(dias)))
);
create index if not exists ix_preco_regra_servico
  on public.precos_regras (servico_id) where ativo;
comment on table public.precos_regras is
  'Preço por vigência, dia da semana e faixa de horário. Recortes opcionais e combináveis; a regra mais específica ganha. Ver preco_do_servico().';
alter table public.precos_regras enable row level security;
drop policy if exists pr_ler on public.precos_regras;
create policy pr_ler on public.precos_regras for select to authenticated
  using (public.e_equipe(salao_id));
drop policy if exists pr_gerir on public.precos_regras;
create policy pr_gerir on public.precos_regras for all to authenticated
  using (public.e_gestor(salao_id))
  with check (public.e_gestor(salao_id));
grant select, insert, update, delete on public.precos_regras to authenticated;
create or replace function public.preco_regra_que_vale(
  p_servico uuid, p_profissional uuid, p_quando timestamptz)
returns numeric language sql stable set search_path = public as $$
  with onde as (
    select sa.fuso
      from public.servicos sv
      join public.saloes sa on sa.id = sv.salao_id
     where sv.id = p_servico
  ),
  quando as (
    select (p_quando at time zone o.fuso)::date            as dia,
           extract(dow from (p_quando at time zone o.fuso))::smallint as dow,
           (extract(hour from (p_quando at time zone o.fuso)) * 60
            + extract(minute from (p_quando at time zone o.fuso)))::int as min
      from onde o
  )
  select r.preco
    from public.precos_regras r, quando q
   where r.ativo
     and r.servico_id = p_servico
     and (r.profissional_id is null or r.profissional_id = p_profissional)
     and (r.de   is null or q.dia >= r.de)
     and (r.ate  is null or q.dia <= r.ate)
     and (r.dias is null or array_length(r.dias, 1) is null or q.dow = any(r.dias))
     and (r.hora_ini is null or (q.min >= r.hora_ini and q.min < r.hora_fim))
   order by (case when r.profissional_id is not null then 8 else 0 end)
          + (case when r.dias is not null
                   and array_length(r.dias, 1) is not null then 4 else 0 end)
          + (case when r.hora_ini is not null then 2 else 0 end)
          + (case when r.de is not null or r.ate is not null then 1 else 0 end)
            desc,
            r.criado_em desc, r.id desc
   limit 1
$$;
comment on function public.preco_regra_que_vale(uuid, uuid, timestamptz) is
  'O preço da regra mais específica que casa com este horário, ou NULL quando nenhuma casa. Não é o menor preço: é a regra com mais recortes.';
create or replace function public.preco_do_servico(
  p_servico uuid, p_profissional uuid, p_quando timestamptz)
returns numeric language sql stable set search_path = public as $$
  select coalesce(
    public.preco_regra_que_vale(p_servico, p_profissional, p_quando),
    (select sp.preco from public.servicos_profissionais sp
      where sp.servico_id = p_servico and sp.profissional_id = p_profissional),
    (select sv.preco from public.servicos sv where sv.id = p_servico),
    0)::numeric(10,2)
$$;
comment on function public.preco_do_servico(uuid, uuid, timestamptz) is
  'Quanto custa este serviço, com esta pessoa, neste horário. Escada: regra de preço, preço do par, preço do serviço.';
create or replace function public.preco_dos_servicos(
  p_profissional uuid, p_servicos uuid[], p_quando timestamptz)
returns numeric language sql stable set search_path = public as $$
  select coalesce(sum(public.preco_do_servico(s, p_profissional, p_quando)), 0)
           ::numeric(10,2)
    from unnest(p_servicos) as s
$$;
comment on function public.preco_dos_servicos(uuid, uuid[], timestamptz) is
  'A soma da escada de preço para os serviços pedidos, neste horário.';
create or replace function public.preco_dos_servicos(
  p_profissional uuid, p_servicos uuid[])
returns numeric language sql stable set search_path = public as $$
  select public.preco_dos_servicos(p_profissional, p_servicos, now())
$$;
comment on function public.preco_dos_servicos(uuid, uuid[]) is
  'A soma da escada de preço para AGORA. Prefira a versão com o horário: com regra de preço, o mesmo serviço custa diferente na terça de manhã e no sábado.';
create or replace function public.tg_preco_do_agendamento()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_prof   uuid;
  v_inicio timestamptz;
  v_salao  uuid;
begin
  if auth.uid() is not null
     and (tg_op = 'INSERT' and new.preco is not null
          or tg_op = 'UPDATE' and new.preco is distinct from old.preco) then
    select a.salao_id into v_salao from public.agendamentos a where a.id = new.agendamento_id;
    if not public.ve_agenda_toda(v_salao) then
      if tg_op = 'UPDATE' then new.preco := old.preco; return new; end if;
      new.preco := null;
    end if;
  end if;
  if tg_op = 'UPDATE' then return new; end if;
  if new.preco is not null then return new; end if;
  select a.profissional_id, a.inicio into v_prof, v_inicio
    from public.agendamentos a where a.id = new.agendamento_id;
  if v_prof is null or v_inicio is null then new.preco := 0; return new; end if;
  new.preco := public.preco_do_servico(new.servico_id, v_prof, v_inicio);
  return new;
end $$;
alter table public.agendamento_servicos alter column preco drop default;
drop trigger if exists tg_preco_agend_servico on public.agendamento_servicos;
create trigger tg_preco_agend_servico
  before insert or update of preco on public.agendamento_servicos
  for each row execute function public.tg_preco_do_agendamento();
comment on function public.tg_preco_do_agendamento() is
  'Reescreve o preço da linha do agendamento com a escada do banco. É o que faz a regra valer também para o que a recepção marca.';
create or replace function public.preco_minimo_do_servico(
  p_servico uuid, p_ate date)
returns numeric language sql stable set search_path = public as $$
  select least(
    (select sv.preco from public.servicos sv where sv.id = p_servico),
    (select min(r.preco) from public.precos_regras r
      where r.ativo and r.servico_id = p_servico
        and (r.de  is null or r.de  <= p_ate)
        and (r.ate is null or r.ate >= current_date)))::numeric(10,2)
$$;
comment on function public.preco_minimo_do_servico(uuid, date) is
  'O menor preço que pode acontecer para este serviço dentro da janela aberta da agenda. Serve para o "a partir de" da capa.';
revoke all on function public.preco_regra_que_vale(uuid, uuid, timestamptz) from public;
revoke all on function public.preco_do_servico(uuid, uuid, timestamptz)     from public;
revoke all on function public.preco_dos_servicos(uuid, uuid[], timestamptz) from public;
revoke all on function public.preco_minimo_do_servico(uuid, date)           from public;
grant execute on function public.preco_regra_que_vale(uuid, uuid, timestamptz)
  to authenticated;
grant execute on function public.preco_do_servico(uuid, uuid, timestamptz)
  to authenticated;
grant execute on function public.preco_dos_servicos(uuid, uuid[], timestamptz)
  to authenticated;

create table if not exists public.cupons (
  id               uuid primary key default gen_random_uuid(),
  salao_id         uuid not null references public.saloes(id) on delete cascade,
  codigo           text not null,
  tipo             text not null default 'pct' check (tipo in ('pct', 'valor')),
  valor            numeric(10,2) not null check (valor > 0),
  vale_agendamento boolean not null default true,
  vale_produtos    boolean not null default false,
  servicos         uuid[],
  inicio           date,
  fim              date,
  limite_total     int check (limite_total is null or limite_total > 0),
  um_por_cliente   boolean not null default true,
  ativo            boolean not null default true,
  criado_em        timestamptz not null default now(),
  constraint cupom_pct_ate_100 check (tipo <> 'pct' or valor <= 100),
  constraint cupom_codigo_forma check (codigo ~ '^[A-Z0-9_-]{3,30}$'),
  constraint cupom_periodo check (fim is null or inicio is null or fim >= inicio),
  constraint cupom_vale_algo check (vale_agendamento or vale_produtos)
);
create unique index if not exists ux_cupom_codigo on public.cupons (salao_id, codigo);
create or replace function public.tg_cupom_do_plano() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.exigir_recurso(new.salao_id, 'cupons', 'Cupom');
  return new;
end $$;
drop trigger if exists tg_cupom_do_plano on public.cupons;
create trigger tg_cupom_do_plano before insert on public.cupons
  for each row execute function public.tg_cupom_do_plano();
create or replace function public.tg_cupom_codigo()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.codigo := upper(regexp_replace(coalesce(new.codigo, ''), '\s', '', 'g'));
  return new;
end $$;
drop trigger if exists tg_cupom_codigo on public.cupons;
create trigger tg_cupom_codigo before insert or update of codigo on public.cupons
  for each row execute function public.tg_cupom_codigo();
create table if not exists public.cupom_usos (
  id             uuid primary key default gen_random_uuid(),
  cupom_id       uuid not null references public.cupons(id) on delete cascade,
  salao_id       uuid not null references public.saloes(id) on delete cascade,
  origem         text not null check (origem in ('agendamento', 'produtos')),
  agendamento_id uuid references public.agendamentos(id) on delete cascade,
  telefone       text,
  desconto       numeric(10,2) not null default 0,
  criado_em      timestamptz not null default now()
);
create index if not exists ix_cupom_usos_cupom on public.cupom_usos (cupom_id);
alter table public.cupom_usos
  add column if not exists perfil_id uuid references auth.users(id) on delete set null;
alter table public.cupom_usos alter column perfil_id set default auth.uid();
create index if not exists ix_cupom_usos_perfil on public.cupom_usos (cupom_id, perfil_id);
alter table public.agendamentos
  add column if not exists cupom_id uuid references public.cupons(id) on delete set null;
alter table public.agendamentos
  add column if not exists desconto numeric(10,2) not null default 0;
create or replace function public.cupom_calcular(
  p_salao        uuid,
  p_codigo       text,
  p_origem       text,
  p_servicos     uuid[],
  p_profissional uuid,
  p_inicio       timestamptz,
  p_itens        jsonb,
  p_tel          text,
  p_cliente      uuid,
  p_travar       boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c        public.cupons%rowtype;
  v_cod    text := upper(regexp_replace(coalesce(p_codigo, ''), '\s', '', 'g'));
  v_hoje   date;
  v_tel    text := nullif(public.telefone_nacional(p_tel), '');
  v_base   numeric(10,2) := 0;
  v_desc   numeric(10,2);
  v_usos   int;
  v_rotulo text;
  it       record;
begin
  if not coalesce(public.recurso_bool(p_salao, 'cupons'), false) then
    return jsonb_build_object('motivo', 'Este estabelecimento não está aceitando cupons agora.');
  end if;
  if v_cod = '' or p_salao is null then
    return jsonb_build_object('motivo', 'Digite o código do cupom.');
  end if;
  select * into c from public.cupons x
   where x.salao_id = p_salao and x.codigo = v_cod and x.ativo;
  if not found then
    return jsonb_build_object('motivo', 'Cupom não encontrado. Confira as letras e os números.');
  end if;
  if p_travar then
    perform 1 from public.cupons x where x.id = c.id for update;
  end if;
  select (now() at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date into v_hoje
    from public.saloes s where s.id = p_salao;
  if c.inicio is not null and v_hoje < c.inicio then
    return jsonb_build_object('motivo', 'Este cupom começa a valer em '
      || to_char(c.inicio, 'DD/MM/YYYY') || '.');
  end if;
  if c.fim is not null and v_hoje > c.fim then
    return jsonb_build_object('motivo', 'Este cupom venceu em '
      || to_char(c.fim, 'DD/MM/YYYY') || '.');
  end if;
  if p_origem = 'agendamento' and not c.vale_agendamento then
    return jsonb_build_object('motivo', 'Este cupom vale só para os produtos da loja.');
  end if;
  if p_origem = 'produtos' and not c.vale_produtos then
    return jsonb_build_object('motivo', 'Este cupom vale só para agendamento.');
  end if;
  if c.limite_total is not null then
    select count(*) into v_usos
      from public.cupom_usos u
      left join public.agendamentos a on a.id = u.agendamento_id
     where u.cupom_id = c.id
       and (u.agendamento_id is null
            or (a.status <> 'cancelado' and a.arquivado_em is null));
    if v_usos >= c.limite_total then
      return jsonb_build_object('motivo', 'Este cupom já foi usado o máximo de vezes.');
    end if;
  end if;
  if c.um_por_cliente and (v_tel is not null or p_cliente is not null) then
    if exists (
      select 1 from public.cupom_usos u
        left join public.agendamentos a on a.id = u.agendamento_id
       where u.cupom_id = c.id
         and (u.agendamento_id is null
              or (a.status <> 'cancelado' and a.arquivado_em is null))
         and ((v_tel is not null and u.telefone = v_tel)
              or (p_cliente is not null and a.cliente_id = p_cliente)))
    then
      return jsonb_build_object('motivo', 'Você já usou este cupom.');
    end if;
  end if;
  if p_origem = 'agendamento' then
    for it in select distinct s from unnest(coalesce(p_servicos, '{}')) s loop
      if c.servicos is null or cardinality(c.servicos) = 0 or it.s = any(c.servicos) then
        v_base := v_base + coalesce(public.preco_do_servico(it.s, p_profissional, p_inicio), 0);
      end if;
    end loop;
    if v_base <= 0 then
      return jsonb_build_object('motivo', 'Este cupom não vale para os serviços escolhidos.');
    end if;
  else
    select coalesce(sum(p.preco * least(greatest(coalesce((e->>'qtd')::int, 1), 1), 99)), 0)
      into v_base
      from jsonb_array_elements(coalesce(p_itens, '[]'::jsonb)) e
      join public.produtos p on p.id = (e->>'id')::uuid
     where p.salao_id = p_salao and p.ativo and p.venda_online and p.preco is not null;
    if v_base <= 0 then
      return jsonb_build_object('motivo', 'Escolha um produto com preço antes de usar o cupom.');
    end if;
  end if;
  v_desc := case when c.tipo = 'pct' then round(v_base * c.valor / 100, 2)
                 else least(c.valor, v_base) end;
  v_rotulo := case when c.tipo = 'pct'
                then replace(trim(trailing '.' from trim(trailing '0' from c.valor::text)), '.', ',') || '%'
                else 'R$ ' || replace(to_char(c.valor, 'FM999999990.00'), '.', ',') end;
  return jsonb_build_object('cupom_id', c.id, 'codigo', c.codigo, 'desconto', v_desc,
                            'base', v_base, 'rotulo', v_rotulo, 'motivo', null);
end $$;
create or replace function public.cupom_minha_ficha(p_salao uuid,
                                                    out telefone text, out cliente_id uuid)
language sql stable security definer set search_path = public as $$
  select c.telefone, c.id from public.clientes c
   where c.salao_id = p_salao and auth.uid() is not null and c.perfil_id = auth.uid()
   limit 1
$$;
create or replace function public.conferir_cupom(
  p_salao        uuid,
  p_codigo       text,
  p_origem       text,
  p_servicos     uuid[]      default null,
  p_profissional uuid        default null,
  p_inicio       timestamptz default null,
  p_itens        jsonb       default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r jsonb; eu record;
begin
  if p_origem not in ('agendamento', 'produtos') then
    return jsonb_build_object('ok', false, 'motivo', 'Cupom não encontrado. Confira as letras e os números.');
  end if;
  if p_origem = 'produtos' then
    r := public.cupom_loja_da_conta(p_salao, p_codigo, false);
    if r is not null then return r; end if;
  end if;
  select * into eu from public.cupom_minha_ficha(p_salao);
  r := public.cupom_calcular(p_salao, p_codigo, p_origem, p_servicos, p_profissional,
                             p_inicio, p_itens, eu.telefone, eu.cliente_id, false);
  return jsonb_build_object('ok', r->>'motivo' is null, 'codigo', r->>'codigo',
    'desconto', coalesce((r->>'desconto')::numeric, 0), 'rotulo', r->>'rotulo',
    'motivo', r->>'motivo');
end $$;
create or replace function public.cupom_loja_da_conta(p_salao uuid, p_codigo text,
                                                      p_travar boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c      public.cupons%rowtype;
  v_uid  uuid := auth.uid();
  v_fuso text;
  v_ja   numeric(10,2);
begin
  if v_uid is null then
    return jsonb_build_object('ok', false, 'entrar', true,
      'motivo', 'Entre na sua conta para usar o cupom na loja.');
  end if;
  select * into c from public.cupons x
   where x.salao_id = p_salao and x.ativo and x.vale_produtos
     and x.codigo = upper(regexp_replace(coalesce(p_codigo, ''), '\s', '', 'g'));
  if not found then return null; end if;
  if p_travar then
    perform 1 from public.cupons x where x.id = c.id for update;
  end if;
  select coalesce(s.fuso, 'America/Sao_Paulo') into v_fuso
    from public.saloes s where s.id = p_salao;
  select u.desconto into v_ja from public.cupom_usos u
   where u.cupom_id = c.id and u.origem = 'produtos' and u.perfil_id = v_uid
     and (u.criado_em at time zone v_fuso)::date = (now() at time zone v_fuso)::date
   order by u.criado_em desc limit 1;
  if found then
    return jsonb_build_object('ok', true, 'motivo', null, 'codigo', c.codigo,
      'desconto', v_ja, 'repetido', true,
      'rotulo', case when c.tipo = 'pct'
                  then replace(trim(trailing '.' from trim(trailing '0' from c.valor::text)), '.', ',') || '%'
                  else 'R$ ' || replace(to_char(c.valor, 'FM999999990.00'), '.', ',') end);
  end if;
  if c.um_por_cliente and exists (
       select 1 from public.cupom_usos u
         left join public.agendamentos a on a.id = u.agendamento_id
        where u.cupom_id = c.id and u.perfil_id = v_uid
          and (u.agendamento_id is null
               or (a.status <> 'cancelado' and a.arquivado_em is null)))
  then
    return jsonb_build_object('ok', false, 'motivo', 'Você já usou este cupom.');
  end if;
  return null;
end $$;
create or replace function public.usar_cupom_no_pedido(
  p_salao    uuid,
  p_codigo   text,
  p_itens    jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r jsonb; eu record;
begin
  r := public.cupom_loja_da_conta(p_salao, p_codigo, true);
  if r is not null then return r; end if;
  select * into eu from public.cupom_minha_ficha(p_salao);
  r := public.cupom_calcular(p_salao, p_codigo, 'produtos', null, null, null,
                             p_itens, eu.telefone, eu.cliente_id, true);
  if r->>'motivo' is not null then
    return jsonb_build_object('ok', false, 'motivo', r->>'motivo');
  end if;
  insert into public.cupom_usos (cupom_id, salao_id, origem, telefone, perfil_id, desconto)
       values ((r->>'cupom_id')::uuid, p_salao, 'produtos',
               nullif(public.telefone_nacional(eu.telefone), ''), auth.uid(),
               (r->>'desconto')::numeric);
  return jsonb_build_object('ok', true, 'codigo', r->>'codigo',
    'desconto', (r->>'desconto')::numeric, 'rotulo', r->>'rotulo');
end $$;
create or replace function public.salao_tem_cupom(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  with hoje as (
    select (now() at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date as d
      from public.saloes s where s.id = p_salao
  )
  select jsonb_build_object(
    'agendamento', coalesce(bool_or(c.vale_agendamento), false),
    'produtos',    coalesce(bool_or(c.vale_produtos), false))
    from public.cupons c, hoje
   where c.salao_id = p_salao and c.ativo
     and (c.inicio is null or c.inicio <= hoje.d)
     and (c.fim is null or c.fim >= hoje.d)
     and coalesce(public.recurso_bool(p_salao, 'cupons'), false)
$$;
create or replace function public.remarcar_agendamento(p_token_antigo uuid, p_token_novo uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  a      public.agendamentos%rowtype;
  n      public.agendamentos%rowtype;
  c      public.cupons%rowtype;
  v_base numeric(10,2) := 0;
  v_desc numeric(10,2) := 0;
  it     record;
begin
  select * into a from public.agendamentos where gerenciar_token = p_token_antigo for update;
  select * into n from public.agendamentos where gerenciar_token = p_token_novo for update;
  if a.id is null or n.id is null or a.id = n.id
     or n.salao_id <> a.salao_id or n.cliente_id is distinct from a.cliente_id
     or n.criado_em < now() - interval '30 minutes' then
    raise exception 'Não achei esse horário. Confira o link.' using errcode = 'check_violation';
  end if;
  if a.status not in ('pendente', 'confirmado') then
    raise exception 'Este horário já foi %.',
      case a.status when 'cancelado' then 'cancelado'
                    when 'concluido' then 'atendido' else a.status end
      using errcode = 'check_violation';
  end if;
  if a.inicio <= now() + interval '2 hours' then
    raise exception 'Faltam menos de 2 horas. Fale com o restaurante para desmarcar.'
      using errcode = 'check_violation';
  end if;
  update public.agendamentos
     set status = 'cancelado', cancelado_motivo = 'remarcado pelo cliente'
   where id = a.id;
  if a.cupom_id is not null and coalesce(a.desconto, 0) > 0
     and n.cupom_id is null and n.pacote_cliente_id is null
     and n.status in ('pendente', 'confirmado') then
    select * into c from public.cupons where id = a.cupom_id;
    if found then
      for it in select s.servico_id, s.preco from public.agendamento_servicos s
                 where s.agendamento_id = n.id loop
        if c.servicos is null or cardinality(c.servicos) = 0 or it.servico_id = any(c.servicos) then
          v_base := v_base + coalesce(it.preco, 0);
        end if;
      end loop;
      v_desc := case when c.tipo = 'pct' then round(v_base * c.valor / 100, 2)
                     else least(c.valor, v_base) end;
      v_desc := least(v_desc, n.valor_previsto);
      if v_desc > 0 then
        update public.agendamentos
           set cupom_id = c.id, desconto = v_desc, valor_previsto = valor_previsto - v_desc,
               sinal_exigido = case when coalesce(sinal_exigido, 0) > 0
                                    then public.sinal_do_salao(salao_id, valor_previsto - v_desc,
                                           (select array_agg(x.servico_id order by x.ordem)
                                              from public.agendamento_servicos x
                                             where x.agendamento_id = n.id),
                                           profissional_id, inicio)
                                    else sinal_exigido end
         where id = n.id;
        update public.cupom_usos
           set agendamento_id = n.id, desconto = v_desc
         where agendamento_id = a.id;
      end if;
    end if;
  end if;
  if coalesce(a.sinal_pago, 0) > 0 and n.status in ('pendente', 'confirmado') then
    update public.agendamentos set sinal_pago = a.sinal_pago where id = n.id;
    update public.agendamentos x set status = 'confirmado'
     where x.id = n.id and x.status = 'pendente'
       and coalesce(x.sinal_exigido, 0) > 0 and x.sinal_pago >= x.sinal_exigido
       and public.confirma_automatico(x.salao_id)
       and not public.cliente_exige_confirmacao(x.salao_id, x.cliente_id, null);
  end if;
  return jsonb_build_object('ok', true, 'desconto', v_desc);
end $$;
create or replace function public.usos_dos_cupons(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(x.cupom_id, x.n), '{}'::jsonb)
    from (select u.cupom_id, count(*) as n
            from public.cupom_usos u
            left join public.agendamentos a on a.id = u.agendamento_id
           where u.salao_id = p_salao and public.e_equipe(p_salao)
             and (u.agendamento_id is null
                  or (a.status <> 'cancelado' and a.arquivado_em is null))
           group by u.cupom_id) x
$$;
alter table public.cupons     enable row level security;
alter table public.cupom_usos enable row level security;
drop policy if exists cupons_ler on public.cupons;
create policy cupons_ler on public.cupons
  for select using (public.e_equipe(salao_id));
drop policy if exists cupons_escrever on public.cupons;
create policy cupons_escrever on public.cupons
  for all using (public.e_gestor(salao_id)) with check (public.e_gestor(salao_id));
drop policy if exists cupom_usos_ler on public.cupom_usos;
create policy cupom_usos_ler on public.cupom_usos
  for select using (public.e_equipe(salao_id));
grant select, insert, update, delete on public.cupons to authenticated;
grant select on public.cupom_usos to authenticated;
revoke all on public.cupons, public.cupom_usos from anon;
revoke all on function public.cupom_calcular(uuid, text, text, uuid[], uuid, timestamptz, jsonb, text, uuid, boolean)
  from public, anon, authenticated;
revoke all on function public.cupom_minha_ficha(uuid) from public, anon, authenticated;
revoke all on function public.cupom_loja_da_conta(uuid, text, boolean) from public, anon, authenticated;
revoke all on function public.conferir_cupom(uuid, text, text, uuid[], uuid, timestamptz, jsonb) from public;
revoke all on function public.usar_cupom_no_pedido(uuid, text, jsonb) from public;
revoke all on function public.salao_tem_cupom(uuid) from public;
revoke all on function public.usos_dos_cupons(uuid) from public, anon;
grant execute on function public.conferir_cupom(uuid, text, text, uuid[], uuid, timestamptz, jsonb) to anon, authenticated;
grant execute on function public.usar_cupom_no_pedido(uuid, text, jsonb) to anon, authenticated;
grant execute on function public.salao_tem_cupom(uuid) to anon, authenticated;
revoke all on function public.remarcar_agendamento(uuid, uuid) from public;
grant execute on function public.remarcar_agendamento(uuid, uuid) to anon, authenticated;
grant execute on function public.usos_dos_cupons(uuid) to authenticated;

drop policy if exists prof_ler on public.profissionais;
create policy prof_ler on public.profissionais for select to authenticated
  using ( public.e_equipe(salao_id) );
drop policy if exists serv_ler on public.servicos;
create policy serv_ler on public.servicos for select to authenticated
  using ( public.e_equipe(salao_id) );
drop policy if exists sp_ler on public.servicos_profissionais;
create policy sp_ler on public.servicos_profissionais for select to authenticated
  using ( exists (select 1 from public.servicos s
                   where s.id = servico_id and public.e_equipe(s.salao_id)) );
drop policy if exists jor_ler on public.jornadas;
create policy jor_ler on public.jornadas for select to authenticated
  using ( exists (select 1 from public.profissionais p
                   where p.id = profissional_id and public.e_equipe(p.salao_id)) );
drop policy if exists pp_ler on public.produtos_profissionais;
create policy pp_ler on public.produtos_profissionais for select to authenticated
  using ( exists (select 1 from public.produtos p
                   where p.id = produto_id and public.e_equipe(p.salao_id)) );
drop policy if exists em_ler on public.estoque_mov;
create policy em_ler on public.estoque_mov for select to authenticated
  using ( exists (select 1 from public.produtos p
                   where p.id = produto_id and public.e_equipe(p.salao_id)) );
drop policy if exists cli_eu_criar  on public.clientes;
drop policy if exists cli_eu_editar on public.clientes;

create or replace function public.o_que_excluir_apaga()
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'salao_id', x.salao_id, 'nome', x.nome, 'papel', x.papel,
           'apaga', x.apaga, 'cartao', x.cartao) order by x.nome), '[]'::jsonb)
    from (select v.salao_id, s.nome,
                 case when bool_or(v.papel = 'dono') then 'dono' else min(v.papel) end as papel,
                 bool_or(v.papel = 'dono') and not exists (
                   select 1 from public.vinculos o
                    where o.salao_id = v.salao_id and o.papel = 'dono'
                      and o.status = 'ativo' and o.perfil_id <> auth.uid()) as apaga,
                 coalesce((select a.mp_preapproval is not null
                             from public.assinaturas a
                            where a.salao_id = v.salao_id), false) as cartao
            from public.vinculos v
            join public.saloes s on s.id = v.salao_id
           where v.perfil_id = auth.uid() and v.status = 'ativo' and v.papel <> 'cliente'
           group by v.salao_id, s.nome) x
$$;
revoke all on function public.o_que_excluir_apaga() from public, anon;
grant execute on function public.o_que_excluir_apaga() to authenticated;
create or replace function public.apagar_salao_inteiro(p_salao uuid)
returns void
language plpgsql security definer set search_path = public as $$
begin
  delete from public.agendamento_servicos s
   using public.agendamentos a
   where s.agendamento_id = a.id and a.salao_id = p_salao;
  delete from public.saloes where id = p_salao;
end $$;
revoke all on function public.apagar_salao_inteiro(uuid) from public, anon, authenticated;
create or replace function public.excluir_minha_conta(p_confirmacao text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_eu     uuid := auth.uid();
  v_salao  uuid;
  v_feitos int := 0;
begin
  if v_eu is null then
    raise exception 'Entre na sua conta para excluí-la.'
      using errcode = 'insufficient_privilege';
  end if;
  if upper(btrim(coalesce(p_confirmacao, ''))) <> 'EXCLUIR' then
    raise exception 'Para excluir a conta, digite EXCLUIR.'
      using errcode = 'check_violation';
  end if;
  if exists (select 1 from jsonb_array_elements(public.o_que_excluir_apaga()) x
              where (x->>'apaga')::boolean and (x->>'cartao')::boolean) then
    raise exception 'A renovação automática no cartão ainda está ligada. Desligue em Meu plano antes de excluir a conta — senão o cartão continuaria sendo cobrado.'
      using errcode = 'check_violation';
  end if;
  for v_salao in
    select (x->>'salao_id')::uuid
      from jsonb_array_elements(public.o_que_excluir_apaga()) x
     where (x->>'apaga')::boolean
  loop
    perform public.apagar_salao_inteiro(v_salao);
    v_feitos := v_feitos + 1;
  end loop;
  delete from public.vinculos where perfil_id = v_eu;
  delete from auth.users where id = v_eu;
  return jsonb_build_object('ok', true, 'saloes_apagados', v_feitos);
end $$;
revoke all on function public.excluir_minha_conta(text) from public, anon;
grant execute on function public.excluir_minha_conta(text) to authenticated;

alter table public.saloes drop constraint if exists saloes_tipo_check;
alter table public.saloes add constraint saloes_tipo_check
  check (tipo in ('salao','barbearia','estetica','manicure',
                  'clinica','tatuagem','pet','outro','restaurante'));
create table if not exists public.pedidos (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  numero        bigint not null,
  cliente_id    uuid references public.clientes(id) on delete set null,
  nome          text not null,
  telefone      text not null,
  tipo_entrega  text not null check (tipo_entrega in ('entrega','retirada')),
  endereco      jsonb,
  bairro        text,
  subtotal      numeric(10,2) not null check (subtotal >= 0),
  taxa_entrega  numeric(10,2) not null default 0 check (taxa_entrega >= 0),
  total         numeric(10,2) not null check (total >= 0),
  pagamento     text not null check (pagamento in ('pix','dinheiro','cartao')),
  troco_para    numeric(10,2) check (troco_para is null or troco_para >= 0),
  observacao    text,
  status        text not null default 'recebido'
                check (status in ('recebido','em_preparo','saiu','pronto',
                                  'entregue','cancelado')),
  motivo        text,
  cancelado_por text check (cancelado_por in ('cliente','casa')),
  token         uuid not null default gen_random_uuid(),
  criado_em     timestamptz not null default now(),
  aceito_em     timestamptz,
  saiu_em       timestamptz,
  pronto_em     timestamptz,
  entregue_em   timestamptz,
  cancelado_em  timestamptz,
  unique (salao_id, numero)
);
create unique index if not exists ux_pedido_token on public.pedidos(token);
create index if not exists ix_pedido_salao on public.pedidos(salao_id, criado_em desc);
create index if not exists ix_pedido_aberto on public.pedidos(salao_id, status)
  where status not in ('entregue','cancelado');
create index if not exists ix_pedido_telefone on public.pedidos(salao_id, telefone)
  where status = 'recebido';
create table if not exists public.pedido_itens (
  id          uuid primary key default gen_random_uuid(),
  pedido_id   uuid not null references public.pedidos(id) on delete cascade,
  produto_id  uuid references public.produtos(id) on delete set null,
  nome        text not null,
  preco       numeric(10,2) not null check (preco >= 0),
  quantidade  int not null check (quantidade between 1 and 99),
  observacao  text,
  ordem       smallint not null default 1
);
create index if not exists ix_pedido_item on public.pedido_itens(pedido_id);
alter table public.pedidos enable row level security;
alter table public.pedidos force row level security;
alter table public.pedido_itens enable row level security;
alter table public.pedido_itens force row level security;
drop policy if exists pedidos_ler on public.pedidos;
create policy pedidos_ler on public.pedidos for select to authenticated
  using ( public.e_equipe(salao_id) );
drop policy if exists pedido_itens_ler on public.pedido_itens;
create policy pedido_itens_ler on public.pedido_itens for select to authenticated
  using ( exists (select 1 from public.pedidos p
                   where p.id = pedido_id and public.e_equipe(p.salao_id)) );
revoke all on public.pedidos, public.pedido_itens from anon, authenticated;
grant select on public.pedidos, public.pedido_itens to authenticated;
alter table public.notificacoes
  add column if not exists pedido_id uuid references public.pedidos(id) on delete cascade;
create index if not exists ix_notif_pedido on public.notificacoes(pedido_id)
  where pedido_id is not null;
alter table public.notificacoes drop constraint if exists notificacoes_tipo_check;
alter table public.notificacoes add constraint notificacoes_tipo_check
  check (tipo in ('confirmacao','lembrete','resumo','novo','lembrete_equipe',
                  'pedido_novo','pedido_confirmado','pedido_a_caminho',
                  'pedido_pronto','pedido_cancelado',
                  'pacote_renovar','pacote_pagamento','pacote_agenda'));
create or replace function public.modelo_de(p_tipo text)
returns text language sql stable set search_path = public as $$
  select case p_tipo
    when 'confirmacao'       then 'pedihub_confirmacao'
    when 'lembrete'          then 'pedihub_lembrete'
    when 'novo'              then 'pedihub_aviso_profissional'
    when 'resumo'            then 'pedihub_agenda_hoje'
    when 'lembrete_equipe'   then 'pedihub_lembrete_equipe'
    when 'pedido_novo'       then 'pedihub_pedido_novo'
    when 'pedido_confirmado' then 'pedihub_pedido_confirmado'
    when 'pedido_a_caminho'  then 'pedihub_pedido_a_caminho'
    when 'pedido_pronto'     then 'pedihub_pedido_pronto'
    when 'pedido_cancelado'  then 'pedihub_pedido_cancelado'
    when 'pacote_renovar'    then 'pedihub_pacote_ultima_sessao'
    when 'pacote_pagamento'  then 'pedihub_pacote_pagamento'
    when 'pacote_agenda'     then 'pedihub_pacote_agenda'
  end
  || case when p_tipo in ('confirmacao', 'lembrete', 'novo', 'lembrete_equipe')
               and public.mensagens_com_pagamento()
          then case when p_tipo = 'confirmacao' then '_valor1' else '_pagamento' end
          else '' end
$$;
create or replace function public.pode_enviar_tipo(p_salao uuid, p_tipo text)
returns boolean language sql stable security definer set search_path = public as $$
  select case
    when public.teto_mensagens(p_salao) is null then true
    when p_tipo in ('confirmacao', 'lembrete', 'pedido_confirmado',
                    'pedido_a_caminho', 'pedido_pronto', 'pedido_cancelado',
                    'pacote_renovar', 'pacote_pagamento', 'pacote_agenda')
      then public.mensagens_no_mes(p_salao) < public.teto_mensagens(p_salao)
    else public.mensagens_no_mes(p_salao) < public.teto_mensagens_salao(p_salao)
  end
$$;
revoke all on function public.pode_enviar_tipo(uuid, text) from public, anon, authenticated;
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
                             where x in ('pix','dinheiro','cartao')),
                           '["pix","dinheiro","cartao"]'::jsonb),
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true))
  from (select case when jsonb_typeof(s.cfg->'pedidos') = 'object'
                    then s.cfg->'pedidos' else '{}'::jsonb end as p
          from public.saloes s where s.id = p_salao) x
$$;
revoke all on function public.cfg_pedidos(uuid) from public, anon, authenticated;
create or replace function public.minutos_do_dia(p_hora text, p_fim boolean)
returns int language sql immutable set search_path = public as $$
  select case when coalesce(p_hora, '') ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    then case when p_fim and p_hora = '00:00' then 1440
              else split_part(p_hora, ':', 1)::int * 60 + split_part(p_hora, ':', 2)::int end
  end
$$;
create or replace function public.aberto_agora(p_salao uuid)
returns boolean language plpgsql stable security definer set search_path = public as $$
declare
  v_func  jsonb;
  v_fuso  text;
  v_agora timestamp;
  v_min   int;
  v_per   jsonb;
begin
  select case when jsonb_typeof(s.cfg->'funcionamento') = 'object' then s.cfg->'funcionamento' end,
         coalesce(s.fuso, 'America/Sao_Paulo')
    into v_func, v_fuso
    from public.saloes s where s.id = p_salao;
  if v_func is null or not exists (
       select 1 from jsonb_each(v_func) d
        where jsonb_typeof(d.value) = 'array' and jsonb_array_length(d.value) > 0) then
    return true;
  end if;
  v_agora := now() at time zone v_fuso;
  v_min := extract(hour from v_agora)::int * 60 + extract(minute from v_agora)::int;
  for v_per in
    select value from jsonb_array_elements(case
      when jsonb_typeof(v_func->(extract(dow from v_agora)::int::text)) = 'array'
      then v_func->(extract(dow from v_agora)::int::text) else '[]'::jsonb end)
  loop
    if public.minutos_do_dia(v_per->>0, false) <= v_min
       and v_min < public.minutos_do_dia(v_per->>1, true) then
      return true;
    end if;
  end loop;
  return false;
end $$;
revoke all on function public.aberto_agora(uuid) from public, anon, authenticated;
revoke all on function public.minutos_do_dia(text, boolean) from public, anon, authenticated;
create or replace function public.pedidos_da_casa(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.saloes; c jsonb;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
  if s.id is null then return jsonb_build_object('ligado', false); end if;
  c := public.cfg_pedidos(s.id);
  return c || jsonb_build_object(
    'ligado', s.tipo = 'restaurante' and coalesce(public.recurso_bool(s.id, 'loja'), false),
    'aberto', (c->>'aceitando')::boolean and public.aberto_agora(s.id),
    'servicosTambem', coalesce(s.cfg->>'usaServicos', '') = 'true');
end $$;
revoke all on function public.pedidos_da_casa(text) from public;
grant execute on function public.pedidos_da_casa(text) to anon, authenticated;
create or replace function public.pecas_pedido(p_pedido uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'nome',    split_part(btrim(p.nome), ' ', 1),
    'empresa', s.nome,
    'numero',  p.numero::text,
    'total',   public.reais(p.total),
    'tempo',   coalesce(public.cfg_pedidos(p.salao_id)->>'tempo', 'em breve'),
    'modo',    case when p.tipo_entrega = 'entrega'
                    then 'entrega' || coalesce(' no bairro ' || nullif(btrim(p.bairro), ''), '')
                    else 'retirada no balcão' end,
    'motivo',  coalesce(nullif(btrim(p.motivo), ''), 'não informado'),
    'itens',   (select count(*) from public.pedido_itens i where i.pedido_id = p.id))
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.id = p_pedido
$$;
revoke all on function public.pecas_pedido(uuid) from public, anon, authenticated;
create or replace function public.texto_pedido(p_pedido uuid, p_tipo text)
returns text language sql stable security definer set search_path = public as $$
  select case p_tipo
    when 'pedido_novo' then
      'Novo pedido no ' || (x->>'empresa') || ': #' || (x->>'numero') || ', de ' || (x->>'nome')
      || '. Total ' || (x->>'total') || ', ' || (x->>'modo') || '.'
    when 'pedido_confirmado' then
      'Olá, ' || (x->>'nome') || '! O ' || (x->>'empresa') || ' confirmou o seu pedido #'
      || (x->>'numero') || ' (' || (x->>'total') || '). Previsão: ' || (x->>'tempo') || '.'
    when 'pedido_a_caminho' then
      'Olá, ' || (x->>'nome') || '! O seu pedido #' || (x->>'numero') || ' do '
      || (x->>'empresa') || ' saiu para entrega.'
    when 'pedido_pronto' then
      'Olá, ' || (x->>'nome') || '! O seu pedido #' || (x->>'numero') || ' do '
      || (x->>'empresa') || ' está pronto para retirar.'
    when 'pedido_cancelado' then
      'Olá, ' || (x->>'nome') || '. O pedido #' || (x->>'numero') || ' do '
      || (x->>'empresa') || ' foi cancelado. Motivo: ' || (x->>'motivo') || '.'
  end
  from (select public.pecas_pedido(p_pedido) as x) y
$$;
revoke all on function public.texto_pedido(uuid, text) from public, anon, authenticated;
create or replace function public.variaveis_pedido(p_pedido uuid, p_tipo text)
returns jsonb language sql stable security definer set search_path = public as $$
  select case p_tipo
    when 'pedido_novo' then jsonb_build_array(
      public.variavel_limpa(x->>'empresa'), public.variavel_limpa(x->>'numero'),
      public.variavel_limpa(x->>'nome'), public.variavel_limpa(x->>'total'),
      public.variavel_limpa(x->>'modo'))
    when 'pedido_confirmado' then jsonb_build_array(
      public.variavel_limpa(x->>'nome'), public.variavel_limpa(x->>'empresa'),
      public.variavel_limpa(x->>'numero'), public.variavel_limpa(x->>'total'),
      public.variavel_limpa(x->>'tempo'))
    when 'pedido_cancelado' then jsonb_build_array(
      public.variavel_limpa(x->>'nome'), public.variavel_limpa(x->>'numero'),
      public.variavel_limpa(x->>'empresa'), public.variavel_limpa(x->>'motivo'))
    else jsonb_build_array(
      public.variavel_limpa(x->>'nome'), public.variavel_limpa(x->>'numero'),
      public.variavel_limpa(x->>'empresa'))
  end
  from (select public.pecas_pedido(p_pedido) as x) y
$$;
revoke all on function public.variaveis_pedido(uuid, text) from public, anon, authenticated;
create or replace function public.enfileirar_pedido(p_pedido uuid, p_tipo text, p_destino text)
returns void language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido;
  if v.id is null or coalesce(public.so_digitos(p_destino), '') = ''
     or length(public.so_digitos(p_destino)) < 10 then
    return;
  end if;
  insert into public.notificacoes
    (salao_id, tipo, destino, cliente_id, pedido_id, quando, corpo, modelo, variaveis, chave)
  values (v.salao_id, p_tipo, public.so_digitos(p_destino),
          case when p_tipo = 'pedido_novo' then null else v.cliente_id end,
          v.id, now(), public.texto_pedido(v.id, p_tipo),
          public.modelo_de(p_tipo), public.variaveis_pedido(v.id, p_tipo),
          p_tipo || ':' || v.id)
  on conflict (salao_id, chave) do nothing;
end $$;
revoke all on function public.enfileirar_pedido(uuid, text, text) from public, anon, authenticated;
create or replace function public.fazer_pedido(p_slug text, p_pedido jsonb)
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
  pr         record;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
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
  if not (c->>'aceitando')::boolean then
    raise exception 'O % não está recebendo pedidos agora.', s.nome
      using errcode = 'check_violation';
  end if;
  if not public.aberto_agora(s.id) then
    raise exception 'O % está fechado agora. Os pedidos voltam quando abrir.', s.nome
      using errcode = 'check_violation';
  end if;
  v_nome := nullif(left(btrim(coalesce(p_pedido->>'nome', '')), 80), '');
  v_tel  := public.so_digitos(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  if v_tel is null or length(v_tel) < 10 or length(v_tel) > 13 then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
  if not (c->>v_modo)::boolean then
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
        raise exception 'O % não entrega no bairro %.', s.nome, v_end->>'bairro'
          using errcode = 'check_violation';
      end if;
      v_end := v_end || jsonb_build_object('bairro', v_bairro);
    else
      v_taxa := (c->>'taxaPadrao')::numeric;
    end if;
  end if;
  v_pag := p_pedido->>'pagamento';
  if v_pag is null or not (c->'pagamentos') ? v_pag then
    raise exception 'Escolha como vai pagar.' using errcode = 'check_violation';
  end if;
  v_obs := nullif(left(btrim(coalesce(p_pedido->>'observacao', '')), 300), '');
  if jsonb_typeof(p_pedido->'itens') <> 'array' or jsonb_array_length(p_pedido->'itens') = 0 then
    raise exception 'O pedido está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_pedido->'itens') > 50 then
    raise exception 'Itens demais num pedido só.' using errcode = 'check_violation';
  end if;
  if (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.telefone = v_tel and p.status = 'recebido') >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    select pr2.id, pr2.nome, pr2.preco, pr2.preco_visivel into pr
      from public.produtos pr2
     where pr2.id::text = coalesce(v_item->>'produto', '') and pr2.salao_id = s.id
       and pr2.ativo and pr2.venda_online;
    if pr.id is null then
      raise exception 'Um dos itens saiu do cardápio. Confira o pedido.'
        using errcode = 'check_violation';
    end if;
    if not pr.preco_visivel then
      raise exception 'O item % está sem preço no cardápio e não pode ser pedido pelo link.', pr.nome
        using errcode = 'check_violation';
    end if;
    v_subtotal := v_subtotal + pr.preco * v_qtd;
  end loop;
  if v_subtotal < (c->>'minimo')::numeric then
    raise exception 'O pedido mínimo é de %.', public.reais((c->>'minimo')::numeric)
      using errcode = 'check_violation';
  end if;
  v_total := v_subtotal + v_taxa;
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
  begin
    v_cliente := public.ficha_do_cliente(s.id, v_nome, v_tel);
  exception when others then
    v_cliente := null;
  end;
  v_numero := public.proximo_numero(s.id, 'pedido');
  insert into public.pedidos
    (salao_id, numero, cliente_id, nome, telefone, tipo_entrega, endereco, bairro,
     subtotal, taxa_entrega, total, pagamento, troco_para, observacao)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs)
  returning id, token into v_pedido, v_token;
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_ordem := v_ordem + 1;
    insert into public.pedido_itens (pedido_id, produto_id, nome, preco, quantidade, observacao, ordem)
    select v_pedido, pr2.id, pr2.nome, pr2.preco, (v_item->>'quantidade')::int,
           nullif(left(btrim(coalesce(v_item->>'observacao', '')), 160), ''), v_ordem
      from public.produtos pr2
     where pr2.id::text = v_item->>'produto' and pr2.salao_id = s.id;
  end loop;
  if (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;
  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'taxa', v_taxa, 'total', v_total,
                            'status', 'recebido');
end $$;
revoke all on function public.fazer_pedido(text, jsonb) from public;
grant execute on function public.fazer_pedido(text, jsonb) to anon, authenticated;
create or replace function public.meu_pedido(p_token uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'numero', p.numero, 'status', p.status, 'criado_em', p.criado_em,
    'entrega', p.tipo_entrega, 'bairro', p.bairro,
    'subtotal', p.subtotal, 'taxa', p.taxa_entrega, 'total', p.total,
    'pagamento', p.pagamento, 'troco', p.troco_para, 'motivo', p.motivo,
    'cancelado_por', p.cancelado_por,
    'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                from public.pedido_itens i where i.pedido_id = p.id),
    'casa', s.nome, 'slug', s.slug, 'whatsapp', coalesce(s.whatsapp, s.telefone),
    'tempo', public.cfg_pedidos(s.id)->>'tempo')
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.token = p_token
$$;
revoke all on function public.meu_pedido(uuid) from public;
grant execute on function public.meu_pedido(uuid) to anon, authenticated;
create or replace function public.cancelar_meu_pedido(p_token uuid)
returns boolean language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where token = p_token for update;
  if v.id is null or v.status <> 'recebido' then return false; end if;
  update public.pedidos
     set status = 'cancelado', cancelado_por = 'cliente', cancelado_em = now(),
         motivo = 'cancelado por quem pediu'
   where id = v.id;
  update public.notificacoes set status = 'cancelado', motivo = 'o pedido foi cancelado'
   where pedido_id = v.id and status = 'pendente';
  return true;
end $$;
revoke all on function public.cancelar_meu_pedido(uuid) from public;
grant execute on function public.cancelar_meu_pedido(uuid) to anon, authenticated;
create or replace function public.mudar_status_pedido(
  p_pedido uuid, p_status text, p_motivo text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v    public.pedidos;
  c    jsonb;
  pode text[];
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  pode := case v.status
    when 'recebido'   then array['em_preparo', 'cancelado']
    when 'em_preparo' then array[case v.tipo_entrega when 'entrega' then 'saiu' else 'pronto' end,
                                 'entregue', 'cancelado']
    when 'saiu'       then array['entregue', 'cancelado']
    when 'pronto'     then array['entregue', 'cancelado']
    else array[]::text[] end;
  if not (p_status = any(pode)) then
    raise exception 'Este pedido está "%" e não pode ir para "%".', v.status, p_status
      using errcode = 'check_violation';
  end if;
  update public.pedidos set
    status       = p_status,
    aceito_em    = case when p_status = 'em_preparo' then now() else aceito_em end,
    saiu_em      = case when p_status = 'saiu' then now() else saiu_em end,
    pronto_em    = case when p_status = 'pronto' then now() else pronto_em end,
    entregue_em  = case when p_status = 'entregue' then now() else entregue_em end,
    cancelado_em = case when p_status = 'cancelado' then now() else cancelado_em end,
    cancelado_por = case when p_status = 'cancelado' then 'casa' else cancelado_por end,
    motivo       = case when p_status = 'cancelado'
                        then nullif(left(btrim(coalesce(p_motivo, '')), 200), '') else motivo end
   where id = v.id;
  update public.notificacoes set status = 'cancelado', motivo = 'o pedido mudou de etapa'
   where pedido_id = v.id and status = 'pendente';
  c := public.cfg_pedidos(v.salao_id);
  if (c->>'avisarCliente')::boolean then
    perform public.enfileirar_pedido(v.id, case p_status
        when 'em_preparo' then 'pedido_confirmado'
        when 'saiu'       then 'pedido_a_caminho'
        when 'pronto'     then 'pedido_pronto'
        when 'cancelado'  then 'pedido_cancelado' end, v.telefone)
      where p_status <> 'entregue';
  end if;
  return jsonb_build_object('ok', true, 'status', p_status);
end $$;
revoke all on function public.mudar_status_pedido(uuid, text, text) from public, anon;
grant execute on function public.mudar_status_pedido(uuid, text, text) to authenticated;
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
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;
revoke all on function public.pedidos_da_loja(uuid, int) from public, anon;
grant execute on function public.pedidos_da_loja(uuid, int) to authenticated;

create table if not exists public.suporte_acessos (
  id             uuid primary key default gen_random_uuid(),
  salao_id       uuid not null references public.saloes(id) on delete cascade,
  perfil_id      uuid not null references public.perfis(id) on delete cascade,
  iniciado_em    timestamptz not null default now(),
  edicao_desde   timestamptz,
  encerrado_em   timestamptz
);
create index if not exists ix_suporte_acessos_salao on public.suporte_acessos(salao_id, iniciado_em desc);
create table if not exists public.suporte_alteracoes (
  id          bigint generated always as identity primary key,
  acesso_id   uuid not null references public.suporte_acessos(id) on delete cascade,
  salao_id    uuid not null references public.saloes(id) on delete cascade,
  tabela      text not null,
  operacao    text not null,
  registro    text,
  antes       jsonb,
  depois      jsonb,
  quando      timestamptz not null default now()
);
create index if not exists ix_suporte_alteracoes_acesso on public.suporte_alteracoes(acesso_id);
alter table public.suporte_acessos enable row level security;
alter table public.suporte_acessos force row level security;
alter table public.suporte_alteracoes enable row level security;
alter table public.suporte_alteracoes force row level security;
drop policy if exists suporte_acessos_ler on public.suporte_acessos;
create policy suporte_acessos_ler on public.suporte_acessos for select to authenticated
  using ( public.is_super() or public.e_gestor(salao_id) );
drop policy if exists suporte_alteracoes_ler on public.suporte_alteracoes;
create policy suporte_alteracoes_ler on public.suporte_alteracoes for select to authenticated
  using ( public.is_super() or public.e_gestor(salao_id) );
revoke all on public.suporte_acessos, public.suporte_alteracoes from anon, authenticated;
grant select on public.suporte_acessos, public.suporte_alteracoes to authenticated;
create or replace function public.iniciar_suporte(p_salao uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_nome text;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma abre o painel de outro restaurante.' using errcode = 'insufficient_privilege';
  end if;
  select nome into v_nome from public.saloes where id = p_salao;
  if v_nome is null then
    raise exception 'Restaurante não encontrado.' using errcode = 'check_violation';
  end if;
  update public.suporte_acessos set encerrado_em = now()
   where perfil_id = auth.uid() and salao_id = p_salao and encerrado_em is null;
  insert into public.suporte_acessos (salao_id, perfil_id) values (p_salao, auth.uid())
  returning id into v_id;
  return jsonb_build_object('acesso', v_id, 'salao', p_salao, 'nome', v_nome);
end $$;
create or replace function public.liberar_edicao_suporte(p_acesso uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v public.suporte_acessos;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma libera edição.' using errcode = 'insufficient_privilege';
  end if;
  select * into v from public.suporte_acessos where id = p_acesso and perfil_id = auth.uid();
  if v.id is null or v.encerrado_em is not null then
    raise exception 'Esta sessão de suporte já foi encerrada. Abra o painel de novo pelo admin.'
      using errcode = 'check_violation';
  end if;
  update public.suporte_acessos set edicao_desde = now() where id = p_acesso;
  return jsonb_build_object('ok', true, 'ate', now() + interval '2 hours');
end $$;
create or replace function public.encerrar_suporte(p_acesso uuid)
returns void language sql security definer set search_path = public as $$
  update public.suporte_acessos set encerrado_em = now()
   where id = p_acesso and perfil_id = auth.uid() and encerrado_em is null
$$;
create or replace function public.acessos_de_suporte(p_limite int default 30)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê os acessos.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(x order by x->>'iniciadoEm' desc) from (
      select jsonb_build_object(
        'id', a.id, 'salao', s.nome, 'slug', s.slug,
        'quem', coalesce(p.nome, '—'),
        'iniciadoEm', a.iniciado_em, 'edicaoDesde', a.edicao_desde, 'encerradoEm', a.encerrado_em,
        'alteracoes', (select count(*) from public.suporte_alteracoes x where x.acesso_id = a.id)) as x
        from public.suporte_acessos a
        join public.saloes s on s.id = a.salao_id
        left join public.perfis p on p.id = a.perfil_id
       order by a.iniciado_em desc
       limit greatest(1, least(coalesce(p_limite, 30), 200))) t), '[]'::jsonb);
end $$;
create or replace function public.contato_do_dono(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê o contato do dono.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('nome', p.nome, 'telefone', p.telefone,
                                        'email', coalesce(p.email, u.email)) order by p.nome)
      from public.vinculos v
      join public.perfis p on p.id = v.perfil_id
      left join auth.users u on u.id = p.id
     where v.salao_id = p_salao and v.papel = 'dono' and v.status = 'ativo'), '[]'::jsonb);
end $$;
create or replace function public.estender_teste(p_salao uuid, p_ate date)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma estende teste.' using errcode = 'insufficient_privilege';
  end if;
  if p_ate is null or p_ate < current_date then
    raise exception 'Escolha uma data de hoje em diante.' using errcode = 'check_violation';
  end if;
  if p_ate > current_date + 90 then
    raise exception 'Teste de mais de 90 dias não é teste: mude o plano.' using errcode = 'check_violation';
  end if;
  perform set_config('pedihub.plataforma', 'sim', true);
  insert into public.assinaturas (salao_id, plano, status, trial_ate, atualizado_em)
       values (p_salao, 'trial', 'trial', p_ate, now())
  on conflict (salao_id) do update
     set plano = 'trial', status = 'trial', trial_ate = p_ate, vence_em = null, atualizado_em = now();
  return jsonb_build_object('ok', true, 'salao', p_salao, 'trialAte', p_ate,
                            'planoEfetivo', public.plano_efetivo(p_salao));
end $$;
create or replace function public.salao_da_linha(p_tabela text, p_linha jsonb)
returns uuid language plpgsql stable security definer set search_path = public as $$
declare v uuid;
begin
  if p_linha ? 'salao_id' then return (p_linha->>'salao_id')::uuid; end if;
  case p_tabela
    when 'saloes' then return (p_linha->>'id')::uuid;
    when 'jornadas' then select salao_id into v from public.profissionais where id = (p_linha->>'profissional_id')::uuid;
    when 'servicos_profissionais' then
      select salao_id into v from public.servicos where id = (p_linha->>'servico_id')::uuid;
    when 'produtos_profissionais', 'estoque_mov' then
      select salao_id into v from public.produtos where id = (p_linha->>'produto_id')::uuid;
    when 'pacote_servicos', 'pacote_clientes' then
      select salao_id into v from public.pacotes where id = (p_linha->>'pacote_id')::uuid;
    when 'agendamento_servicos' then select salao_id into v from public.agendamentos where id = (p_linha->>'agendamento_id')::uuid;
    when 'comanda_itens', 'pagamentos' then select salao_id into v from public.comandas where id = (p_linha->>'comanda_id')::uuid;
    when 'pedido_itens' then select salao_id into v from public.pedidos where id = (p_linha->>'pedido_id')::uuid;
    else v := null;
  end case;
  return v;
end $$;
create or replace function public.tg_suporte()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_linha jsonb; v_salao uuid; v_acesso uuid;
begin
  if auth.uid() is null or not public.is_super() then return null; end if;
  if coalesce(current_setting('pedihub.plataforma', true), '') = 'sim' then return null; end if;
  v_linha := to_jsonb(case when tg_op = 'DELETE' then old else new end);
  v_salao := public.salao_da_linha(tg_table_name, v_linha);
  if v_salao is null then return null; end if;
  if public.papel_no_salao(v_salao) in ('dono','admin','recepcao','profissional') then return null; end if;
  select id into v_acesso from public.suporte_acessos
   where perfil_id = auth.uid() and salao_id = v_salao and encerrado_em is null
     and edicao_desde is not null and edicao_desde > now() - interval '2 hours'
   order by edicao_desde desc limit 1;
  if v_acesso is null then
    raise exception 'Modo suporte: só leitura. Toque em "Liberar edição" para mexer neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  insert into public.suporte_alteracoes (acesso_id, salao_id, tabela, operacao, registro, antes, depois)
  values (v_acesso, v_salao, tg_table_name, tg_op, v_linha->>'id',
          case when tg_op <> 'INSERT' then to_jsonb(old) end,
          case when tg_op <> 'DELETE' then to_jsonb(new) end);
  return null;
end $$;
do $$
declare t text;
begin
  foreach t in array array[
    'saloes', 'profissionais', 'jornadas', 'servicos', 'servicos_profissionais', 'clientes',
    'agendamentos', 'agendamento_servicos', 'bloqueios', 'lista_espera', 'produtos',
    'produtos_profissionais', 'estoque_mov', 'pacotes', 'pacote_servicos', 'pacote_clientes',
    'cupons', 'cupom_usos', 'comandas', 'comanda_itens', 'pagamentos', 'caixas',
    'caixa_movimentos', 'estornos', 'precos_regras', 'campanhas', 'campanha_destinatarios',
    'vinculos', 'convites_equipe', 'pedidos', 'pedido_itens']
  loop
    if to_regclass('public.' || t) is not null then
      execute format('drop trigger if exists zz_suporte on public.%I', t);
      execute format('create trigger zz_suporte after insert or update or delete on public.%I'
                     || ' for each row execute function public.tg_suporte()', t);
    end if;
  end loop;
end $$;
create or replace function public.definir_status_salao(p_salao uuid, p_status text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_antes text;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma suspende restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  if p_status not in ('ativo','suspenso','cancelado') then
    raise exception 'Status % não existe.', p_status using errcode = 'check_violation';
  end if;
  select status into v_antes from public.saloes where id = p_salao;
  if v_antes is null then
    raise exception 'Restaurante não encontrado.' using errcode = 'check_violation';
  end if;
  perform set_config('pedihub.plataforma', 'sim', true);
  update public.saloes set status = p_status where id = p_salao;
  return jsonb_build_object('salaoId', p_salao, 'de', v_antes, 'para', p_status);
end $$;
revoke all on function public.iniciar_suporte(uuid) from public, anon;
revoke all on function public.liberar_edicao_suporte(uuid) from public, anon;
revoke all on function public.encerrar_suporte(uuid) from public, anon;
revoke all on function public.acessos_de_suporte(int) from public, anon;
revoke all on function public.estender_teste(uuid, date) from public, anon;
revoke all on function public.contato_do_dono(uuid) from public, anon;
revoke all on function public.salao_da_linha(text, jsonb) from public, anon, authenticated;
revoke all on function public.tg_suporte() from public, anon, authenticated;
revoke all on function public.definir_status_salao(uuid, text) from public;
grant execute on function public.iniciar_suporte(uuid) to authenticated;
grant execute on function public.liberar_edicao_suporte(uuid) to authenticated;
grant execute on function public.encerrar_suporte(uuid) to authenticated;
grant execute on function public.acessos_de_suporte(int) to authenticated;
grant execute on function public.estender_teste(uuid, date) to authenticated;
grant execute on function public.contato_do_dono(uuid) to authenticated;
grant execute on function public.definir_status_salao(uuid, text) to authenticated;

create table if not exists public.testes_usados (
  marca       text primary key,
  tipo        text not null check (tipo in ('telefone', 'email')),
  primeiro_em timestamptz not null default now(),
  ultimo_em   timestamptz not null default now()
);
alter table public.testes_usados enable row level security;
alter table public.testes_usados force row level security;
revoke all on public.testes_usados from anon, authenticated;
create or replace function public.tel_para_teste(p text)
returns text language plpgsql immutable set search_path = public as $$
declare d text := regexp_replace(coalesce(p, ''), '\D', '', 'g');
begin
  if length(d) in (10, 11) then d := '55' || d; end if;
  if length(d) < 8 then return null; end if;
  if length(d) = 12 and left(d, 2) = '55' and substr(d, 5, 1) ~ '[6-9]' then
    d := left(d, 4) || '9' || substr(d, 5);
  end if;
  return d;
end $$;
create or replace function public.email_para_teste(p text)
returns text language plpgsql immutable set search_path = public as $$
declare e text := lower(btrim(coalesce(p, ''))); u text; dom text;
begin
  if position('@' in e) = 0 then return null; end if;
  u := split_part(e, '@', 1);
  dom := split_part(e, '@', 2);
  u := split_part(u, '+', 1);
  if dom in ('gmail.com', 'googlemail.com') then
    u := replace(u, '.', '');
    dom := 'gmail.com';
  end if;
  if u = '' or dom = '' then return null; end if;
  return u || '@' || dom;
end $$;
create or replace function public.marcas_de_teste(p_perfil uuid)
returns table (marca text, tipo text)
language sql stable security definer set search_path = public as $$
  select distinct encode(sha256(convert_to(x.chave, 'UTF8')), 'hex'), x.tipo
    from (
      select 'tel:' || public.tel_para_teste(p.telefone) as chave, 'telefone' as tipo
        from public.perfis p where p.id = p_perfil
      union all
      select 'tel:' || public.tel_para_teste(coalesce(u.raw_user_meta_data->>'telefone',
                                                     u.raw_user_meta_data->>'phone')), 'telefone'
        from auth.users u where u.id = p_perfil
      union all
      select 'email:' || public.email_para_teste(p.email), 'email'
        from public.perfis p where p.id = p_perfil
      union all
      select 'email:' || public.email_para_teste(u.email), 'email'
        from auth.users u where u.id = p_perfil
    ) x
   where x.chave is not null
$$;
create or replace function public.ja_usou_teste(p_perfil uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.marcas_de_teste(p_perfil) m
                   join public.testes_usados t on t.marca = m.marca)
$$;
create or replace function public.registrar_teste(p_perfil uuid)
returns void language sql security definer set search_path = public as $$
  insert into public.testes_usados (marca, tipo)
  select m.marca, m.tipo from public.marcas_de_teste(p_perfil) m
  on conflict (marca) do update set ultimo_em = now()
$$;
create or replace function public.tg_teste_uma_vez()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status is distinct from 'trial' then return new; end if;
  if coalesce(current_setting('pedihub.plataforma', true), '') = 'sim' then return new; end if;
  if auth.uid() is null or public.is_super() then return new; end if;
  if public.ja_usou_teste(auth.uid()) then
    new.plano := 'gratuito';
    new.status := 'cancelada';
    new.trial_ate := null;
    new.vence_em := null;
  else
    perform public.registrar_teste(auth.uid());
  end if;
  return new;
end $$;
drop trigger if exists tg_teste_uma_vez on public.assinaturas;
create trigger tg_teste_uma_vez before insert on public.assinaturas
  for each row execute function public.tg_teste_uma_vez();
create or replace function public.tg_dono_sai_marca()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.papel = 'dono' then
    perform public.registrar_teste(old.perfil_id);
  end if;
  return null;
end $$;
drop trigger if exists tg_dono_sai_marca on public.vinculos;
create trigger tg_dono_sai_marca after delete on public.vinculos
  for each row execute function public.tg_dono_sai_marca();
insert into public.testes_usados (marca, tipo)
select m.marca, m.tipo
  from (select distinct perfil_id from public.vinculos where papel = 'dono') v
  cross join lateral public.marcas_de_teste(v.perfil_id) m
on conflict (marca) do nothing;
revoke all on function public.marcas_de_teste(uuid) from public, anon, authenticated;
revoke all on function public.ja_usou_teste(uuid) from public, anon, authenticated;
revoke all on function public.registrar_teste(uuid) from public, anon, authenticated;
revoke all on function public.tg_teste_uma_vez() from public, anon, authenticated;
revoke all on function public.tg_dono_sai_marca() from public, anon, authenticated;

create or replace function public.saude_item(
  p_chave text, p_nivel text, p_titulo text, p_detalhe text, p_acao text default null)
returns jsonb language sql immutable set search_path = public as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'chave', p_chave, 'nivel', p_nivel, 'titulo', p_titulo,
    'detalhe', p_detalhe, 'acao', p_acao))
$$;
create or replace function public.saude_erro_meta(p_codigo text)
returns text language sql immutable set search_path = public as $$
  select case p_codigo
    when '190'    then 'o token do WhatsApp venceu ou foi trocado. Gere um token permanente na Meta e atualize o segredo WHATSAPP_TOKEN no Supabase (Edge Functions, Secrets).'
    when '10'     then 'o token não tem permissão para enviar. Gere o token com a permissão whatsapp_business_messaging.'
    when '200'    then 'o token não tem permissão para enviar. Gere o token com a permissão whatsapp_business_messaging.'
    when '131005' then 'acesso negado pela Meta. Confira a permissão do token e o WHATSAPP_PHONE_ID.'
    when '131031' then 'a conta do WhatsApp Business foi bloqueada pela Meta. Veja o aviso no WhatsApp Manager.'
    when '368'    then 'a Meta bloqueou o número por um tempo, por política. Veja o WhatsApp Manager.'
    when '131042' then 'falta forma de pagamento na conta da Meta. Cadastre um cartão no WhatsApp Manager, em Pagamentos.'
    when '133010' then 'o número do WhatsApp não está registrado na API. Refaça o registro do número na Meta.'
    when '132001' then 'o modelo de mensagem não existe na Meta com esse nome e idioma. Confira os nomes no MODELOS.md.'
    when '132000' then 'o número de variáveis não bate com o modelo aprovado na Meta.'
    when '132015' then 'a Meta pausou o modelo de mensagem (qualidade baixa). Veja o WhatsApp Manager.'
    when '132016' then 'a Meta desativou o modelo de mensagem. Veja o WhatsApp Manager.'
    when '131026' then 'o número da cliente não tem WhatsApp ou não pôde receber.'
    when '131047' then 'passou da janela de 24 horas, e só modelo aprovado pode sair.'
    when '131049' then 'a Meta escolheu não entregar (limite de mensagens de marketing para a pessoa).'
    when '131056' then 'muitas mensagens seguidas para o mesmo número.'
    when '130429' then 'o limite de envio por segundo da Meta foi atingido.'
    when 'rede'   then 'erro de rede entre a função de envio e a Meta.'
    when 'sem_resposta' then 'o envio começou e a Meta não respondeu.'
    else 'erro ' || coalesce(p_codigo, 'sem código') || ' da Meta.'
  end
$$;
create or replace function public.saude_erro_grave(p_codigo text)
returns boolean language sql immutable set search_path = public as $$
  select coalesce(p_codigo in ('190','10','200','131005','131031','368','131042',
                               '133010','132001','132000','132015','132016'), false)
$$;
create or replace function public.saude_verificar()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_itens     jsonb := '[]'::jsonb;
  v_negocio   jsonb := '[]'::jsonb;
  v_jobid     bigint;
  v_schedule  text;
  v_cada      text;
  v_ativo     boolean;
  v_ultima    timestamptz;
  v_falhas_c  int;
  v_msg_c     text;
  v_status    int;
  v_tempo     boolean;
  v_erro_net  text;
  v_conteudo  text;
  v_erros_r   int;
  v_total_r   int;
  v_atrasadas int;
  v_antiga    timestamptz;
  v_presas    int;
  v_bloqueadas int;
  v_pendentes int;
  v_falhando  int;
  v_cod_agora text;
  v_falhou24  int;
  v_cod_24    text;
  v_enviadas  int;
  v_ultimo    timestamptz;
  v_grave     text;
  v_lista     text;
  v_nivel     text := 'ok';
  hm constant text := 'DD/MM HH24:MI';
begin
  v_itens := v_itens || public.saude_item('banco', 'ok', 'Banco de dados', 'respondendo');
  if to_regclass('cron.job') is null then
    v_itens := v_itens || public.saude_item('despertador', 'problema', 'Despertador da fila',
      'o pg_cron não está ligado neste banco: nada dispara o envio das mensagens.',
      'Rode o LIGAR-WHATSAPP.sql no SQL Editor do Supabase.');
  else
    select j.jobid, j.schedule, j.active into v_jobid, v_schedule, v_ativo
      from cron.job j where j.jobname = 'pedihub-notificacoes';
    v_cada := case when v_schedule ~ '^[0-9]+ seconds?$'
                     then 'a cada ' || split_part(v_schedule, ' ', 1) || ' segundos'
                   when v_schedule = '* * * * *' then 'a cada minuto'
                   else 'no horário ' || v_schedule end;
    if v_jobid is null then
      v_itens := v_itens || public.saude_item('despertador', 'problema', 'Despertador da fila',
        'o despertador pedihub-notificacoes não existe: as mensagens não saem.',
        'Rode o LIGAR-WHATSAPP.sql no SQL Editor do Supabase.');
    elsif not v_ativo then
      v_itens := v_itens || public.saude_item('despertador', 'problema', 'Despertador da fila',
        'o despertador está pausado: as mensagens não saem.',
        'Rode o LIGAR-WHATSAPP.sql de novo, ou religue o pedihub-notificacoes no Supabase (Integrations, Cron).');
    elsif to_regclass('cron.job_run_details') is null then
      v_itens := v_itens || public.saude_item('despertador', 'ok', 'Despertador da fila',
        'ligado, ' || v_cada || '.');
    else
      select max(d.start_time),
             count(*) filter (where d.status = 'failed'
                                and d.start_time > now() - interval '10 minutes'),
             (array_agg(d.return_message order by d.runid desc)
                filter (where d.status = 'failed'))[1]
        into v_ultima, v_falhas_c, v_msg_c
        from (select r.runid, r.start_time, r.status, r.return_message
                from cron.job_run_details r
               where r.jobid = v_jobid
               order by r.runid desc limit 40) d;
      if v_ultima is null or v_ultima < now() - interval '3 minutes' then
        v_itens := v_itens || public.saude_item('despertador', 'problema', 'Despertador da fila',
          case when v_ultima is null then 'o despertador nunca rodou.'
               else 'o despertador não roda desde '
                    || to_char(v_ultima at time zone 'America/Sao_Paulo', hm) || '.' end,
          'Confira em Integrations, Cron, no Supabase. Se não resolver, rode o LIGAR-WHATSAPP.sql de novo.');
      elsif v_falhas_c > 0 then
        v_itens := v_itens || public.saude_item('despertador', 'problema', 'Despertador da fila',
          'o despertador falhou ' || v_falhas_c || ' vez(es) nos últimos 10 minutos: '
          || coalesce(left(v_msg_c, 160), 'sem mensagem') || '.',
          'Rode o LIGAR-WHATSAPP.sql de novo (ele também liga o pg_net).');
      else
        v_itens := v_itens || public.saude_item('despertador', 'ok', 'Despertador da fila',
          'rodando ' || v_cada || ' (última volta às '
          || to_char(v_ultima at time zone 'America/Sao_Paulo', 'HH24:MI:SS') || ').');
      end if;
    end if;
  end if;
  if to_regclass('net._http_response') is not null then
    select count(*) filter (where r.status_code >= 400 or r.timed_out or r.error_msg is not null),
           count(*)
      into v_erros_r, v_total_r
      from (select * from net._http_response order by id desc limit 20) r;
    select r.status_code, coalesce(r.timed_out, false), r.error_msg, left(r.content, 200)
      into v_status, v_tempo, v_erro_net, v_conteudo
      from net._http_response r order by r.id desc limit 1;
    if v_total_r = 0 then
      v_itens := v_itens || public.saude_item('funcao_envio', 'atencao', 'Função de envio',
        'ainda não há resposta registrada da função enviar-notificacoes.',
        'Se o despertador acabou de ser ligado, espere um minuto e verifique de novo.');
    elsif v_tempo then
      v_itens := v_itens || public.saude_item('funcao_envio', 'problema', 'Função de envio',
        'a função enviar-notificacoes não respondeu a tempo.',
        'Abra os logs da função enviar-notificacoes no Supabase (Edge Functions).');
    elsif v_erro_net is not null then
      v_itens := v_itens || public.saude_item('funcao_envio', 'problema', 'Função de envio',
        'o despertador não conseguiu chamar a função: ' || left(v_erro_net, 160) || '.',
        'Confira o endereço da função no LIGAR-WHATSAPP.sql.');
    elsif v_status = 401 then
      v_itens := v_itens || public.saude_item('funcao_envio', 'problema', 'Função de envio',
        'a função recusou o despertador (401): a frase do CRON_SEGREDO não é a mesma dos dois lados.',
        'Confira o segredo CRON_SEGREDO no Supabase (Edge Functions, Secrets) e o x-cron-segredo no LIGAR-WHATSAPP.sql.');
    elsif v_status = 404 then
      v_itens := v_itens || public.saude_item('funcao_envio', 'problema', 'Função de envio',
        'a função enviar-notificacoes não está publicada (404).',
        'No GitHub: Actions, "Publicar as funções", Run workflow.');
    elsif v_status = 503 then
      v_itens := v_itens || public.saude_item('funcao_envio', 'problema', 'Função de envio',
        'faltam WHATSAPP_TOKEN e/ou WHATSAPP_PHONE_ID nos segredos da função (503).',
        'Cadastre os dois no Supabase (Edge Functions, Secrets).');
    elsif v_status >= 400 then
      v_itens := v_itens || public.saude_item('funcao_envio', 'problema', 'Função de envio',
        'a função de envio respondeu com erro ' || v_status || ': '
        || coalesce(nullif(btrim(v_conteudo), ''), 'sem detalhe') || '.',
        'Abra os logs da função enviar-notificacoes no Supabase (Edge Functions).');
    elsif v_erros_r > 5 then
      v_itens := v_itens || public.saude_item('funcao_envio', 'atencao', 'Função de envio',
        v_erros_r || ' das últimas ' || v_total_r || ' chamadas deram erro; a última foi bem.');
    else
      v_itens := v_itens || public.saude_item('funcao_envio', 'ok', 'Função de envio',
        'respondendo (última resposta: ' || v_status || ').');
    end if;
  end if;
  select count(*), min(n.quando) into v_atrasadas, v_antiga
    from public.notificacoes n
   where n.status = 'pendente' and n.erro_codigo is null
     and n.quando < now() - interval '5 minutes'
     and (n.proxima_em is null or n.proxima_em < now())
     and public.pode_enviar_tipo(n.salao_id, n.tipo);
  select count(*) into v_presas
    from public.notificacoes n
   where n.status = 'enviando'
     and coalesce(n.proxima_em, n.quando + interval '1 hour') < now();
  select count(*) filter (where n.quando <= now() and not public.pode_enviar_tipo(n.salao_id, n.tipo)),
         count(*)
    into v_bloqueadas, v_pendentes
    from public.notificacoes n where n.status = 'pendente';
  if v_atrasadas > 0 or v_presas > 0 then
    v_itens := v_itens || public.saude_item('fila', 'problema', 'Fila de mensagens',
      concat_ws(' ',
        case when v_atrasadas > 0 then v_atrasadas || ' mensagem(ns) atrasada(s): a mais antiga devia ter saído em '
             || to_char(v_antiga at time zone 'America/Sao_Paulo', hm) || '.' end,
        case when v_presas > 0 then v_presas || ' presa(s) no meio do envio.' end),
      'Veja o despertador e a função de envio acima. Se os dois estiverem certos, abra os logs da função enviar-notificacoes.');
  else
    v_itens := v_itens || public.saude_item('fila', 'ok', 'Fila de mensagens',
      'nenhuma mensagem atrasada (' || v_pendentes || ' na fila para mais tarde).');
  end if;
  select count(*), mode() within group (order by n.erro_codigo)
    into v_falhando, v_cod_agora
    from public.notificacoes n where n.status = 'pendente' and n.erro_codigo is not null;
  select count(*), mode() within group (order by n.erro_codigo)
    into v_falhou24, v_cod_24
    from public.notificacoes n
   where n.status = 'falhou' and n.quando > now() - interval '24 hours';
  select count(*), max(n.enviado_em) into v_enviadas, v_ultimo
    from public.notificacoes n
   where n.status in ('enviado', 'entregue', 'lido')
     and n.enviado_em > now() - interval '24 hours';
  select n.erro_codigo into v_grave
    from public.notificacoes n
   where public.saude_erro_grave(n.erro_codigo)
     and ((n.status = 'pendente') or (n.status = 'falhou' and n.quando > now() - interval '24 hours'))
   order by n.quando desc limit 1;
  if v_grave is not null then
    v_itens := v_itens || public.saude_item('falhas', 'problema', 'Envio pelo WhatsApp',
      'as mensagens estão falhando: ' || public.saude_erro_meta(v_grave),
      'Resolva na Meta ou no Supabase como dito ao lado. As que ainda estão tentando saem sozinhas depois.');
  elsif v_falhou24 >= 5 and v_falhou24 > v_enviadas then
    v_itens := v_itens || public.saude_item('falhas', 'problema', 'Envio pelo WhatsApp',
      'mais falhas que envios nas últimas 24h (' || v_falhou24 || ' falharam, '
      || v_enviadas || ' saíram). Motivo mais comum: ' || public.saude_erro_meta(v_cod_24),
      'Veja o histórico em Notificações, num restaurante, para o motivo de cada uma.');
  elsif v_falhando > 0 or v_falhou24 > 0 then
    v_itens := v_itens || public.saude_item('falhas', 'atencao', 'Envio pelo WhatsApp',
      concat_ws(' ',
        case when v_falhou24 > 0 then v_falhou24 || ' falharam nas últimas 24h (' || v_enviadas
             || ' saíram). Motivo mais comum: ' || public.saude_erro_meta(v_cod_24) end,
        case when v_falhando > 0 then v_falhando || ' tentando de novo agora: '
             || public.saude_erro_meta(v_cod_agora) end));
  else
    v_itens := v_itens || public.saude_item('falhas', 'ok', 'Envio pelo WhatsApp',
      v_enviadas || ' enviada(s) nas últimas 24h, nenhuma falha.');
  end if;
  select string_agg(x.nome || ': ' || x.usado || ' de ' || x.teto, '; ' order by x.pct desc)
    into v_lista
    from (select s.nome, public.mensagens_no_mes(s.id) as usado,
                 public.teto_mensagens(s.id) as teto,
                 public.mensagens_no_mes(s.id)::numeric
                   / nullif(public.teto_mensagens(s.id), 0) as pct
            from public.saloes s
           where s.id in (select distinct n.salao_id from public.notificacoes n
                           where n.enviado_em > now() - interval '35 days')) x
   where x.teto > 0 and x.pct >= 0.9;
  if v_lista is not null then
    v_negocio := v_negocio || public.saude_item('franquia', 'atencao',
      'Restaurantes com as mensagens acabando', v_lista || '.',
      'Ofereça um plano maior ou mensagens extras.');
  end if;
  if v_bloqueadas > 0 then
    v_negocio := v_negocio || public.saude_item('franquia_parada', 'atencao',
      'Mensagens paradas pela franquia', v_bloqueadas
      || ' mensagem(ns) esperando porque a franquia do restaurante acabou.');
  end if;
  select string_agg(s.nome || case when a.vence_em >= current_date
                                   then ' vence em ' else ' venceu em ' end
                    || to_char(a.vence_em, 'DD/MM'), '; ' order by a.vence_em)
    into v_lista
    from public.assinaturas a join public.saloes s on s.id = a.salao_id
   where a.status = 'ativa'
     and a.vence_em between current_date - 7 and current_date + 3;
  if v_lista is not null then
    v_negocio := v_negocio || public.saude_item('vencimentos', 'atencao',
      'Assinaturas vencendo', v_lista || '.',
      'Quem passa do vencimento cai para o Grátis e para de receber mensagens.');
  end if;
  select case when bool_or(i->>'nivel' = 'problema') then 'problema'
              when bool_or(i->>'nivel' = 'atencao')  then 'atencao'
              else 'ok' end
    into v_nivel
    from jsonb_array_elements(v_itens) i;
  return jsonb_build_object(
    'nivel', v_nivel,
    'verificadoEm', now(),
    'itens', v_itens,
    'negocio', v_negocio,
    'numeros', jsonb_build_object(
      'enviadas24h', v_enviadas, 'falhas24h', v_falhou24,
      'pendentes', v_pendentes, 'ultimoEnvio', v_ultimo));
end $$;
create or replace function public.saude_plataforma()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma abre o check-up.'
      using errcode = 'insufficient_privilege';
  end if;
  return public.saude_verificar();
end $$;
create or replace function public.saude_publica()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'nivel', s->>'nivel',
    'verificadoEm', s->'verificadoEm',
    'problemas', coalesce((select jsonb_agg(i->>'chave')
                             from jsonb_array_elements(s->'itens') i
                            where i->>'nivel' = 'problema'), '[]'::jsonb),
    'atencao', coalesce((select jsonb_agg(i->>'chave')
                           from jsonb_array_elements(s->'itens') i
                          where i->>'nivel' = 'atencao'), '[]'::jsonb))
    from (select public.saude_verificar() as s) x
$$;
revoke all on function public.saude_item(text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.saude_erro_meta(text)  from public, anon, authenticated;
revoke all on function public.saude_erro_grave(text) from public, anon, authenticated;
revoke all on function public.saude_verificar()      from public, anon, authenticated;
revoke all on function public.saude_publica()        from public, anon, authenticated;
revoke all on function public.saude_plataforma()     from public, anon;
grant execute on function public.saude_plataforma() to authenticated;
grant execute on function public.saude_publica() to service_role;

alter table public.servicos add column if not exists procedimento text;
do $$ begin
  alter table public.servicos add constraint servicos_procedimento_tamanho
    check (procedimento is null or length(procedimento) <= 4000);
exception when duplicate_object then null; end $$;
create table if not exists public.clientes_lembretes (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  cliente_id    uuid not null references public.clientes(id) on delete cascade,
  marcas        text[] not null default '{}',
  texto         text,
  atualizado_em timestamptz not null default now(),
  check (cardinality(marcas) <= 12),
  check (texto is null or length(texto) <= 1000)
);
create unique index if not exists ux_lembrete_cliente on public.clientes_lembretes(cliente_id);
create index if not exists ix_lembrete_salao on public.clientes_lembretes(salao_id);
create or replace function public.tg_lembrete_cliente()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.clientes c
                  where c.id = new.cliente_id and c.salao_id = new.salao_id) then
    raise exception 'Esta cliente não é deste restaurante.' using errcode = 'check_violation';
  end if;
  new.marcas := coalesce(array(
    select m from (select left(btrim(x), 40) as m, min(o) as o
                     from unnest(new.marcas) with ordinality as t(x, o)
                    where btrim(coalesce(x, '')) <> ''
                    group by left(btrim(x), 40)) s
     order by o), '{}');
  new.texto := nullif(btrim(coalesce(new.texto, '')), '');
  if tg_op = 'UPDATE' then new.atualizado_em := now(); end if;
  return new;
end $$;
drop trigger if exists tg_lembrete_cliente on public.clientes_lembretes;
create trigger tg_lembrete_cliente
  before insert or update on public.clientes_lembretes
  for each row execute function public.tg_lembrete_cliente();
alter table public.clientes_lembretes enable row level security;
drop policy if exists lembretes_equipe on public.clientes_lembretes;
create policy lembretes_equipe on public.clientes_lembretes
  for all to authenticated
  using (public.e_equipe(salao_id)) with check (public.e_equipe(salao_id));
grant select, insert, update, delete on public.clientes_lembretes to authenticated;
revoke all on public.clientes_lembretes from anon;
revoke all on function public.tg_lembrete_cliente() from public, anon, authenticated;
do $$ begin
  if to_regprocedure('public.tg_suporte()') is not null then
    drop trigger if exists zz_suporte on public.clientes_lembretes;
    create trigger zz_suporte after insert or update or delete on public.clientes_lembretes
      for each row execute function public.tg_suporte();
  end if;
end $$;
create table if not exists public.procedimentos (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  nome          text not null,
  servico_id    uuid references public.servicos(id) on delete set null,
  produtos      text,
  passos        text,
  criado_em     timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  check (length(btrim(nome)) between 1 and 80),
  check (produtos is null or length(produtos) <= 2000),
  check (passos is null or length(passos) <= 8000)
);
create index if not exists ix_procedimentos_salao on public.procedimentos(salao_id);
create or replace function public.tg_procedimento()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.servico_id is not null and not exists (
       select 1 from public.servicos s where s.id = new.servico_id and s.salao_id = new.salao_id) then
    raise exception 'Este serviço não é deste restaurante.' using errcode = 'check_violation';
  end if;
  new.nome := btrim(new.nome);
  new.produtos := nullif(btrim(coalesce(new.produtos, '')), '');
  new.passos := nullif(btrim(coalesce(new.passos, '')), '');
  if tg_op = 'UPDATE' then new.atualizado_em := now(); end if;
  return new;
end $$;
drop trigger if exists tg_procedimento on public.procedimentos;
create trigger tg_procedimento
  before insert or update on public.procedimentos
  for each row execute function public.tg_procedimento();
alter table public.procedimentos enable row level security;
drop policy if exists procedimentos_ler on public.procedimentos;
create policy procedimentos_ler on public.procedimentos
  for select to authenticated using (public.e_equipe(salao_id));
drop policy if exists procedimentos_escrever on public.procedimentos;
create policy procedimentos_escrever on public.procedimentos
  for all to authenticated
  using (public.e_gestor(salao_id)) with check (public.e_gestor(salao_id));
grant select, insert, update, delete on public.procedimentos to authenticated;
revoke all on public.procedimentos from anon;
revoke all on function public.tg_procedimento() from public, anon, authenticated;
do $$ begin
  if to_regprocedure('public.tg_suporte()') is not null then
    drop trigger if exists zz_suporte on public.procedimentos;
    create trigger zz_suporte after insert or update or delete on public.procedimentos
      for each row execute function public.tg_suporte();
  end if;
end $$;

create or replace function public.tg_salao_campos_da_plataforma()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('role', true), 'none') not in ('anon', 'authenticated')
     or public.is_super()
     or coalesce(current_setting('pedihub.plataforma', true), '') = 'sim' then
    return new;
  end if;
  if new.status is distinct from old.status then
    raise exception 'Só a plataforma muda a situação do restaurante (ativo, suspenso ou cancelado).'
      using errcode = 'insufficient_privilege';
  end if;
  if new.criado_em is distinct from old.criado_em then
    raise exception 'A data de criação do restaurante não muda.'
      using errcode = 'insufficient_privilege';
  end if;
  return new;
end $$;
drop trigger if exists tg_salao_campos_da_plataforma on public.saloes;
create trigger tg_salao_campos_da_plataforma
  before update on public.saloes
  for each row execute function public.tg_salao_campos_da_plataforma();
revoke all on function public.tg_salao_campos_da_plataforma() from public, anon, authenticated;
drop policy if exists salao_ler on public.saloes;
create policy salao_ler on public.saloes for select to authenticated
  using ( public.e_equipe(id) );

alter table public.pacote_clientes add column if not exists valor numeric(10,2);
alter table public.pacote_clientes add column if not exists pago_em timestamptz;
alter table public.pacote_clientes add column if not exists forma_pagamento text;
alter table public.pacote_clientes add column if not exists comanda_id uuid
  references public.comandas(id) on delete set null;
do $$ begin
  alter table public.pacote_clientes add constraint pacote_clientes_valor_check
    check (valor is null or valor >= 0);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.pacote_clientes add constraint pacote_clientes_forma_check
    check (forma_pagamento is null
           or forma_pagamento in ('pix', 'dinheiro', 'debito', 'credito', 'transferencia'));
exception when duplicate_object then null; end $$;
create or replace function public.refazer_textos_do_pacote(p_pacote_cliente uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.notificacoes n
     set corpo = coalesce(public.texto_agendamento(n.agendamento_id, 'lembrete'), n.corpo),
         variaveis = coalesce(public.variaveis_agendamento(n.agendamento_id, 'lembrete'), n.variaveis),
         modelo = public.modelo_de('lembrete')
   where n.tipo = 'lembrete' and n.status = 'pendente'
     and n.agendamento_id in (select a.id from public.agendamentos a
                               where a.pacote_cliente_id = p_pacote_cliente);
  update public.notificacoes n
     set corpo = coalesce(public.texto_lembrete_equipe(n.agendamento_id, n.profissional_id), n.corpo),
         variaveis = coalesce(public.variaveis_lembrete_equipe(n.agendamento_id, n.profissional_id), n.variaveis),
         modelo = public.modelo_de('lembrete_equipe')
   where n.tipo = 'lembrete_equipe' and n.status = 'pendente'
     and n.agendamento_id in (select a.id from public.agendamentos a
                               where a.pacote_cliente_id = p_pacote_cliente);
end $$;
create or replace function public.receber_pacote(
  p_pacote_cliente uuid, p_forma text, p_valor numeric default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r record; v_valor numeric(10,2); v_comanda uuid; v_ids uuid[]; v_id uuid;
begin
  select pc.*, p.salao_id, p.nome as pacote_nome into r
    from public.pacote_clientes pc
    join public.pacotes p on p.id = pc.pacote_id
   where pc.id = p_pacote_cliente;
  if r.id is null then
    raise exception 'Não achei este pacote da cliente.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(r.salao_id) then
    raise exception 'Só o balcão e a gestão registram pagamento.'
      using errcode = 'insufficient_privilege';
  end if;
  if r.cancelado_em is not null then
    raise exception 'Este pacote foi cancelado.' using errcode = 'check_violation';
  end if;
  if r.pago_em is not null then
    raise exception 'Este pacote já está pago.' using errcode = 'check_violation';
  end if;
  if coalesce(p_forma, '') not in ('pix', 'dinheiro', 'debito', 'credito', 'transferencia') then
    raise exception 'Escolha como ela pagou: Pix, dinheiro, cartão ou transferência.'
      using errcode = 'check_violation';
  end if;
  v_valor := round(coalesce(p_valor, r.valor, 0), 2);
  if v_valor <= 0 then
    raise exception 'Diga quanto ela pagou.' using errcode = 'check_violation';
  end if;
  insert into public.comandas (salao_id, cliente_id, automatica)
       values (r.salao_id, r.cliente_id, true)
    returning id into v_comanda;
  insert into public.comanda_itens (comanda_id, tipo, descricao, qtd, preco_unit)
       values (v_comanda, 'servico', 'Pacote ' || r.pacote_nome, 1, v_valor);
  insert into public.pagamentos (comanda_id, forma, valor)
       values (v_comanda, p_forma, v_valor);
  update public.comandas set status = 'fechada', fechada_em = now() where id = v_comanda;
  update public.pacote_clientes
     set valor = v_valor, pago_em = now(), forma_pagamento = p_forma, comanda_id = v_comanda
   where id = p_pacote_cliente;
  select coalesce(array_agg(a.id order by a.inicio), '{}') into v_ids
    from public.agendamentos a
   where a.pacote_cliente_id = p_pacote_cliente and a.status = 'pendente'
     and a.arquivado_em is null and a.inicio > now();
  if cardinality(v_ids) > 0 then
    update public.agendamentos set status = 'confirmado' where id = any(v_ids);
    foreach v_id in array v_ids loop
      perform public.refazer_lembrete_cliente(v_id);
      perform public.refazer_lembrete_equipe(v_id);
    end loop;
    perform public.juntar_mensagens_do_pacote(v_ids, r.pacote_nome);
  end if;
  perform public.refazer_textos_do_pacote(p_pacote_cliente);
  return jsonb_build_object('ok', true, 'comanda', v_comanda, 'valor', v_valor,
                            'confirmadas', cardinality(v_ids));
end $$;
create or replace function public.desfazer_recebimento_pacote(p_pacote_cliente uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r record;
begin
  select pc.*, p.salao_id into r
    from public.pacote_clientes pc join public.pacotes p on p.id = pc.pacote_id
   where pc.id = p_pacote_cliente;
  if r.id is null then
    raise exception 'Não achei este pacote da cliente.' using errcode = 'check_violation';
  end if;
  if not public.e_gestor(r.salao_id) then
    raise exception 'Só o proprietário ou um administrador desfaz um recebimento.'
      using errcode = 'insufficient_privilege';
  end if;
  if r.pago_em is null then
    raise exception 'Este pacote ainda não foi pago.' using errcode = 'check_violation';
  end if;
  update public.pacote_clientes
     set pago_em = null, forma_pagamento = null, comanda_id = null
   where id = p_pacote_cliente;
  delete from public.comandas where id = r.comanda_id and automatica;
  update public.agendamentos set status = 'pendente'
   where pacote_cliente_id = p_pacote_cliente and status = 'confirmado'
     and arquivado_em is null and inicio > now();
  update public.notificacoes n
     set status = 'cancelado', motivo = 'o pagamento do pacote foi desfeito'
   where n.status = 'pendente'
     and (n.chave = 'pacote_agenda:' || p_pacote_cliente
          or (n.tipo in ('lembrete', 'lembrete_equipe', 'confirmacao')
              and n.agendamento_id in (select a.id from public.agendamentos a
                                        where a.pacote_cliente_id = p_pacote_cliente
                                          and a.status = 'pendente')));
  perform public.refazer_textos_do_pacote(p_pacote_cliente);
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.datas_do_pacote(p_ids uuid[])
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_fuso text; v_hora text; v_lista text[];
begin
  select coalesce(sa.fuso, 'America/Sao_Paulo') into v_fuso
    from public.agendamentos a join public.saloes sa on sa.id = a.salao_id
   where a.id = p_ids[1];
  select mode() within group (order by to_char(a.inicio at time zone v_fuso, 'HH24:MI'))
    into v_hora
    from public.agendamentos a where a.id = any(p_ids);
  select array_agg(to_char(a.inicio at time zone v_fuso, 'DD/MM')
                   || case when to_char(a.inicio at time zone v_fuso, 'HH24:MI') <> v_hora
                           then ' (' || to_char(a.inicio at time zone v_fuso, 'HH24:MI') || ')'
                           else '' end
                   order by a.inicio)
    into v_lista
    from public.agendamentos a where a.id = any(p_ids);
  return jsonb_build_object('hora', v_hora, 'datas',
    case when cardinality(v_lista) <= 1 then coalesce(v_lista[1], '')
         else array_to_string(v_lista[1:cardinality(v_lista) - 1], ', ')
              || ' e ' || v_lista[cardinality(v_lista)] end);
end $$;
create or replace function public.juntar_mensagens_do_pacote(p_ids uuid[], p_pacote text)
returns void language plpgsql security definer set search_path = public as $$
declare d jsonb; v_datas text; v_hora text; v_serv text; v_data1 text; v_serv1 text; v_fuso text;
begin
  if cardinality(p_ids) < 2 then return; end if;
  d := public.datas_do_pacote(p_ids);
  v_datas := public.variavel_limpa(d->>'datas');
  v_hora  := public.variavel_limpa(d->>'hora');
  v_serv  := public.variavel_limpa('pacote ' || p_pacote);
  select to_char(a.inicio at time zone coalesce(sa.fuso, 'America/Sao_Paulo'), 'DD/MM/YYYY'),
         coalesce((select string_agg(sv.nome, ' + ' order by asv.ordem)
                     from public.agendamento_servicos asv
                     join public.servicos sv on sv.id = asv.servico_id
                    where asv.agendamento_id = a.id), 'atendimento')
    into v_data1, v_serv1
    from public.agendamentos a join public.saloes sa on sa.id = a.salao_id
   where a.id = p_ids[1];
  update public.notificacoes
     set status = 'cancelado', motivo = 'pacote: uma mensagem só, com todas as datas'
   where agendamento_id = any(p_ids[2:])
     and tipo in ('confirmacao', 'novo') and status = 'pendente';
  if exists (select 1 from public.agendamentos a where a.id = p_ids[1] and a.status = 'pendente') then
    null;
  elsif public.agenda_do_pacote(p_ids, p_pacote) then
    update public.notificacoes
       set status = 'cancelado', motivo = 'pacote: a lista de horários vai numa mensagem só'
     where agendamento_id = p_ids[1] and tipo = 'confirmacao' and status = 'pendente';
  else
    update public.notificacoes
       set variaveis = jsonb_set(jsonb_set(jsonb_set(variaveis,
                         '{1}', to_jsonb(v_datas)), '{2}', to_jsonb(v_hora)), '{3}', to_jsonb(v_serv)),
           corpo = replace(replace(corpo, v_data1, d->>'datas'), v_serv1, 'pacote ' || p_pacote)
     where agendamento_id = p_ids[1] and tipo = 'confirmacao' and status = 'pendente'
       and jsonb_typeof(variaveis) = 'array' and jsonb_array_length(variaveis) >= 4;
  end if;
  update public.notificacoes
     set variaveis = jsonb_set(jsonb_set(jsonb_set(variaveis,
                       '{2}', to_jsonb(v_serv)), '{3}', to_jsonb(v_datas)), '{4}', to_jsonb(v_hora)),
         corpo = replace(replace(corpo, v_data1, d->>'datas'), v_serv1, 'pacote ' || p_pacote)
   where agendamento_id = p_ids[1] and tipo = 'novo' and status = 'pendente'
     and jsonb_typeof(variaveis) = 'array' and jsonb_array_length(variaveis) >= 5;
end $$;
create or replace function public.montar_pacote(
  p_pacote uuid, p_cliente uuid, p_valor numeric default null, p_forma text default null,
  p_profissional uuid default null, p_semanas jsonb default '[]'::jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_pac public.pacotes%rowtype;
  v_fuso text; v_n int; i int; w jsonb;
  v_ini timestamptz; v_fim timestamptz; v_servs uuid[]; v_motivo text;
  v_inis timestamptz[] := '{}'; v_fins timestamptz[] := '{}';
  v_semanas jsonb := '[]'::jsonb; v_problema boolean := false;
  v_primeiro date; v_vence date; v_dia date;
  v_pc uuid; v_ag uuid; v_ids uuid[] := '{}'; v_ordem int; s record;
  v_reserva boolean;
begin
  select * into v_pac from public.pacotes p where p.id = p_pacote and p.ativo;
  if v_pac.id is null then
    raise exception 'Pacote não encontrado ou desativado.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(v_pac.salao_id) then
    raise exception 'Só o balcão e a gestão vinculam cliente ao pacote.'
      using errcode = 'insufficient_privilege';
  end if;
  perform public.exigir_recurso(v_pac.salao_id, 'pacotes', 'Vender pacote');
  if not exists (select 1 from public.clientes c
                  where c.id = p_cliente and c.salao_id = v_pac.salao_id) then
    raise exception 'Esta cliente não é deste restaurante.' using errcode = 'check_violation';
  end if;
  if p_valor is not null and p_valor < 0 then
    raise exception 'O valor do pacote não pode ser negativo.' using errcode = 'check_violation';
  end if;
  if p_forma is not null and coalesce(p_valor, 0) <= 0 then
    raise exception 'Diga quanto ela pagou.' using errcode = 'check_violation';
  end if;
  p_semanas := coalesce(p_semanas, '[]'::jsonb);
  if p_semanas = '{}'::jsonb then p_semanas := '[]'::jsonb; end if;
  if jsonb_typeof(p_semanas) <> 'array' then
    raise exception 'As semanas vieram num formato que não entendo.' using errcode = 'check_violation';
  end if;
  v_n := jsonb_array_length(p_semanas);
  if v_n > v_pac.sessoes then
    raise exception 'O pacote tem % sessões, e você marcou % semanas.', v_pac.sessoes, v_n
      using errcode = 'check_violation';
  end if;
  select coalesce(sa.fuso, 'America/Sao_Paulo') into v_fuso
    from public.saloes sa where sa.id = v_pac.salao_id;
  if v_n > 0 then
    if not exists (select 1 from public.profissionais pr
                    where pr.id = p_profissional and pr.salao_id = v_pac.salao_id and pr.ativo) then
      raise exception 'Escolha quem vai atender.' using errcode = 'check_violation';
    end if;
    begin
      select min(((x->>'inicio')::timestamptz at time zone v_fuso)::date) into v_primeiro
        from jsonb_array_elements(p_semanas) x;
    exception when others then
      raise exception 'Uma das datas veio num formato que não entendo.' using errcode = 'check_violation';
    end;
    v_vence := v_primeiro + v_pac.validade_dias;
    for i in 0 .. v_n - 1 loop
      w := p_semanas->i;
      v_ini := (w->>'inicio')::timestamptz;
      v_servs := coalesce(array(select x::uuid from jsonb_array_elements_text(
                   case when jsonb_typeof(w->'servicos') = 'array' then w->'servicos' else '[]'::jsonb end) x),
                 '{}');
      v_dia := (v_ini at time zone v_fuso)::date;
      v_fim := null;
      v_motivo := case
        when cardinality(v_servs) = 0 then 'Escolha o que ela faz nesta semana.'
        when exists (select 1 from unnest(v_servs) sv(id)
                      where not exists (select 1 from public.pacote_servicos ps
                                         where ps.pacote_id = p_pacote and ps.servico_id = sv.id))
          then 'Um dos serviços desta semana não está no pacote.'
        when v_ini <= now() then 'Esta data já passou.'
        when not (extract(dow from v_dia)::smallint = any(v_pac.dias))
          then 'O pacote vale só ' || public.dias_por_extenso(v_pac.dias) || '.'
        when v_dia > v_vence
          then 'Passa da validade do pacote (vence em ' || to_char(v_vence, 'DD/MM') || ').'
      end;
      if v_motivo is null then
        v_fim := v_ini + make_interval(mins => public.duracao_dos_servicos(p_profissional, v_servs));
        v_motivo := public.porque_nao_cabe(p_profissional, v_ini, v_fim, null);
      end if;
      if v_motivo is null and exists (
           select 1 from unnest(v_inis, v_fins) as o(ini, fim)
            where o.ini < v_fim and v_ini < o.fim) then
        v_motivo := 'Bate com outra semana deste mesmo pacote.';
      end if;
      v_inis := v_inis || v_ini;
      v_fins := v_fins || coalesce(v_fim, v_ini);
      v_problema := v_problema or v_motivo is not null;
      v_semanas := v_semanas || jsonb_build_object('semana', i + 1, 'ok', v_motivo is null,
                                                   'motivo', v_motivo);
    end loop;
    if v_problema then
      return jsonb_build_object('ok', false, 'semanas', v_semanas);
    end if;
  else
    v_vence := public.hoje_no_salao(v_pac.salao_id) + v_pac.validade_dias;
  end if;
  v_reserva := p_forma is null and coalesce(p_valor, 0) > 0;
  insert into public.pacote_clientes (pacote_id, cliente_id, sessoes, vence_em, valor)
       values (p_pacote, p_cliente, v_pac.sessoes, v_vence, nullif(round(coalesce(p_valor, 0), 2), 0))
    returning id into v_pc;
  if p_forma is not null then
    perform public.receber_pacote(v_pc, p_forma, p_valor);
  end if;
  for i in 0 .. v_n - 1 loop
    w := p_semanas->i;
    v_servs := array(select x::uuid from jsonb_array_elements_text(w->'servicos') x);
    begin
      insert into public.agendamentos
        (salao_id, cliente_id, profissional_id, inicio, fim, status, origem,
         valor_previsto, criado_por, pacote_cliente_id)
      values (v_pac.salao_id, p_cliente, p_profissional, v_inis[i + 1], v_fins[i + 1],
              case when v_reserva then 'pendente' else 'confirmado' end, 'recepcao', 0, auth.uid(), v_pc)
      returning id into v_ag;
    exception when exclusion_violation then
      raise exception 'Alguém acabou de marcar no horário da semana %. Confira e tente de novo.', i + 1
        using errcode = 'check_violation';
    end;
    v_ordem := 1;
    for s in
      select sv.id, coalesce(sp.duracao_min, sv.duracao_min) + sv.intervalo_min as dur,
             coalesce(sv.comissao_pct, pr.comissao_pct, 0) as com
        from unnest(v_servs) with ordinality as pedido(id, pos)
        join public.servicos sv on sv.id = pedido.id
        join public.profissionais pr on pr.id = p_profissional
        left join public.servicos_profissionais sp
               on sp.servico_id = sv.id and sp.profissional_id = p_profissional
       order by pedido.pos
    loop
      insert into public.agendamento_servicos
        (agendamento_id, servico_id, ordem, duracao_min, preco, comissao_pct)
      values (v_ag, s.id, v_ordem, s.dur, null, s.com);
      v_ordem := v_ordem + 1;
    end loop;
    v_ids := v_ids || v_ag;
  end loop;
  perform public.juntar_mensagens_do_pacote(v_ids, v_pac.nome);
  return jsonb_build_object('ok', true, 'pacoteCliente', v_pc, 'agendamentos', to_jsonb(v_ids),
                            'venceEm', v_vence, 'reservadas', v_reserva and v_n > 0,
                            'datas', case when v_n > 0 then public.datas_do_pacote(v_ids) end);
end $$;
revoke all on function public.receber_pacote(uuid, text, numeric) from public, anon;
revoke all on function public.desfazer_recebimento_pacote(uuid) from public, anon;
revoke all on function public.montar_pacote(uuid, uuid, numeric, text, uuid, jsonb) from public, anon;
grant execute on function public.receber_pacote(uuid, text, numeric) to authenticated;
grant execute on function public.desfazer_recebimento_pacote(uuid) to authenticated;
grant execute on function public.montar_pacote(uuid, uuid, numeric, text, uuid, jsonb) to authenticated;
revoke all on function public.datas_do_pacote(uuid[]) from public, anon, authenticated;
revoke all on function public.refazer_textos_do_pacote(uuid) from public, anon, authenticated;
revoke all on function public.juntar_mensagens_do_pacote(uuid[], text) from public, anon, authenticated;

create table if not exists public.pacote_comissoes (
  id                uuid primary key default gen_random_uuid(),
  salao_id          uuid not null references public.saloes(id) on delete cascade,
  agendamento_id    uuid not null references public.agendamentos(id) on delete cascade,
  pacote_cliente_id uuid references public.pacote_clientes(id) on delete set null,
  profissional_id   uuid references public.profissionais(id) on delete set null,
  base              numeric(10,2) not null check (base >= 0),
  comissao          numeric(10,2) not null check (comissao >= 0),
  atendida_em       timestamptz not null default now()
);
create unique index if not exists ux_pacote_comissao_agend on public.pacote_comissoes(agendamento_id);
create index if not exists ix_pacote_comissao_salao on public.pacote_comissoes(salao_id, atendida_em);
create or replace function public.fator_do_pacote(p_pacote_cliente uuid)
returns numeric language plpgsql stable security definer set search_path = public as $$
declare v_valor numeric; v_sessoes int; v_soma numeric; v_n int; v_den numeric;
begin
  select coalesce(nullif(pc.valor, 0), p.preco, 0), pc.sessoes
    into v_valor, v_sessoes
    from public.pacote_clientes pc join public.pacotes p on p.id = pc.pacote_id
   where pc.id = p_pacote_cliente;
  if coalesce(v_valor, 0) <= 0 then return 0; end if;
  select coalesce(sum(x.cheio), 0), count(*) into v_soma, v_n
    from (select a.id, coalesce(sum(s.preco), 0) as cheio
            from public.agendamentos a
            join public.agendamento_servicos s on s.agendamento_id = a.id
           where a.pacote_cliente_id = p_pacote_cliente
             and a.status in ('pendente', 'confirmado', 'em_atendimento', 'concluido')
           group by a.id) x;
  if v_n = 0 or v_soma <= 0 then return 0; end if;
  v_den := v_soma + greatest(coalesce(v_sessoes, 0) - v_n, 0) * (v_soma / v_n);
  return least(1, v_valor / v_den);
end $$;
create or replace function public.tg_pacote_comissao()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_fator numeric; v_base numeric := 0; v_com numeric := 0; s record; t record;
begin
  if tg_op = 'UPDATE' and old.status = 'concluido' and new.status <> 'concluido' then
    delete from public.pacote_comissoes where agendamento_id = new.id;
    return new;
  end if;
  if new.status <> 'concluido' or new.pacote_cliente_id is null then return new; end if;
  if tg_op = 'UPDATE' and old.status = 'concluido' then return new; end if;
  if exists (select 1 from public.comandas c where c.agendamento_id = new.id) then
    return new;
  end if;
  v_fator := public.fator_do_pacote(new.pacote_cliente_id);
  for s in select asv.servico_id, coalesce(asv.preco, 0) as preco
             from public.agendamento_servicos asv where asv.agendamento_id = new.id loop
    t := public.comissao_de('servico', s.servico_id, null, new.profissional_id);
    v_base := v_base + s.preco * v_fator;
    v_com := v_com + s.preco * v_fator * coalesce(t.pct, 0) / 100 + coalesce(t.fixa, 0);
  end loop;
  v_base := round(v_base, 2);
  v_com := round(v_com, 2);
  insert into public.pacote_comissoes
    (salao_id, agendamento_id, pacote_cliente_id, profissional_id, base, comissao)
  values (new.salao_id, new.id, new.pacote_cliente_id, new.profissional_id, v_base, v_com)
  on conflict (agendamento_id) do update
    set profissional_id = excluded.profissional_id, base = excluded.base,
        comissao = excluded.comissao, atendida_em = now();
  return new;
end $$;
drop trigger if exists tg_pacote_comissao on public.agendamentos;
create trigger tg_pacote_comissao
  after insert or update of status on public.agendamentos
  for each row execute function public.tg_pacote_comissao();
alter table public.pacote_comissoes enable row level security;
drop policy if exists pacote_comissoes_ler on public.pacote_comissoes;
create policy pacote_comissoes_ler on public.pacote_comissoes
  for select to authenticated using (public.e_gestor(salao_id));
grant select on public.pacote_comissoes to authenticated;
revoke insert, update, delete on public.pacote_comissoes from authenticated;
revoke all on public.pacote_comissoes from anon;
revoke all on function public.fator_do_pacote(uuid) from public, anon, authenticated;
revoke all on function public.tg_pacote_comissao() from public, anon, authenticated;

create or replace function public.mensagens_do_pacote()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select a.valor = 'true'::jsonb from public.plataforma_ajustes a
                    where a.chave = 'mensagensPacote'), false)
$$;
create or replace function public.gravar_aviso_do_pacote(
  p_salao uuid, p_tipo text, p_chave text, p_motivo text,
  p_quando timestamptz, p_folga interval, p_alvo timestamptz,
  p_destino text, p_cliente uuid, p_agendamento uuid, p_corpo text, p_variaveis jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v public.notificacoes%rowtype;
begin
  select * into v from public.notificacoes n where n.salao_id = p_salao and n.chave = p_chave;
  if p_motivo is not null then
    update public.notificacoes set status = 'cancelado', motivo = p_motivo
     where id = v.id and status = 'pendente';
    return;
  end if;
  if v.id is not null and v.status not in ('pendente', 'cancelado') then return; end if;
  if p_quando > now() + p_folga then
    if v.id is null then
      insert into public.notificacoes
        (salao_id, tipo, destino, cliente_id, agendamento_id, quando, corpo, chave, modelo, variaveis)
      values (p_salao, p_tipo, p_destino, p_cliente, p_agendamento, p_quando, p_corpo, p_chave,
              public.modelo_de(p_tipo), p_variaveis)
      on conflict (salao_id, chave) do nothing;
    else
      update public.notificacoes
         set status = 'pendente', motivo = null, quando = p_quando, destino = p_destino,
             agendamento_id = p_agendamento, corpo = p_corpo, variaveis = p_variaveis,
             modelo = public.modelo_de(p_tipo), tentativas = 0, proxima_em = null,
             erro_codigo = null, erro_msg = null
       where id = v.id;
    end if;
  elsif v.status = 'pendente' then
    if v.quando < p_alvo then
      update public.notificacoes
         set destino = p_destino, agendamento_id = p_agendamento, corpo = p_corpo,
             variaveis = p_variaveis
       where id = v.id;
    else
      update public.notificacoes
         set status = 'cancelado', motivo = 'a sessão passou para antes do aviso'
       where id = v.id;
    end if;
  end if;
end $$;
create or replace function public.avisos_do_pacote(p_pacote_cliente uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  r record; v_tel text; v_fuso text; v_prim record; v_ult record; v_quando timestamptz;
  v_nome text; v_quando_txt text; v_motivo text; v_comum text;
  v_dias text[] := array['domingo','segunda','terça','quarta','quinta','sexta','sábado'];
begin
  select pc.id, pc.cliente_id, pc.pacote_id, pc.valor, pc.pago_em, pc.cancelado_em, pc.criado_em,
         p.nome as pacote, p.salao_id, sa.nome as casa, coalesce(sa.fuso, 'America/Sao_Paulo') as fuso,
         sa.cfg, c.nome as cliente, c.telefone
    into r
    from public.pacote_clientes pc
    join public.pacotes p on p.id = pc.pacote_id
    join public.saloes sa on sa.id = p.salao_id
    join public.clientes c on c.id = pc.cliente_id
   where pc.id = p_pacote_cliente;
  if r.id is null then return; end if;
  v_fuso := r.fuso;
  v_tel := public.so_digitos(r.telefone);
  if r.cancelado_em is null then
    update public.notificacoes n
       set status = 'cancelado', motivo = 'pacote renovado'
     where n.salao_id = r.salao_id and n.tipo = 'pacote_renovar' and n.status = 'pendente'
       and n.chave in (select 'pacote_renovar:' || x.id from public.pacote_clientes x
                        where x.cliente_id = r.cliente_id and x.pacote_id = r.pacote_id
                          and x.id <> r.id and x.criado_em < r.criado_em);
  end if;
  select a.id, a.inicio, a.status into v_prim from public.agendamentos a
   where a.pacote_cliente_id = r.id and a.arquivado_em is null
     and a.status in ('pendente', 'confirmado', 'em_atendimento', 'concluido')
   order by a.inicio limit 1;
  select a.id, a.inicio, a.status into v_ult from public.agendamentos a
   where a.pacote_cliente_id = r.id and a.arquivado_em is null
     and a.status in ('pendente', 'confirmado', 'em_atendimento', 'concluido')
   order by a.inicio desc limit 1;
  v_comum := case
    when r.cancelado_em is not null then 'pacote cancelado'
    when not public.mensagens_do_pacote() then 'mensagens do pacote desligadas'
    when coalesce(v_tel, '') = '' then 'cliente sem telefone'
    when v_prim.id is null then 'pacote sem sessão marcada'
  end;
  v_nome := public.variavel_limpa(split_part(btrim(coalesce(r.cliente, 'cliente')), ' ', 1));
  if v_comum is null then
    v_quando := ((((v_ult.inicio at time zone v_fuso)::date - 6) + time '10:00') at time zone v_fuso);
    v_quando_txt := v_dias[extract(dow from (v_ult.inicio at time zone v_fuso))::int + 1]
                    || ', ' || to_char(v_ult.inicio at time zone v_fuso, 'DD/MM "às" HH24:MI');
  end if;
  v_motivo := coalesce(v_comum, case
    when not public.notif_liga(r.salao_id, 'notifPacoteRenova', true) then 'desligado pelo restaurante'
    when exists (select 1 from public.pacote_clientes y
                  where y.cliente_id = r.cliente_id and y.pacote_id = r.pacote_id
                    and y.id <> r.id and y.cancelado_em is null and y.criado_em > r.criado_em)
      then 'pacote renovado'
    when public.pacote_sessoes_restantes(r.id) > 0 then 'ainda há sessão para marcar'
    when v_ult.status not in ('pendente', 'confirmado') then 'a última sessão já foi'
    when v_quando <= v_prim.inicio then 'pacote curto demais para o aviso'
  end);
  perform public.gravar_aviso_do_pacote(r.salao_id, 'pacote_renovar', 'pacote_renovar:' || r.id,
    v_motivo, v_quando, interval '0', v_ult.inicio, v_tel, r.cliente_id, v_ult.id,
    'Olá, ' || v_nome || '. Informação sobre o seu pacote ' || r.pacote || '.'
      || E'\n\n📅 Última sessão incluída: ' || v_quando_txt
      || E'\n🏪 Local: ' || r.casa
      || E'\n\nDepois dessa sessão, o pacote se encerra. Aviso automático do sistema de agendamento.',
    jsonb_build_array(v_nome, public.variavel_limpa(r.pacote),
                      public.variavel_limpa(v_quando_txt), public.variavel_limpa(r.casa)));
  perform public.gravar_aviso_do_pacote(r.salao_id, 'pacote_pagamento', 'pacote_pagamento:' || r.id,
    'sem lembrete de pagamento: o pacote confirma quando o restaurante registra o pagamento',
    null, interval '1 hour', v_prim.inicio, v_tel, r.cliente_id, v_prim.id, null, null);
end $$;
create or replace function public.refazer_avisos_de_pacote(p_salao uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare x record; v_n int := 0;
begin
  for x in
    select pc.id from public.pacote_clientes pc join public.pacotes p on p.id = pc.pacote_id
     where (p_salao is null or p.salao_id = p_salao) and pc.cancelado_em is null
       and exists (select 1 from public.agendamentos a
                    where a.pacote_cliente_id = pc.id and a.inicio > now()
                      and a.status in ('pendente', 'confirmado'))
  loop
    perform public.avisos_do_pacote(x.id);
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;
create or replace function public.agenda_do_pacote(p_ids uuid[], p_pacote text)
returns boolean language plpgsql security definer set search_path = public as $$
declare r record; v_tel text; v_lista text; v_nome text;
  v_dias text[] := array['dom','seg','ter','qua','qui','sex','sáb'];
begin
  if cardinality(p_ids) < 2 or not public.mensagens_do_pacote() then return false; end if;
  select a.salao_id, a.cliente_id, a.pacote_cliente_id, c.nome as cliente, c.telefone,
         sa.nome as casa, coalesce(sa.fuso, 'America/Sao_Paulo') as fuso,
         coalesce(pr.apelido, pr.nome, '—') as prof
    into r
    from public.agendamentos a
    join public.clientes c on c.id = a.cliente_id
    join public.saloes sa on sa.id = a.salao_id
    left join public.profissionais pr on pr.id = a.profissional_id
   where a.id = p_ids[1];
  if r.salao_id is null or r.pacote_cliente_id is null
     or not public.notif_liga(r.salao_id, 'notifConfirma', true) then
    return false;
  end if;
  v_tel := public.so_digitos(r.telefone);
  if coalesce(v_tel, '') = '' then return false; end if;
  v_nome := public.variavel_limpa(split_part(btrim(coalesce(r.cliente, 'cliente')), ' ', 1));
  select string_agg(v_dias[extract(dow from (a.inicio at time zone r.fuso))::int + 1] || ' '
           || to_char(a.inicio at time zone r.fuso, 'DD/MM "às" HH24:MI')
           || ' (' || coalesce((select string_agg(sv.nome, ' + ' order by asv.ordem)
                                  from public.agendamento_servicos asv
                                  join public.servicos sv on sv.id = asv.servico_id
                                 where asv.agendamento_id = a.id), 'atendimento') || ')',
           '; ' order by a.inicio)
    into v_lista
    from public.agendamentos a where a.id = any(p_ids);
  insert into public.notificacoes
    (salao_id, tipo, destino, cliente_id, agendamento_id, quando, corpo, chave, modelo, variaveis)
  values (r.salao_id, 'pacote_agenda', v_tel, r.cliente_id, p_ids[1], now(),
          'Olá, ' || v_nome || '. Seu pacote ' || p_pacote
            || ' está com os horários marcados.'
            || E'\n\n📅 Horários: ' || v_lista
            || E'\n🏪 Local: ' || r.casa
            || E'\n\nVocê recebe um lembrete antes de cada sessão. Aviso automático do sistema de agendamento.',
          'pacote_agenda:' || r.pacote_cliente_id, public.modelo_de('pacote_agenda'),
          jsonb_build_array(v_nome, public.variavel_limpa(p_pacote),
                            public.variavel_limpa(v_lista), public.variavel_limpa(r.casa)))
  on conflict (salao_id, chave) do nothing;
  return true;
end $$;
create or replace function public.tg_pacote_avisos()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.pacote_cliente_id is not null then
    perform public.avisos_do_pacote(new.pacote_cliente_id);
  end if;
  if tg_op = 'UPDATE' and old.pacote_cliente_id is not null
     and old.pacote_cliente_id is distinct from new.pacote_cliente_id then
    perform public.avisos_do_pacote(old.pacote_cliente_id);
  end if;
  return new;
end $$;
drop trigger if exists tg_pacote_avisos on public.agendamentos;
create trigger tg_pacote_avisos
  after insert or update of inicio, status, arquivado_em, pacote_cliente_id on public.agendamentos
  for each row execute function public.tg_pacote_avisos();
create or replace function public.tg_pacote_cliente_avisos()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.avisos_do_pacote(new.id);
  return new;
end $$;
drop trigger if exists tg_pacote_cliente_avisos on public.pacote_clientes;
create trigger tg_pacote_cliente_avisos
  after update of pago_em, valor, cancelado_em on public.pacote_clientes
  for each row execute function public.tg_pacote_cliente_avisos();
create or replace function public.tg_salao_avisos_de_pacote()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (old.cfg->'notifPacoteRenova') is distinct from (new.cfg->'notifPacoteRenova')
     or (old.cfg->'notifPacotePaga') is distinct from (new.cfg->'notifPacotePaga') then
    perform public.refazer_avisos_de_pacote(new.id);
  end if;
  return new;
end $$;
drop trigger if exists tg_salao_avisos_de_pacote on public.saloes;
create trigger tg_salao_avisos_de_pacote
  after update of cfg on public.saloes
  for each row execute function public.tg_salao_avisos_de_pacote();
create or replace function public.definir_mensagens_do_pacote(p_ligar boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma liga os modelos de mensagem.'
      using errcode = 'insufficient_privilege';
  end if;
  insert into public.plataforma_ajustes (chave, valor, atualizado_em)
       values ('mensagensPacote', to_jsonb(coalesce(p_ligar, false)), now())
  on conflict (chave) do update set valor = excluded.valor, atualizado_em = now();
  if not coalesce(p_ligar, false) then
    update public.notificacoes
       set status = 'cancelado', motivo = 'mensagens do pacote desligadas'
     where tipo in ('pacote_renovar', 'pacote_pagamento', 'pacote_agenda') and status = 'pendente';
  end if;
  v_n := public.refazer_avisos_de_pacote(null);
  return jsonb_build_object('ligado', public.mensagens_do_pacote(), 'pacotes', v_n);
end $$;
revoke all on function public.mensagens_do_pacote() from public, anon;
grant execute on function public.mensagens_do_pacote() to authenticated;
revoke all on function public.gravar_aviso_do_pacote(uuid, text, text, text, timestamptz, interval,
  timestamptz, text, uuid, uuid, text, jsonb) from public, anon, authenticated;
revoke all on function public.avisos_do_pacote(uuid) from public, anon, authenticated;
revoke all on function public.agenda_do_pacote(uuid[], text) from public, anon, authenticated;
revoke all on function public.refazer_avisos_de_pacote(uuid) from public, anon, authenticated;
revoke all on function public.tg_pacote_avisos() from public, anon, authenticated;
revoke all on function public.tg_pacote_cliente_avisos() from public, anon, authenticated;
revoke all on function public.tg_salao_avisos_de_pacote() from public, anon, authenticated;
revoke all on function public.definir_mensagens_do_pacote(boolean) from public, anon;
grant execute on function public.definir_mensagens_do_pacote(boolean) to authenticated;

create table if not exists public.adicionais (
  codigo     text primary key,
  nome       text not null,
  descricao  text not null default '',
  preco_mes  numeric(10,2) not null check (preco_mes > 0),
  recurso    text not null,
  planos     text[] not null default '{}',
  recursos   jsonb not null default '{}'::jsonb,
  ativo      boolean not null default true,
  ordem      smallint not null default 0
);
insert into public.adicionais (codigo, nome, descricao, preco_mes, recurso, planos, recursos, ativo, ordem)
values ('crediario', 'Crediário',
        'Venda parcelada no fiado, com as parcelas, o "a receber" e a cobrança no WhatsApp.',
        49.90, 'crediario', array['individual', 'duo', 'time', 'equipe', 'salao'],
        '{"mensagens_crediario": 200}'::jsonb, false, 1)
on conflict (codigo) do update
  set nome = excluded.nome, descricao = excluded.descricao, recurso = excluded.recurso;
insert into public.adicionais (codigo, nome, descricao, preco_mes, recurso, planos, recursos, ativo, ordem)
values ('crediario_500', 'Crediário 500',
        'O Crediário para a loja maior: as mesmas telas, com mais mensagens para as clientes.',
        79.90, 'crediario', array['individual', 'duo', 'time', 'equipe', 'salao'],
        '{"mensagens_crediario": 500}'::jsonb, false, 2),
       ('crediario_1000', 'Crediário 1.000',
        'O Crediário para quem vende muito no fiado: as mesmas telas, com mais mensagens para as clientes.',
        119.90, 'crediario', array['individual', 'duo', 'time', 'equipe', 'salao'],
        '{"mensagens_crediario": 1000}'::jsonb, false, 3)
on conflict (codigo) do update
  set nome = excluded.nome, descricao = excluded.descricao, recurso = excluded.recurso;
update public.planos set recursos = recursos || '{"crediario": true}'::jsonb
 where codigo = 'trial';
alter table public.adicionais enable row level security;
drop policy if exists adicionais_ler on public.adicionais;
create policy adicionais_ler on public.adicionais for select to authenticated using (true);
revoke all on public.adicionais from anon, authenticated;
grant select on public.adicionais to authenticated;
create table if not exists public.salao_adicionais (
  salao_id       uuid not null references public.saloes(id) on delete cascade,
  adicional      text not null references public.adicionais(codigo),
  status         text not null check (status in ('ativo', 'aguardando', 'cancelado')),
  desde          timestamptz not null default now(),
  ativo_desde    timestamptz,
  cancelado_em   timestamptz,
  vale_ate       date,
  cortesia       boolean not null default false,
  preco_especial numeric(10,2) check (preco_especial is null or preco_especial >= 0),
  ja_teve        boolean not null default false,
  atualizado_em  timestamptz not null default now(),
  primary key (salao_id, adicional)
);
alter table public.salao_adicionais enable row level security;
drop policy if exists salao_adicionais_ler on public.salao_adicionais;
create policy salao_adicionais_ler on public.salao_adicionais
  for select to authenticated using (public.e_gestor(salao_id) or public.is_super());
revoke all on public.salao_adicionais from anon, authenticated;
grant select on public.salao_adicionais to authenticated;
create or replace function public.adicional_ativo(p_salao uuid, p_adicional text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.salao_adicionais sa
      join public.adicionais ad on ad.codigo = sa.adicional
     where sa.salao_id = p_salao and sa.adicional = p_adicional
       and ((sa.cortesia and sa.status = 'ativo')
            or (public.plano_efetivo(p_salao) = any(ad.planos)
                and (sa.status = 'ativo'
                     or (sa.status = 'cancelado' and sa.vale_ate >= current_date)))))
$$;
create or replace function public.recurso_bool(p_salao uuid, p_chave text)
returns boolean language sql stable security definer set search_path = public as $$
  select (coalesce((select (pl.recursos ->> p_chave)::boolean
                      from public.planos pl where pl.codigo = public.plano_efetivo(p_salao)), false)
          and (not exists (select 1 from public.adicionais ad where ad.recurso = p_chave)
               or exists (select 1 from public.adicionais ad where ad.recurso = p_chave and ad.ativo)))
      or exists (select 1 from public.adicionais ad
                  where ad.recurso = p_chave and public.adicional_ativo(p_salao, ad.codigo))
$$;
create or replace function public.exigir_recurso(p_salao uuid, p_chave text, p_nome text)
returns void language plpgsql stable set search_path = public as $$
declare v_nome text; v_minimo text;
begin
  if coalesce(public.recurso_bool(p_salao, p_chave), false) then return; end if;
  begin
    select ad.nome,
           (select pl.nome from public.planos pl where pl.codigo = any(ad.planos)
             order by pl.preco_mes, pl.ordem limit 1)
      into v_nome, v_minimo
      from public.adicionais ad where ad.recurso = p_chave order by ad.ordem limit 1;
  exception when insufficient_privilege then v_nome := null;
  end;
  if v_nome is not null then
    raise exception '% faz parte do módulo adicional %, a partir do plano %. Contrate em Meu plano.',
      p_nome, v_nome, coalesce(v_minimo, 'Essencial')
      using errcode = 'check_violation';
  end if;
  raise exception '% está disponível a partir do plano Básico.', p_nome
    using errcode = 'check_violation';
end $$;
create or replace function public.itens_da_mensalidade(p_salao uuid, p_plano text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_array(jsonb_build_object('tipo', 'plano', 'codigo', p_plano,
           'nome', (select pl.nome from public.planos pl where pl.codigo = p_plano),
           'valor', public.preco_do_plano(p_salao, p_plano)))
      || coalesce((select jsonb_agg(jsonb_build_object('tipo', 'adicional', 'codigo', ad.codigo,
                     'nome', ad.nome, 'valor', coalesce(sa.preco_especial, ad.preco_mes))
                     order by ad.ordem)
                     from public.salao_adicionais sa join public.adicionais ad on ad.codigo = sa.adicional
                    where sa.salao_id = p_salao and sa.status in ('ativo', 'aguardando')
                      and not sa.cortesia and p_plano = any(ad.planos)
                      and coalesce(sa.preco_especial, ad.preco_mes) > 0), '[]'::jsonb)
$$;
create or replace function public.soma_dos_itens(p_itens jsonb)
returns numeric language sql immutable set search_path = public as $$
  select case when exists (select 1 from jsonb_array_elements(p_itens) x
                            where x->>'tipo' = 'plano' and x->'valor' = 'null'::jsonb)
              then null
              else (select coalesce(sum((x->>'valor')::numeric), 0)::numeric(10,2)
                      from jsonb_array_elements(p_itens) x) end
$$;
create or replace function public.valor_da_mensalidade(p_salao uuid, p_plano text)
returns numeric language sql stable security definer set search_path = public as $$
  select public.soma_dos_itens(public.itens_da_mensalidade(p_salao, p_plano))
$$;
create or replace function public.itens_que_batem(p_salao uuid, p_plano text, p_valor numeric)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_agora jsonb; v_so jsonb; v_todos jsonb;
begin
  v_agora := public.itens_da_mensalidade(p_salao, p_plano);
  if public.soma_dos_itens(v_agora) = p_valor then return v_agora; end if;
  v_so := jsonb_build_array(v_agora->0);
  if public.soma_dos_itens(v_so) = p_valor then return v_so; end if;
  v_todos := v_so || coalesce((select jsonb_agg(jsonb_build_object('tipo', 'adicional',
                 'codigo', ad.codigo, 'nome', ad.nome, 'valor', coalesce(sa.preco_especial, ad.preco_mes))
                 order by ad.ordem)
                 from public.salao_adicionais sa join public.adicionais ad on ad.codigo = sa.adicional
                where sa.salao_id = p_salao and not sa.cortesia and p_plano = any(ad.planos)
                  and coalesce(sa.preco_especial, ad.preco_mes) > 0), '[]'::jsonb);
  if public.soma_dos_itens(v_todos) = p_valor then return v_todos; end if;
  return v_agora;
end $$;
create or replace function public.adicionais_pagos(p_salao uuid, p_plano text, p_itens jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.salao_adicionais sa
     set status = 'ativo', vale_ate = null, cancelado_em = null,
         ativo_desde = case when sa.status = 'ativo' then sa.ativo_desde else now() end,
         atualizado_em = now()
   where sa.salao_id = p_salao
     and sa.adicional in (select x->>'codigo' from jsonb_array_elements(coalesce(p_itens, '[]'::jsonb)) x
                           where x->>'tipo' = 'adicional');
  update public.salao_adicionais sa
     set status = 'cancelado', vale_ate = current_date, cancelado_em = now(),
         ja_teve = true, atualizado_em = now()
    from public.adicionais ad
   where ad.codigo = sa.adicional and sa.salao_id = p_salao
     and sa.status = 'ativo' and not sa.cortesia and not (p_plano = any(ad.planos));
end $$;
create or replace function public.assinaturas_a_vencer(p_dias int default 5)
returns table (salao_id uuid, salao text, whatsapp text, plano text,
               valor numeric, vence_em date)
language sql security definer set search_path = public as $$
  select a.salao_id, s.nome, s.whatsapp, a.plano,
         public.valor_da_mensalidade(a.salao_id, a.plano), a.vence_em
    from public.assinaturas a
    join public.saloes s  on s.id = a.salao_id
    join public.planos pl on pl.codigo = a.plano
   where a.status = 'ativa'
     and a.vence_em is not null
     and a.vence_em <= current_date + p_dias
     and pl.preco_mes > 0
     and a.mp_preapproval is null
     and not exists (
       select 1 from public.cobrancas c
        where c.salao_id = a.salao_id and c.status = 'pendente'
          and c.metodo <> 'cartao'
          and c.vence_em > now())
   order by a.vence_em;
$$;
create or replace function public.conta_do_adicional(
  p_salao uuid, p_adicional text, p_acao text, p_quem uuid, p_preco numeric default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  ad public.adicionais%rowtype; r public.salao_adicionais%rowtype; a public.assinaturas%rowtype;
  v_super boolean; v_em_dia boolean; v_trial boolean; v_aceita boolean;
  n jsonb; v_efeito text; v_antes numeric; v_depois numeric; v_contrib_r numeric; v_contrib_n numeric;
  v_irmao record; v_contrib_i numeric := 0; v_troca text; v_troca_nome text;
begin
  if p_quem is null then
    raise exception 'Pedido sem responsável.' using errcode = 'check_violation';
  end if;
  v_super := coalesce((select pf.super_admin from public.perfis pf where pf.id = p_quem), false);
  if p_acao in ('contratar', 'cancelar') then
    if not v_super and not exists (
         select 1 from public.vinculos v
          where v.perfil_id = p_quem and v.salao_id = p_salao
            and v.status = 'ativo' and v.papel in ('dono', 'admin')) then
      raise exception 'Só o proprietário ou um administrador contrata módulos.'
        using errcode = 'insufficient_privilege';
    end if;
  elsif p_acao in ('cortesia', 'sem_cortesia', 'preco') then
    if not v_super then
      raise exception 'Só a plataforma dá cortesia ou preço especial.'
        using errcode = 'insufficient_privilege';
    end if;
  else
    raise exception 'Ação desconhecida.' using errcode = 'check_violation';
  end if;
  select * into ad from public.adicionais where codigo = p_adicional;
  if ad.codigo is null then
    raise exception 'Módulo não encontrado.' using errcode = 'check_violation';
  end if;
  select * into a from public.assinaturas where salao_id = p_salao;
  if a.salao_id is null then
    raise exception 'Este restaurante não tem assinatura.' using errcode = 'check_violation';
  end if;
  select * into r from public.salao_adicionais where salao_id = p_salao and adicional = p_adicional;
  v_em_dia := a.status = 'ativa' and (a.vence_em is null or a.vence_em >= current_date);
  v_trial  := public.plano_efetivo(p_salao) = 'trial';
  v_aceita := a.plano = any(ad.planos);
  n := jsonb_build_object('status', r.status, 'cortesia', coalesce(r.cortesia, false),
         'preco_especial', r.preco_especial, 'vale_ate', r.vale_ate, 'ja_teve', coalesce(r.ja_teve, false));
  if p_acao = 'contratar' then
    select sa.adicional, sa.status, sa.cortesia, sa.preco_especial, ad2.nome,
           ad2.preco_mes as preco_cat, a.plano = any(ad2.planos) as aceita
      into v_irmao
      from public.salao_adicionais sa join public.adicionais ad2 on ad2.codigo = sa.adicional
     where sa.salao_id = p_salao and ad2.recurso = ad.recurso and sa.adicional <> ad.codigo
       and sa.status in ('ativo', 'aguardando')
     order by ad2.ordem limit 1;
  end if;
  if p_acao = 'contratar' then
    if not ad.ativo then
      raise exception 'Este módulo não está à venda.' using errcode = 'check_violation';
    end if;
    if r.status in ('ativo', 'aguardando') then
      v_efeito := 'ja_contratado';
    elsif v_irmao.adicional is not null then
      if not v_em_dia and not v_trial then
        raise exception 'Regularize a mensalidade primeiro: com ela em dia, a troca é feita na hora.'
          using errcode = 'check_violation';
      end if;
      n := n || jsonb_build_object('status', v_irmao.status, 'vale_ate', null, 'cortesia', false);
      v_efeito := 'trocou';
      v_troca := v_irmao.adicional; v_troca_nome := v_irmao.nome;
      v_contrib_i := case when not coalesce(v_irmao.cortesia, false) and v_irmao.aceita
                          then greatest(coalesce(v_irmao.preco_especial, v_irmao.preco_cat), 0) else 0 end;
    elsif r.status = 'cancelado' and r.vale_ate >= current_date and v_em_dia and v_aceita then
      n := n || jsonb_build_object('status', 'ativo', 'vale_ate', null);
      v_efeito := 'voltou';
    elsif not v_em_dia and not v_trial then
      raise exception 'Regularize a mensalidade primeiro: com ela em dia, o módulo é liberado na hora.'
        using errcode = 'check_violation';
    elsif v_em_dia and v_aceita and not coalesce(r.ja_teve, false) then
      n := n || jsonb_build_object('status', 'ativo', 'vale_ate', null);
      v_efeito := 'liberado';
    elsif v_em_dia and v_aceita then
      n := n || jsonb_build_object('status', 'aguardando', 'vale_ate', null);
      v_efeito := 'aguarda_pagamento';
    else
      n := n || jsonb_build_object('status', 'aguardando', 'vale_ate', null);
      v_efeito := 'aguarda_plano';
    end if;
  elsif p_acao = 'cancelar' then
    if r.status is null or r.status = 'cancelado' then
      v_efeito := 'ja_cancelado';
    elsif r.status = 'aguardando' then
      n := n || jsonb_build_object('status', 'cancelado', 'vale_ate', null);
      v_efeito := 'desistiu';
    else
      n := n || jsonb_build_object('status', 'cancelado', 'ja_teve', true,
             'vale_ate', greatest(coalesce(a.vence_em, current_date), current_date));
      v_efeito := 'cancelado';
    end if;
  elsif p_acao = 'cortesia' then
    n := n || jsonb_build_object('status', 'ativo', 'cortesia', true, 'vale_ate', null);
    v_efeito := 'cortesia';
  elsif p_acao = 'sem_cortesia' then
    if not coalesce(r.cortesia, false) then
      v_efeito := 'sem_mudanca';
    elsif v_em_dia and v_aceita then
      n := n || jsonb_build_object('cortesia', false);
      v_efeito := 'cobrado';
    else
      n := n || jsonb_build_object('cortesia', false, 'status', 'cancelado', 'vale_ate', current_date);
      v_efeito := 'encerrado';
    end if;
  else
    if p_preco is not null and p_preco < 0 then
      raise exception 'Preço não pode ser negativo.' using errcode = 'check_violation';
    end if;
    n := n || jsonb_build_object('preco_especial', round(p_preco, 2),
                                 'status', coalesce(r.status, 'cancelado'));
    v_efeito := 'preco';
  end if;
  v_contrib_r := case when r.status in ('ativo', 'aguardando') and not coalesce(r.cortesia, false) and v_aceita
                      then greatest(coalesce(r.preco_especial, ad.preco_mes), 0) else 0 end;
  v_contrib_n := case when n->>'status' in ('ativo', 'aguardando') and not (n->>'cortesia')::boolean and v_aceita
                      then greatest(coalesce((n->>'preco_especial')::numeric, ad.preco_mes), 0) else 0 end;
  v_antes := coalesce(public.valor_da_mensalidade(p_salao, a.plano), 0);
  v_depois := v_antes - v_contrib_r - v_contrib_i + v_contrib_n;
  return jsonb_build_object(
    'efeito', v_efeito,
    'mudou', v_efeito not in ('ja_contratado', 'ja_cancelado', 'sem_mudanca'),
    'novo', n,
    'antes', v_antes, 'depois', v_depois,
    'proxima', a.vence_em, 'plano', a.plano,
    'preapproval', a.mp_preapproval,
    'nome', ad.nome, 'preco', coalesce(r.preco_especial, ad.preco_mes),
    'troca', v_troca, 'trocaNome', v_troca_nome);
end $$;
create or replace function public.preparar_adicional(
  p_salao uuid, p_adicional text, p_acao text, p_quem uuid, p_preco numeric default null)
returns jsonb language sql stable security definer set search_path = public as $$
  select public.conta_do_adicional(p_salao, p_adicional, p_acao, p_quem, p_preco) - 'novo'
$$;
create or replace function public.simular_adicional(p_salao uuid, p_adicional text, p_acao text)
returns jsonb language sql stable security definer set search_path = public as $$
  select (public.conta_do_adicional(p_salao, p_adicional, p_acao, auth.uid()) - 'novo' - 'preapproval')
         || jsonb_build_object('cartao', exists (select 1 from public.assinaturas a
                                                  where a.salao_id = p_salao and a.mp_preapproval is not null))
$$;
create or replace function public.aplicar_adicional(
  p_salao uuid, p_adicional text, p_acao text, p_quem uuid,
  p_preco numeric default null, p_esperado numeric default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c jsonb; n jsonb;
begin
  perform 1 from public.assinaturas where salao_id = p_salao for update;
  c := public.conta_do_adicional(p_salao, p_adicional, p_acao, p_quem, p_preco);
  if p_esperado is not null and (c->>'depois')::numeric is distinct from p_esperado then
    raise exception 'A mensalidade mudou enquanto você confirmava. Abra Meu plano de novo.'
      using errcode = 'check_violation';
  end if;
  if not (c->>'mudou')::boolean then
    return jsonb_build_object('ok', true, 'efeito', c->>'efeito', 'mensalidade', (c->>'antes')::numeric);
  end if;
  n := c->'novo';
  insert into public.salao_adicionais as sa
    (salao_id, adicional, status, cortesia, preco_especial, vale_ate, ja_teve,
     desde, ativo_desde, cancelado_em, atualizado_em)
  values (p_salao, p_adicional, n->>'status', (n->>'cortesia')::boolean,
          (n->>'preco_especial')::numeric, (n->>'vale_ate')::date, (n->>'ja_teve')::boolean,
          now(), case when n->>'status' = 'ativo' then now() end,
          case when n->>'status' = 'cancelado' then now() end, now())
  on conflict (salao_id, adicional) do update
    set status         = excluded.status,
        cortesia       = excluded.cortesia,
        preco_especial = excluded.preco_especial,
        vale_ate       = excluded.vale_ate,
        ja_teve        = excluded.ja_teve,
        desde          = case when p_acao = 'contratar' then now() else sa.desde end,
        ativo_desde    = case when excluded.status = 'ativo' and sa.status <> 'ativo' then now()
                              when excluded.status = 'ativo' then sa.ativo_desde end,
        cancelado_em   = case when excluded.status = 'cancelado' and sa.status <> 'cancelado' then now()
                              when excluded.status = 'cancelado' then sa.cancelado_em end,
        atualizado_em  = now();
  if c->>'efeito' = 'trocou' and c->>'troca' is not null then
    update public.salao_adicionais
       set status = 'cancelado', vale_ate = null, cancelado_em = now(),
           ja_teve = true, atualizado_em = now()
     where salao_id = p_salao and adicional = c->>'troca';
  end if;
  if (c->>'antes')::numeric is distinct from (c->>'depois')::numeric then
    update public.cobrancas set status = 'cancelada'
     where salao_id = p_salao and status = 'pendente' and metodo <> 'cartao';
  end if;
  return jsonb_build_object('ok', true, 'efeito', c->>'efeito',
    'status', n->>'status', 'valeAte', n->>'vale_ate',
    'mensalidade', (c->>'depois')::numeric, 'proxima', c->>'proxima');
end $$;
create or replace function public.meus_adicionais(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a public.assinaturas%rowtype; v_ativos jsonb; v_recursos jsonb;
begin
  if not public.e_equipe(p_salao) and not public.is_super() then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  select coalesce(jsonb_agg(ad.codigo order by ad.ordem), '[]'::jsonb)
    into v_ativos
    from public.adicionais ad where public.adicional_ativo(p_salao, ad.codigo);
  select coalesce(jsonb_agg(distinct ad.recurso), '[]'::jsonb)
    into v_recursos
    from public.adicionais ad where public.recurso_bool(p_salao, ad.recurso);
  if not public.e_gestor(p_salao) and not public.is_super() then
    return jsonb_build_object('ativos', v_ativos, 'recursos', v_recursos);
  end if;
  select * into a from public.assinaturas where salao_id = p_salao;
  return jsonb_build_object(
    'ativos', v_ativos, 'recursos', v_recursos,
    'plano', a.plano,
    'emDia', a.status = 'ativa' and (a.vence_em is null or a.vence_em >= current_date),
    'teste', public.plano_efetivo(p_salao) = 'trial',
    'proxima', a.vence_em,
    'cartao', a.mp_preapproval is not null,
    'mensalidade', public.valor_da_mensalidade(p_salao, a.plano),
    'itens', public.itens_da_mensalidade(p_salao, a.plano),
    'catalogo', coalesce((
      select jsonb_agg(jsonb_build_object(
               'codigo', ad.codigo, 'nome', ad.nome, 'descricao', ad.descricao,
               'recurso', ad.recurso,
               'mensagens', nullif(ad.recursos->>'mensagens_crediario', '')::int,
               'preco', coalesce(sa.preco_especial, ad.preco_mes), 'precoNormal', ad.preco_mes,
               'planos', to_jsonb(ad.planos),
               'planoMinimo', (select pl.nome from public.planos pl where pl.codigo = any(ad.planos)
                                order by pl.preco_mes, pl.ordem limit 1),
               'aceitaMeuPlano', a.plano = any(ad.planos),
               'status', sa.status, 'ativo', public.adicional_ativo(p_salao, ad.codigo),
               'valeAte', sa.vale_ate, 'cortesia', coalesce(sa.cortesia, false),
               'jaTeve', coalesce(sa.ja_teve, false))
             order by ad.ordem)
        from public.adicionais ad
        left join public.salao_adicionais sa on sa.salao_id = p_salao and sa.adicional = ad.codigo
       where ad.ativo or sa.status is not null), '[]'::jsonb));
end $$;
create or replace function public.adicionais_da_plataforma()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê os adicionais de todos.' using errcode = 'insufficient_privilege';
  end if;
  return jsonb_build_object(
    'catalogo', coalesce((select jsonb_agg(jsonb_build_object('codigo', codigo, 'nome', nome,
                  'preco', preco_mes, 'ativo', ativo) order by ordem) from public.adicionais), '[]'::jsonb),
    'saloes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'salaoId', sa.salao_id, 'salao', s.nome, 'adicional', sa.adicional, 'nome', ad.nome,
               'status', sa.status, 'ativo', public.adicional_ativo(sa.salao_id, sa.adicional),
               'cortesia', sa.cortesia, 'preco', coalesce(sa.preco_especial, ad.preco_mes),
               'precoEspecial', sa.preco_especial, 'valeAte', sa.vale_ate, 'desde', sa.desde)
             order by s.nome)
        from public.salao_adicionais sa
        join public.saloes s on s.id = sa.salao_id
        join public.adicionais ad on ad.codigo = sa.adicional), '[]'::jsonb),
    'receitaMes', coalesce((
      select sum(coalesce(sa.preco_especial, ad.preco_mes))
        from public.salao_adicionais sa join public.adicionais ad on ad.codigo = sa.adicional
       where sa.status = 'ativo' and not sa.cortesia
         and public.adicional_ativo(sa.salao_id, sa.adicional)), 0));
end $$;
revoke all on function public.adicional_ativo(uuid, text) from public, anon, authenticated;
revoke all on function public.itens_da_mensalidade(uuid, text) from public, anon, authenticated;
revoke all on function public.valor_da_mensalidade(uuid, text) from public, anon, authenticated;
revoke all on function public.itens_que_batem(uuid, text, numeric) from public, anon, authenticated;
revoke all on function public.adicionais_pagos(uuid, text, jsonb) from public, anon, authenticated;
revoke all on function public.conta_do_adicional(uuid, text, text, uuid, numeric) from public, anon, authenticated;
revoke all on function public.assinaturas_a_vencer(int) from public, anon, authenticated;
revoke all on function public.preparar_adicional(uuid, text, text, uuid, numeric) from public, anon, authenticated;
revoke all on function public.aplicar_adicional(uuid, text, text, uuid, numeric, numeric) from public, anon, authenticated;
grant execute on function public.preparar_adicional(uuid, text, text, uuid, numeric) to service_role;
grant execute on function public.aplicar_adicional(uuid, text, text, uuid, numeric, numeric) to service_role;
revoke all on function public.simular_adicional(uuid, text, text) from public, anon;
revoke all on function public.meus_adicionais(uuid) from public, anon;
revoke all on function public.adicionais_da_plataforma() from public, anon;
grant execute on function public.simular_adicional(uuid, text, text) to authenticated;
grant execute on function public.meus_adicionais(uuid) to authenticated;
grant execute on function public.adicionais_da_plataforma() to authenticated;

create table if not exists public.crediarios (
  id             uuid primary key default gen_random_uuid(),
  salao_id       uuid not null references public.saloes(id) on delete cascade,
  cliente_id     uuid not null references public.clientes(id),
  comanda_id     uuid not null references public.comandas(id),
  pagamento_id   uuid references public.pagamentos(id) on delete set null,
  valor          numeric(10,2) not null check (valor > 0),
  parcelas       smallint not null check (parcelas between 1 and 12),
  criado_em      timestamptz not null default now(),
  criado_por     uuid references public.perfis(id) on delete set null,
  desfeito_em    timestamptz,
  desfeito_por   uuid references public.perfis(id) on delete set null
);
create unique index if not exists ux_crediario_comanda
  on public.crediarios(comanda_id) where desfeito_em is null;
create index if not exists ix_crediario_cliente on public.crediarios(cliente_id);
create table if not exists public.crediario_parcelas (
  id            uuid primary key default gen_random_uuid(),
  crediario_id  uuid not null references public.crediarios(id) on delete cascade,
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  numero        smallint not null check (numero >= 1),
  valor         numeric(10,2) not null check (valor > 0),
  vence_em      date not null,
  unique (crediario_id, numero)
);
create index if not exists ix_parcela_salao_vence on public.crediario_parcelas(salao_id, vence_em);
create table if not exists public.crediario_recebimentos (
  id            uuid primary key default gen_random_uuid(),
  parcela_id    uuid not null references public.crediario_parcelas(id) on delete cascade,
  crediario_id  uuid not null references public.crediarios(id) on delete cascade,
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  valor         numeric(10,2) not null check (valor > 0),
  forma         text not null check (forma in ('pix', 'dinheiro', 'debito', 'credito', 'transferencia')),
  caixa_id      uuid references public.caixas(id) on delete set null,
  recebido_em   timestamptz not null default now(),
  recebido_por  uuid references public.perfis(id) on delete set null,
  desfeito_em   timestamptz,
  desfeito_por  uuid references public.perfis(id) on delete set null
);
create index if not exists ix_receb_parcela on public.crediario_recebimentos(parcela_id);
create index if not exists ix_receb_salao on public.crediario_recebimentos(salao_id, recebido_em);
create index if not exists ix_receb_caixa on public.crediario_recebimentos(caixa_id);
alter table public.crediarios enable row level security;
alter table public.crediario_parcelas enable row level security;
alter table public.crediario_recebimentos enable row level security;
drop policy if exists crediarios_ler on public.crediarios;
create policy crediarios_ler on public.crediarios for select to authenticated
  using (public.ve_agenda_toda(salao_id));
drop policy if exists crediario_parcelas_ler on public.crediario_parcelas;
create policy crediario_parcelas_ler on public.crediario_parcelas for select to authenticated
  using (public.ve_agenda_toda(salao_id));
drop policy if exists crediario_receb_ler on public.crediario_recebimentos;
create policy crediario_receb_ler on public.crediario_recebimentos for select to authenticated
  using (public.ve_agenda_toda(salao_id));
revoke all on public.crediarios, public.crediario_parcelas, public.crediario_recebimentos
  from anon, authenticated;
grant select on public.crediarios, public.crediario_parcelas, public.crediario_recebimentos
  to authenticated;
create or replace function public.cpf_valido(p_cpf text)
returns boolean language plpgsql immutable set search_path = public as $$
declare d text := public.so_digitos(p_cpf); s int; r int; i int;
begin
  if d is null or d !~ '^[0-9]{11}$' or d ~ '^(.)\1{10}$' then return false; end if;
  s := 0;
  for i in 1..9 loop s := s + substr(d, i, 1)::int * (11 - i); end loop;
  r := (s * 10) % 11; if r = 10 then r := 0; end if;
  if r <> substr(d, 10, 1)::int then return false; end if;
  s := 0;
  for i in 1..10 loop s := s + substr(d, i, 1)::int * (12 - i); end loop;
  r := (s * 10) % 11; if r = 10 then r := 0; end if;
  return r = substr(d, 11, 1)::int;
end $$;
create or replace function public.tg_pagamento_crediario()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if new.forma = 'crediario' and not exists (
         select 1 from public.crediarios cr
          where cr.comanda_id = new.comanda_id and cr.desfeito_em is null
            and cr.pagamento_id is null and cr.valor = new.valor) then
      raise exception 'Venda no crediário é pelo botão "Vender no crediário" da comanda.'
        using errcode = 'check_violation';
    end if;
    return new;
  end if;
  if tg_op = 'UPDATE' then
    if (old.forma = 'crediario' or new.forma = 'crediario')
       and (new.forma is distinct from old.forma or new.valor is distinct from old.valor
            or new.comanda_id is distinct from old.comanda_id) then
      raise exception 'O pagamento do crediário não se edita: desfaça a venda no crediário.'
        using errcode = 'check_violation';
    end if;
    return new;
  end if;
  if old.forma = 'crediario' and exists (
       select 1 from public.crediarios cr
        where cr.pagamento_id = old.id and cr.desfeito_em is null) then
    raise exception 'O pagamento do crediário não se apaga: desfaça a venda no crediário.'
      using errcode = 'check_violation';
  end if;
  return old;
end $$;
drop trigger if exists tg_pagamento_crediario on public.pagamentos;
create trigger tg_pagamento_crediario
  before insert or update or delete on public.pagamentos
  for each row execute function public.tg_pagamento_crediario();
create or replace function public.tg_comanda_crediario()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.status = 'fechada' and new.status <> 'fechada' and exists (
       select 1 from public.crediarios cr
        where cr.comanda_id = new.id and cr.desfeito_em is null) then
    raise exception 'Esta comanda foi vendida no crediário. Para corrigir, desfaça a venda no crediário (no detalhe da comanda).'
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
drop trigger if exists tg_comanda_crediario on public.comandas;
create trigger tg_comanda_crediario
  before update of status on public.comandas
  for each row execute function public.tg_comanda_crediario();
create or replace function public.vender_no_crediario(
  p_comanda uuid, p_parcelas int, p_primeiro date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c public.comandas%rowtype; t record; cli record; v_cr uuid; v_base numeric; v_resto numeric;
  v_hoje date; i int; v_pg uuid; v_lista jsonb := '[]'::jsonb; v_val numeric; v_venc date;
begin
  select * into c from public.comandas where id = p_comanda for update;
  if c.id is null then
    raise exception 'Comanda não encontrada.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(c.salao_id) then
    raise exception 'Só o balcão e a gestão vendem no crediário.' using errcode = 'insufficient_privilege';
  end if;
  perform public.exigir_recurso(c.salao_id, 'crediario', 'Vender no crediário');
  if c.status <> 'aberta' then
    raise exception 'Esta comanda não está aberta.' using errcode = 'check_violation';
  end if;
  if c.cliente_id is null then
    raise exception 'Escolha a cliente da comanda: o crediário é no nome dela.' using errcode = 'check_violation';
  end if;
  select cl.nome, cl.telefone, cl.cpf into cli from public.clientes cl where cl.id = c.cliente_id;
  if coalesce(btrim(cli.nome), '') !~ '\S+\s+\S+' then
    raise exception 'Para vender no crediário, a ficha da cliente precisa do nome completo.'
      using errcode = 'check_violation';
  end if;
  if length(coalesce(public.so_digitos(cli.telefone), '')) < 10 then
    raise exception 'Para vender no crediário, a ficha da cliente precisa do WhatsApp.'
      using errcode = 'check_violation';
  end if;
  if not public.cpf_valido(cli.cpf) then
    raise exception 'Para vender no crediário, a ficha da cliente precisa de um CPF válido.'
      using errcode = 'check_violation';
  end if;
  if p_parcelas is null or p_parcelas < 1 or p_parcelas > 12 then
    raise exception 'Escolha de 1 a 12 parcelas.' using errcode = 'check_violation';
  end if;
  v_hoje := public.hoje_no_salao(c.salao_id);
  if p_primeiro is null or p_primeiro < v_hoje or p_primeiro > v_hoje + 120 then
    raise exception 'O primeiro vencimento vai de hoje até daqui a 4 meses.' using errcode = 'check_violation';
  end if;
  select * into t from public.comandas_totais where id = p_comanda;
  if coalesce(t.subtotal, 0) <= 0 then
    raise exception 'Comanda sem itens não pode ser vendida.' using errcode = 'check_violation';
  end if;
  if coalesce(t.falta, 0) <= 0 then
    raise exception 'Esta comanda já está paga.' using errcode = 'check_violation';
  end if;
  insert into public.crediarios (salao_id, cliente_id, comanda_id, valor, parcelas, criado_por)
       values (c.salao_id, c.cliente_id, c.id, round(t.falta, 2), p_parcelas, auth.uid())
    returning id into v_cr;
  v_base := trunc(round(t.falta, 2) / p_parcelas, 2);
  v_resto := round(t.falta, 2) - v_base * p_parcelas;
  for i in 1 .. p_parcelas loop
    v_val := v_base + case when i = 1 then v_resto else 0 end;
    v_venc := (p_primeiro + make_interval(months => i - 1))::date;
    insert into public.crediario_parcelas (crediario_id, salao_id, numero, valor, vence_em)
         values (v_cr, c.salao_id, i, v_val, v_venc);
    v_lista := v_lista || jsonb_build_object('numero', i, 'valor', v_val, 'venceEm', v_venc);
  end loop;
  insert into public.pagamentos (comanda_id, forma, valor)
       values (c.id, 'crediario', round(t.falta, 2))
    returning id into v_pg;
  update public.crediarios set pagamento_id = v_pg where id = v_cr;
  update public.comandas set status = 'fechada', fechada_em = now() where id = c.id;
  return jsonb_build_object('ok', true, 'crediario', v_cr, 'valor', round(t.falta, 2),
                            'parcelas', v_lista);
end $$;
create or replace function public.nova_venda_no_crediario(
  p_salao uuid, p_cliente uuid, p_itens jsonb, p_profissional uuid,
  p_desconto numeric, p_entrada numeric, p_forma_entrada text,
  p_parcelas int, p_primeiro date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_com uuid; x jsonb; v_qtd numeric; v_preco numeric; v_desc text; v_falta numeric;
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão vendem no crediário.' using errcode = 'insufficient_privilege';
  end if;
  perform public.exigir_recurso(p_salao, 'crediario', 'Vender no crediário');
  if not exists (select 1 from public.clientes c where c.id = p_cliente and c.salao_id = p_salao) then
    raise exception 'Escolha a cliente.' using errcode = 'check_violation';
  end if;
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Some pelo menos um item à venda.' using errcode = 'check_violation';
  end if;
  if p_profissional is not null and not exists (
       select 1 from public.profissionais pr where pr.id = p_profissional and pr.salao_id = p_salao) then
    raise exception 'Quem vendeu não é deste restaurante.' using errcode = 'check_violation';
  end if;
  insert into public.comandas (salao_id, cliente_id, status) values (p_salao, p_cliente, 'aberta')
    returning id into v_com;
  for x in select * from jsonb_array_elements(p_itens) loop
    v_qtd := coalesce(nullif(x->>'qtd', '')::numeric, 1);
    if v_qtd <= 0 or v_qtd > 999 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    v_desc := null;
    if x->>'tipo' = 'produto' then
      select pr.nome, pr.preco into v_desc, v_preco from public.produtos pr
       where pr.id = (x->>'id')::uuid and pr.salao_id = p_salao;
      if v_desc is null then
        raise exception 'Um dos produtos não é deste restaurante.' using errcode = 'check_violation';
      end if;
      insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit, profissional_id)
           values (v_com, 'produto', (x->>'id')::uuid, v_desc, v_qtd, v_preco, p_profissional);
    elsif x->>'tipo' = 'servico' then
      select sv.nome, sv.preco into v_desc, v_preco from public.servicos sv
       where sv.id = (x->>'id')::uuid and sv.salao_id = p_salao;
      if v_desc is null then
        raise exception 'Um dos serviços não é deste restaurante.' using errcode = 'check_violation';
      end if;
      insert into public.comanda_itens (comanda_id, tipo, servico_id, descricao, qtd, preco_unit, profissional_id)
           values (v_com, 'servico', (x->>'id')::uuid, v_desc, v_qtd, v_preco, p_profissional);
    else
      raise exception 'Item de tipo desconhecido.' using errcode = 'check_violation';
    end if;
  end loop;
  if coalesce(p_desconto, 0) < 0 then
    raise exception 'O desconto não pode ser negativo.' using errcode = 'check_violation';
  end if;
  if coalesce(p_desconto, 0) > 0 then
    update public.comandas set desconto = round(p_desconto, 2) where id = v_com;
  end if;
  if coalesce(p_entrada, 0) > 0 then
    if coalesce(p_forma_entrada, '') not in ('pix', 'dinheiro', 'debito', 'credito', 'transferencia') then
      raise exception 'Escolha como ela pagou a entrada.' using errcode = 'check_violation';
    end if;
    select t.total - round(p_entrada, 2) into v_falta from public.comandas_totais t where t.id = v_com;
    if v_falta <= 0 then
      raise exception 'A entrada cobre a venda inteira: não sobra nada para o crediário.'
        using errcode = 'check_violation';
    end if;
    insert into public.pagamentos (comanda_id, forma, valor) values (v_com, p_forma_entrada, round(p_entrada, 2));
  end if;
  return public.vender_no_crediario(v_com, p_parcelas, p_primeiro) || jsonb_build_object('comanda', v_com);
end $$;
create or replace function public.saldo_da_parcela(p_parcela uuid)
returns numeric language sql stable security definer set search_path = public as $$
  select p.valor - coalesce((select sum(r.valor) from public.crediario_recebimentos r
                              where r.parcela_id = p.id and r.desfeito_em is null), 0)
    from public.crediario_parcelas p where p.id = p_parcela
$$;
create or replace function public.receber_parcela(p_parcela uuid, p_valor numeric, p_forma text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p record; v_saldo numeric; v_caixa uuid; v_id uuid;
begin
  select pa.*, cr.desfeito_em as cr_desfeito into p
    from public.crediario_parcelas pa join public.crediarios cr on cr.id = pa.crediario_id
   where pa.id = p_parcela for update of pa;
  if p.id is null or p.cr_desfeito is not null then
    raise exception 'Parcela não encontrada.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(p.salao_id) then
    raise exception 'Só o balcão e a gestão registram recebimento.' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(p_forma, '') not in ('pix', 'dinheiro', 'debito', 'credito', 'transferencia') then
    raise exception 'Escolha como ela pagou: Pix, dinheiro, cartão ou transferência.'
      using errcode = 'check_violation';
  end if;
  v_saldo := public.saldo_da_parcela(p.id);
  if v_saldo <= 0 then
    raise exception 'Esta parcela já está paga.' using errcode = 'check_violation';
  end if;
  if p_valor is null or round(p_valor, 2) <= 0 then
    raise exception 'Diga quanto ela pagou.' using errcode = 'check_violation';
  end if;
  if round(p_valor, 2) > v_saldo then
    raise exception 'Esta parcela tem % em aberto.', public.reais(v_saldo) using errcode = 'check_violation';
  end if;
  select k.id into v_caixa from public.caixas k
   where k.salao_id = p.salao_id and k.fechado_em is null limit 1;
  insert into public.crediario_recebimentos
    (parcela_id, crediario_id, salao_id, valor, forma, caixa_id, recebido_por)
  values (p.id, p.crediario_id, p.salao_id, round(p_valor, 2), p_forma, v_caixa, auth.uid())
  returning id into v_id;
  return jsonb_build_object('ok', true, 'recebimento', v_id, 'saldo', v_saldo - round(p_valor, 2));
end $$;
create or replace function public.desfazer_recebimento_crediario(p_recebimento uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r record;
begin
  select * into r from public.crediario_recebimentos where id = p_recebimento for update;
  if r.id is null or r.desfeito_em is not null then
    raise exception 'Recebimento não encontrado.' using errcode = 'check_violation';
  end if;
  if not public.e_gestor(r.salao_id) then
    raise exception 'Só o proprietário ou um administrador desfaz um recebimento.'
      using errcode = 'insufficient_privilege';
  end if;
  update public.crediario_recebimentos set desfeito_em = now(), desfeito_por = auth.uid()
   where id = r.id;
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.desfazer_crediario(p_crediario uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare cr record; v_fuso text;
begin
  select x.*, c.fechada_em into cr from public.crediarios x
    join public.comandas c on c.id = x.comanda_id
   where x.id = p_crediario for update of x;
  if cr.id is null or cr.desfeito_em is not null then
    raise exception 'Crediário não encontrado.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(cr.salao_id) then
    raise exception 'Só o balcão e a gestão desfazem a venda.' using errcode = 'insufficient_privilege';
  end if;
  select coalesce(fuso, 'America/Sao_Paulo') into v_fuso from public.saloes where id = cr.salao_id;
  if (cr.fechada_em at time zone v_fuso)::date <> public.hoje_no_salao(cr.salao_id)
     and not public.e_gestor(cr.salao_id) then
    raise exception 'Esta venda é de outro dia: só o proprietário ou um administrador desfaz.'
      using errcode = 'insufficient_privilege';
  end if;
  if exists (select 1 from public.crediario_recebimentos r
              where r.crediario_id = cr.id and r.desfeito_em is null) then
    raise exception 'Já há parcela recebida: desfaça os recebimentos antes.'
      using errcode = 'check_violation';
  end if;
  update public.crediarios set desfeito_em = now(), desfeito_por = auth.uid() where id = cr.id;
  update public.comandas set status = 'aberta', fechada_em = null where id = cr.comanda_id;
  delete from public.pagamentos where id = cr.pagamento_id;
  return jsonb_build_object('ok', true, 'comanda', cr.comanda_id);
end $$;
create or replace function public.fator_a_vista(p_comanda uuid)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(1 - (select cr.valor from public.crediarios cr
                        where cr.comanda_id = p_comanda and cr.desfeito_em is null)
                      / nullif((select t.total from public.comandas_totais t where t.id = p_comanda), 0), 1)
$$;
drop view if exists public.crediario_comissoes;
create or replace function public.crediario_comissoes(p_salao uuid, p_ini timestamptz, p_fim timestamptz)
returns table (profissional_id uuid, comissao numeric)
language sql stable security definer set search_path = public as $$
  select i.profissional_id,
         round(sum(i.comissao_valor) * r.valor / nullif(t.total, 0), 2)
    from public.crediario_recebimentos r
    join public.crediarios cr on cr.id = r.crediario_id
    join public.comandas_totais t on t.id = cr.comanda_id
    join public.comanda_itens_calculados i on i.comanda_id = cr.comanda_id
   where r.salao_id = p_salao and r.recebido_em >= p_ini and r.recebido_em < p_fim
     and r.desfeito_em is null and cr.desfeito_em is null
   group by r.id, i.profissional_id, r.valor, t.total
$$;
create or replace function public.crediario_no_periodo(p_salao uuid, p_ini timestamptz, p_fim timestamptz)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'vendido', coalesce((select round(sum(cr.valor), 2) from public.crediarios cr
                           join public.comandas c on c.id = cr.comanda_id
                          where cr.salao_id = p_salao and cr.desfeito_em is null
                            and c.fechada_em >= p_ini and c.fechada_em < p_fim), 0),
    'recebido', coalesce((select round(sum(r.valor), 2) from public.crediario_recebimentos r
                           join public.crediarios cr on cr.id = r.crediario_id
                          where r.salao_id = p_salao and r.desfeito_em is null and cr.desfeito_em is null
                            and r.recebido_em >= p_ini and r.recebido_em < p_fim), 0),
    'aReceber', coalesce((select round(sum(greatest(public.saldo_da_parcela(pa.id), 0)), 2)
                            from public.crediario_parcelas pa
                            join public.crediarios cr on cr.id = pa.crediario_id
                           where pa.salao_id = p_salao and cr.desfeito_em is null), 0),
    'atrasado', coalesce((select round(sum(greatest(public.saldo_da_parcela(pa.id), 0)), 2)
                            from public.crediario_parcelas pa
                            join public.crediarios cr on cr.id = pa.crediario_id
                           where pa.salao_id = p_salao and cr.desfeito_em is null
                             and pa.vence_em < public.hoje_no_salao(p_salao)), 0))
$$;
create or replace function public.crediario_painel(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_hoje date; v_fuso text; v_ini timestamptz;
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão veem o crediário.' using errcode = 'insufficient_privilege';
  end if;
  v_hoje := public.hoje_no_salao(p_salao);
  select coalesce(fuso, 'America/Sao_Paulo') into v_fuso from public.saloes where id = p_salao;
  v_ini := (date_trunc('month', v_hoje)::timestamp) at time zone v_fuso;
  return jsonb_build_object(
    'hoje', v_hoje,
    'resumo', public.crediario_no_periodo(p_salao, v_ini, now() + interval '1 day')
              || jsonb_build_object('venceHoje', coalesce((
                   select round(sum(greatest(public.saldo_da_parcela(pa.id), 0)), 2)
                     from public.crediario_parcelas pa join public.crediarios cr on cr.id = pa.crediario_id
                    where pa.salao_id = p_salao and cr.desfeito_em is null and pa.vence_em = v_hoje), 0)),
    'vendas', coalesce((
      select jsonb_agg(v order by v->>'proximo' nulls last, v->>'criadoEm' desc)
        from (select jsonb_build_object(
                'id', cr.id, 'comandaId', cr.comanda_id, 'numero', c.numero,
                'clienteId', cr.cliente_id, 'cliente', cl.nome, 'telefone', cl.telefone,
                'valor', cr.valor, 'criadoEm', cr.criado_em,
                'proximo', (select min(pa.vence_em) from public.crediario_parcelas pa
                             where pa.crediario_id = cr.id and public.saldo_da_parcela(pa.id) > 0),
                'parcelas', (select jsonb_agg(jsonb_build_object(
                               'id', pa.id, 'numero', pa.numero, 'valor', pa.valor, 'venceEm', pa.vence_em,
                               'saldo', public.saldo_da_parcela(pa.id),
                               'recebimentos', coalesce((select jsonb_agg(jsonb_build_object(
                                   'id', r.id, 'valor', r.valor, 'forma', r.forma, 'em', r.recebido_em)
                                   order by r.recebido_em)
                                  from public.crediario_recebimentos r
                                 where r.parcela_id = pa.id and r.desfeito_em is null), '[]'::jsonb))
                               order by pa.numero)
                               from public.crediario_parcelas pa where pa.crediario_id = cr.id)) as v
                from public.crediarios cr
                join public.comandas c on c.id = cr.comanda_id
                join public.clientes cl on cl.id = cr.cliente_id
               where cr.salao_id = p_salao and cr.desfeito_em is null
                 and (exists (select 1 from public.crediario_parcelas pa
                               where pa.crediario_id = cr.id and public.saldo_da_parcela(pa.id) > 0)
                      or exists (select 1 from public.crediario_recebimentos r
                                  where r.crediario_id = cr.id and r.desfeito_em is null
                                    and r.recebido_em > now() - interval '60 days'))) x), '[]'::jsonb));
end $$;
revoke all on function public.cpf_valido(text) from public, anon;
grant execute on function public.cpf_valido(text) to authenticated;
revoke all on function public.tg_pagamento_crediario() from public, anon, authenticated;
revoke all on function public.tg_comanda_crediario() from public, anon, authenticated;
revoke all on function public.saldo_da_parcela(uuid) from public, anon, authenticated;
revoke all on function public.fator_a_vista(uuid) from public, anon, authenticated;
revoke all on function public.crediario_comissoes(uuid, timestamptz, timestamptz) from public, anon, authenticated;
revoke all on function public.crediario_no_periodo(uuid, timestamptz, timestamptz) from public, anon, authenticated;
revoke all on function public.vender_no_crediario(uuid, int, date) from public, anon;
revoke all on function public.receber_parcela(uuid, numeric, text) from public, anon;
revoke all on function public.desfazer_recebimento_crediario(uuid) from public, anon;
revoke all on function public.desfazer_crediario(uuid) from public, anon;
revoke all on function public.crediario_painel(uuid) from public, anon;
grant execute on function public.vender_no_crediario(uuid, int, date) to authenticated;
revoke all on function public.nova_venda_no_crediario(uuid, uuid, jsonb, uuid, numeric, numeric, text, int, date) from public, anon;
grant execute on function public.nova_venda_no_crediario(uuid, uuid, jsonb, uuid, numeric, numeric, text, int, date) to authenticated;
grant execute on function public.receber_parcela(uuid, numeric, text) to authenticated;
grant execute on function public.desfazer_recebimento_crediario(uuid) to authenticated;
grant execute on function public.desfazer_crediario(uuid) to authenticated;
grant execute on function public.crediario_painel(uuid) to authenticated;

alter table public.clientes add column if not exists pelo_link boolean not null default false;
create or replace function public.cadastrar_minha_ficha(p_salao uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_perfil uuid := auth.uid(); v_nome text; v_tel text; v_email text; v_nasc date;
  v_ficha jsonb; v_cliente uuid; v_nacional text;
begin
  if v_perfil is null or p_salao is null then return null; end if;
  if not exists (select 1 from public.saloes s where s.id = p_salao and s.status = 'ativo') then
    return null;
  end if;
  v_ficha := public.ligar_minha_ficha(p_salao);
  if v_ficha->>'ficha' is not null then
    update public.clientes c
       set nascimento = coalesce(c.nascimento, nullif(v_ficha->>'nascimento', '')::date),
           email      = coalesce(c.email, nullif(btrim(coalesce(v_ficha->>'email', '')), ''))
     where c.id = (v_ficha->>'ficha')::uuid and (c.nascimento is null or c.email is null);
    return v_ficha || jsonb_build_object('criada', false);
  end if;
  select p.nome, p.telefone, p.email, p.nascimento into v_nome, v_tel, v_email, v_nasc
    from public.perfis p where p.id = v_perfil;
  v_nacional := public.telefone_nacional(v_tel);
  if coalesce(v_nacional, '') = '' or length(v_nacional) < 10 or coalesce(btrim(v_nome), '') = '' then
    return v_ficha || jsonb_build_object('criada', false, 'motivo', 'sem_telefone');
  end if;
  if exists (select 1 from public.clientes c
              where c.salao_id = p_salao
                and public.telefone_nacional(c.telefone) = v_nacional) then
    return v_ficha || jsonb_build_object('criada', false, 'motivo', 'telefone_de_outra_ficha');
  end if;
  begin
    insert into public.clientes (salao_id, perfil_id, nome, telefone, email, nascimento, pelo_link)
         values (p_salao, v_perfil, btrim(v_nome), v_nacional, v_email, v_nasc, true)
      returning id into v_cliente;
  exception when check_violation or unique_violation then
    return v_ficha || jsonb_build_object('criada', false, 'motivo', 'nao_coube');
  end;
  return v_ficha || jsonb_build_object('ficha', v_cliente, 'criada', true);
end $$;
revoke all on function public.cadastrar_minha_ficha(uuid) from public, anon;
grant execute on function public.cadastrar_minha_ficha(uuid) to authenticated;

create or replace function public.remarcar_pelo_salao(
  p_agendamento uuid, p_inicio timestamptz,
  p_profissional uuid default null, p_encaixe boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  a public.agendamentos%rowtype;
  v_prof uuid; v_fim timestamptz; v_fuso text; v_dia date;
  v_motivo text; v_encaixavel boolean := false; v_encaixe boolean := false;
  v_vence date; v_dias smallint[];
begin
  if auth.uid() is null then
    raise exception 'Entre de novo para remarcar.' using errcode = 'insufficient_privilege';
  end if;
  select * into a from public.agendamentos where id = p_agendamento for update;
  if a.id is null then
    raise exception 'Não achei este horário.' using errcode = 'check_violation';
  end if;
  v_prof := coalesce(p_profissional, a.profissional_id);
  if not public.ve_agenda_toda(a.salao_id) then
    if a.profissional_id is distinct from public.meu_profissional_id(a.salao_id)
       or v_prof is distinct from a.profissional_id then
      raise exception 'Só o balcão e a gestão remarcam o horário de outra pessoa.'
        using errcode = 'insufficient_privilege';
    end if;
  end if;
  if a.arquivado_em is not null or a.status not in ('pendente', 'confirmado') then
    raise exception 'Só dá para remarcar um horário pendente ou confirmado.'
      using errcode = 'check_violation';
  end if;
  if p_inicio is null or p_inicio <= now() then
    raise exception 'Escolha um horário que ainda vai acontecer.' using errcode = 'check_violation';
  end if;
  if not exists (select 1 from public.profissionais pr
                  where pr.id = v_prof and pr.salao_id = a.salao_id and pr.ativo) then
    raise exception 'Escolha quem vai atender.' using errcode = 'check_violation';
  end if;
  v_fim := p_inicio + (a.fim - a.inicio);
  select coalesce(s.fuso, 'America/Sao_Paulo') into v_fuso from public.saloes s where s.id = a.salao_id;
  v_dia := (p_inicio at time zone v_fuso)::date;
  if a.pacote_cliente_id is not null then
    select pc.vence_em, p.dias into v_vence, v_dias
      from public.pacote_clientes pc join public.pacotes p on p.id = pc.pacote_id
     where pc.id = a.pacote_cliente_id;
    if v_vence is not null and v_dia > v_vence then
      return jsonb_build_object('ok', false, 'encaixavel', false,
        'motivo', 'Passa da validade do pacote (vence em ' || to_char(v_vence, 'DD/MM') || ').');
    end if;
    if coalesce(cardinality(v_dias), 0) > 0
       and not (extract(dow from v_dia)::smallint = any(v_dias)) then
      return jsonb_build_object('ok', false, 'encaixavel', false,
        'motivo', 'O pacote vale só ' || public.dias_por_extenso(v_dias) || '.');
    end if;
  end if;
  v_motivo := public.porque_nao_cabe(v_prof, p_inicio, v_fim, a.id);
  if v_motivo is not null then
    v_encaixavel := v_motivo like 'Fora da jornada%'
      and public.ha_choque(v_prof, p_inicio, v_fim, a.id) is null
      and public.ha_bloqueio(v_prof, p_inicio, v_fim) is null;
    if not (v_encaixavel and coalesce(p_encaixe, false)) then
      return jsonb_build_object('ok', false, 'motivo', v_motivo, 'encaixavel', v_encaixavel);
    end if;
    v_encaixe := true;
  end if;
  begin
    update public.agendamentos
       set inicio = p_inicio, fim = v_fim, profissional_id = v_prof,
           encaixe = v_encaixe,
           encaixe_por = case when v_encaixe then auth.uid() end
     where id = a.id;
  exception when exclusion_violation then
    return jsonb_build_object('ok', false, 'encaixavel', false,
      'motivo', 'Alguém acabou de marcar nesse horário. Escolha outro.');
  end;
  if v_prof is distinct from a.profissional_id then
    update public.agendamento_servicos asv
       set comissao_pct = coalesce(sv.comissao_pct, pr.comissao_pct, 0)
      from public.servicos sv, public.profissionais pr
     where asv.agendamento_id = a.id and sv.id = asv.servico_id and pr.id = v_prof;
  end if;
  perform public.refazer_lembrete_cliente(a.id);
  if to_regprocedure('public.avisar_remarcado(uuid,timestamptz,uuid)') is not null then
    perform public.avisar_remarcado(a.id, a.inicio, a.profissional_id);
  end if;
  return jsonb_build_object('ok', true, 'encaixe', v_encaixe,
    'data', to_char(p_inicio at time zone v_fuso, 'DD/MM/YYYY'),
    'hora', to_char(p_inicio at time zone v_fuso, 'HH24:MI'));
end $$;
revoke all on function public.remarcar_pelo_salao(uuid, timestamptz, uuid, boolean) from public, anon;
grant execute on function public.remarcar_pelo_salao(uuid, timestamptz, uuid, boolean) to authenticated;
create or replace function public.trocar_quem_atende(p_agendamento uuid, p_profissional uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.agendamentos%rowtype; v_fuso text; v_nome text; v_encaixe boolean;
begin
  if auth.uid() is null then
    raise exception 'Entre de novo para trocar quem atendeu.' using errcode = 'insufficient_privilege';
  end if;
  select * into a from public.agendamentos where id = p_agendamento for update;
  if a.id is null then
    raise exception 'Não achei este horário.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(a.salao_id) then
    raise exception 'Só o balcão e a gestão trocam quem atendeu.' using errcode = 'insufficient_privilege';
  end if;
  if a.arquivado_em is not null or a.status not in ('pendente', 'confirmado', 'em_atendimento') then
    raise exception 'Só dá para trocar quem atendeu antes de concluir o horário.'
      using errcode = 'check_violation';
  end if;
  select coalesce(s.fuso, 'America/Sao_Paulo') into v_fuso from public.saloes s where s.id = a.salao_id;
  if (a.inicio at time zone v_fuso)::date > public.hoje_no_salao(a.salao_id) then
    raise exception 'Este horário é de outro dia: use Remarcar para escolher quem vai atender.'
      using errcode = 'check_violation';
  end if;
  select pr.nome into v_nome from public.profissionais pr
   where pr.id = p_profissional and pr.salao_id = a.salao_id and pr.ativo;
  if v_nome is null then
    raise exception 'Escolha quem atendeu.' using errcode = 'check_violation';
  end if;
  if p_profissional = a.profissional_id then
    return jsonb_build_object('ok', true, 'mudou', false, 'profissional', v_nome);
  end if;
  if public.ha_choque(p_profissional, a.inicio, a.fim, a.id) is not null then
    raise exception '% tem outro horário marcado nesse mesmo horário.', v_nome
      using errcode = 'check_violation';
  end if;
  v_encaixe := a.encaixe
    or not public.cabe_na_jornada(p_profissional, a.inicio, a.fim)
    or public.ha_bloqueio(p_profissional, a.inicio, a.fim) is not null;
  begin
    update public.agendamentos
       set profissional_id = p_profissional, encaixe = v_encaixe,
           encaixe_por = case when v_encaixe and not a.encaixe then auth.uid() else a.encaixe_por end
     where id = a.id;
  exception when exclusion_violation then
    raise exception '% tem outro horário marcado nesse mesmo horário.', v_nome
      using errcode = 'check_violation';
  end;
  update public.agendamento_servicos asv
     set comissao_pct = coalesce(sv.comissao_pct, pr.comissao_pct, 0)
    from public.servicos sv, public.profissionais pr
   where asv.agendamento_id = a.id and sv.id = asv.servico_id and pr.id = p_profissional;
  perform public.refazer_lembrete_cliente(a.id);
  return jsonb_build_object('ok', true, 'mudou', true, 'profissional', v_nome, 'encaixe', v_encaixe);
end $$;
revoke all on function public.trocar_quem_atende(uuid, uuid) from public, anon;
grant execute on function public.trocar_quem_atende(uuid, uuid) to authenticated;

alter table public.pacotes add column if not exists arquivado_em timestamptz;
create or replace function public.clientes_no_pacote(p_pacote uuid)
returns text language sql stable security definer set search_path = public as $$
  select string_agg(distinct c.nome, ', ' order by c.nome)
    from public.pacote_clientes pc join public.clientes c on c.id = pc.cliente_id
   where pc.pacote_id = p_pacote and pc.cancelado_em is null
     and (pc.vence_em >= public.hoje_no_salao(c.salao_id)
          or exists (select 1 from public.agendamentos a
                      where a.pacote_cliente_id = pc.id
                        and a.status in ('pendente', 'confirmado')
                        and a.inicio > now()))
$$;
create or replace function public.excluir_pacote(p_pacote uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_pac public.pacotes%rowtype; v_quem text;
begin
  select * into v_pac from public.pacotes where id = p_pacote;
  if v_pac.id is null then
    raise exception 'Não achei este pacote.' using errcode = 'check_violation';
  end if;
  if not public.e_gestor(v_pac.salao_id) then
    raise exception 'Só o proprietário ou um administrador exclui pacote.'
      using errcode = 'insufficient_privilege';
  end if;
  v_quem := public.clientes_no_pacote(p_pacote);
  if v_quem is not null then
    raise exception 'Ainda tem cliente neste pacote (%). Tire do pacote primeiro (botão Tirar) e depois exclua.', v_quem
      using errcode = 'check_violation';
  end if;
  if not exists (select 1 from public.pacote_clientes pc where pc.pacote_id = p_pacote) then
    delete from public.pacotes where id = p_pacote;
    return jsonb_build_object('ok', true, 'acao', 'apagado');
  end if;
  update public.pacotes set arquivado_em = now(), ativo = false where id = p_pacote;
  return jsonb_build_object('ok', true, 'acao', 'arquivado');
end $$;
create or replace function public.tg_pacote_nao_apaga()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_quem text;
begin
  if pg_trigger_depth() > 1 then return old; end if;
  v_quem := public.clientes_no_pacote(old.id);
  if v_quem is not null then
    raise exception 'Ainda tem cliente neste pacote (%). Tire do pacote primeiro (botão Tirar) e depois exclua.', v_quem
      using errcode = 'check_violation';
  end if;
  if exists (select 1 from public.pacote_clientes pc where pc.pacote_id = old.id) then
    raise exception 'Este pacote já foi vendido: ele sai da lista, mas o histórico fica. Use Excluir no pacote.'
      using errcode = 'check_violation';
  end if;
  return old;
end $$;
drop trigger if exists tg_pacote_nao_apaga on public.pacotes;
create trigger tg_pacote_nao_apaga before delete on public.pacotes
  for each row execute function public.tg_pacote_nao_apaga();
revoke all on function public.clientes_no_pacote(uuid) from public, anon, authenticated;
revoke all on function public.excluir_pacote(uuid) from public, anon;
grant execute on function public.excluir_pacote(uuid) to authenticated;

create or replace function public.completar_meu_cadastro(
  p_telefone text, p_nascimento date default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_eu uuid := auth.uid(); v_tel text; p public.perfis%rowtype;
begin
  if v_eu is null then
    raise exception 'Entre de novo para completar o cadastro.' using errcode = 'insufficient_privilege';
  end if;
  select * into p from public.perfis where id = v_eu;
  if p.id is null then
    raise exception 'Não achei a sua conta. Entre de novo.' using errcode = 'check_violation';
  end if;
  if p_nascimento is not null and (p_nascimento > current_date or p_nascimento < date '1900-01-01') then
    raise exception 'Confira a data do aniversário.' using errcode = 'check_violation';
  end if;
  if p.telefone is null then
    v_tel := public.para_e164(p_telefone);
    if v_tel is null or length(public.so_digitos(v_tel)) < 12 then
      raise exception 'Falta o WhatsApp com DDD.' using errcode = 'check_violation';
    end if;
    if exists (select 1 from public.perfis o where o.telefone = v_tel and o.id <> v_eu) then
      raise exception 'Este WhatsApp já está em outra conta. Entre com o e-mail e a senha dela, ou fale com o restaurante.'
        using errcode = 'check_violation';
    end if;
    update public.perfis set telefone = v_tel where id = v_eu;
  end if;
  update public.perfis set nascimento = coalesce(nascimento, p_nascimento) where id = v_eu;
  select * into p from public.perfis where id = v_eu;
  return jsonb_build_object('nome', p.nome, 'telefone', p.telefone, 'email', p.email,
                            'nascimento', p.nascimento);
end $$;
revoke all on function public.completar_meu_cadastro(text, date) from public, anon;
grant execute on function public.completar_meu_cadastro(text, date) to authenticated;

alter table public.notificacoes drop constraint if exists notificacoes_tipo_check;
alter table public.notificacoes add constraint notificacoes_tipo_check
  check (tipo in ('confirmacao','lembrete','resumo','novo','lembrete_equipe',
                  'pedido_novo','pedido_confirmado','pedido_a_caminho',
                  'pedido_pronto','pedido_cancelado',
                  'pacote_renovar','pacote_pagamento','pacote_agenda',
                  'crediario_compra','crediario_lembrete','crediario_vence_hoje',
                  'crediario_atraso','remarcado'));
create or replace function public.modelo_de(p_tipo text)
returns text language sql stable set search_path = public as $$
  select case p_tipo
    when 'confirmacao'       then 'pedihub_confirmacao'
    when 'lembrete'          then 'pedihub_lembrete'
    when 'novo'              then 'pedihub_aviso_profissional'
    when 'resumo'            then 'pedihub_agenda_hoje'
    when 'lembrete_equipe'   then 'pedihub_lembrete_equipe'
    when 'pedido_novo'       then 'pedihub_pedido_novo'
    when 'pedido_confirmado' then 'pedihub_pedido_confirmado'
    when 'pedido_a_caminho'  then 'pedihub_pedido_a_caminho'
    when 'pedido_pronto'     then 'pedihub_pedido_pronto'
    when 'pedido_cancelado'  then 'pedihub_pedido_cancelado'
    when 'pacote_renovar'    then 'pedihub_pacote_ultima_sessao'
    when 'pacote_pagamento'  then 'pedihub_pacote_pagamento'
    when 'pacote_agenda'     then 'pedihub_pacote_agenda'
    when 'crediario_compra'     then 'pedihub_crediario_compra'
    when 'crediario_lembrete'   then 'pedihub_crediario_lembrete'
    when 'crediario_vence_hoje' then 'pedihub_crediario_vence_hoje'
    when 'crediario_atraso'     then 'pedihub_crediario_atraso'
    when 'remarcado'            then 'pedihub_remarcado'
  end
  || case when p_tipo in ('confirmacao', 'lembrete', 'novo', 'lembrete_equipe')
               and public.mensagens_com_pagamento()
          then case when p_tipo = 'confirmacao' then '_valor1' else '_pagamento' end
          else '' end
$$;
create or replace function public.mensagens_no_mes(p_salao uuid)
returns int language sql stable security definer set search_path = public as $$
  with mes as (select c.ini from public.ciclo_mensagens(p_salao) c)
  select ((select count(*)
             from public.notificacoes n, mes
            where n.salao_id = p_salao
              and n.status in ('enviado','entregue','lido')
              and n.enviado_em >= mes.ini
              and n.tipo not like 'crediario%')
        + (select count(*)
             from public.campanha_destinatarios d, mes
            where d.salao_id = p_salao
              and d.status = 'enviado'
              and d.enviado_em >= mes.ini))::int
$$;
drop function if exists public.crediario_teto_mensagens();
create or replace function public.crediario_teto_mensagens(p_salao uuid)
returns int language sql stable security definer set search_path = public as $$
  select coalesce(
    max(nullif(ad.recursos->>'mensagens_crediario', '')::int)
      filter (where public.adicional_ativo(p_salao, ad.codigo)),
    min(nullif(ad.recursos->>'mensagens_crediario', '')::int),
    200)
    from public.adicionais ad where ad.recurso = 'crediario'
$$;
create or replace function public.crediario_mensagens_no_mes(p_salao uuid)
returns int language sql stable security definer set search_path = public as $$
  select count(*)::int
    from public.notificacoes n, public.ciclo_mensagens(p_salao) c
   where n.salao_id = p_salao
     and n.status in ('enviado','entregue','lido')
     and n.enviado_em >= c.ini
     and n.tipo like 'crediario%'
$$;
create or replace function public.pode_enviar_tipo(p_salao uuid, p_tipo text)
returns boolean language sql stable security definer set search_path = public as $$
  select case
    when p_tipo like 'crediario%'
      then coalesce(public.recurso_bool(p_salao, 'crediario'), false)
           and public.crediario_mensagens_no_mes(p_salao) < public.crediario_teto_mensagens(p_salao)
    when public.teto_mensagens(p_salao) is null then true
    when p_tipo in ('confirmacao', 'lembrete', 'pedido_confirmado',
                    'pedido_a_caminho', 'pedido_pronto', 'pedido_cancelado',
                    'pacote_renovar', 'pacote_pagamento', 'pacote_agenda', 'remarcado')
      then public.mensagens_no_mes(p_salao) < public.teto_mensagens(p_salao)
    else public.mensagens_no_mes(p_salao) < public.teto_mensagens_salao(p_salao)
  end
$$;
create or replace function public.mensagens_do_crediario()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select a.valor = 'true'::jsonb from public.plataforma_ajustes a
                    where a.chave = 'mensagensCrediario'), false)
$$;
create or replace function public.mensagem_remarcado()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select a.valor = 'true'::jsonb from public.plataforma_ajustes a
                    where a.chave = 'mensagemRemarcado'), false)
$$;
create or replace function public.avisos_do_crediario(p_crediario uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  r record; pa record; v_tel text; v_nome text; v_pix text; v_pag text; v_comum text;
  v_motivo text; v_lista text; v_qual text; v_saldo numeric; v_venc text;
  v_10h timestamptz;
begin
  select cr.id, cr.salao_id, cr.cliente_id, cr.valor, cr.parcelas, cr.criado_em, cr.desfeito_em,
         cr.pagamento_id, sa.nome as casa, coalesce(sa.fuso, 'America/Sao_Paulo') as fuso, sa.cfg,
         c.nome as cliente, c.telefone
    into r
    from public.crediarios cr
    join public.saloes sa on sa.id = cr.salao_id
    join public.clientes c on c.id = cr.cliente_id
   where cr.id = p_crediario;
  if r.id is null then return; end if;
  if r.pagamento_id is null and r.desfeito_em is null then return; end if;
  v_tel := public.so_digitos(r.telefone);
  v_nome := public.variavel_limpa(split_part(btrim(coalesce(r.cliente, 'cliente')), ' ', 1));
  v_pix := case when coalesce(r.cfg->'pagamentos'->'formas', '[]'::jsonb) ? 'pix'
                then 'Pix (chave: ' || nullif(btrim(coalesce(r.cfg->'pagamentos'->>'pix', '')), '') || ')' end;
  v_pag := coalesce(v_pix, 'combine com o restaurante');
  v_comum := case
    when r.desfeito_em is not null then 'venda desfeita'
    when not public.mensagens_do_crediario() then 'mensagens do crediário desligadas'
    when not coalesce(public.recurso_bool(r.salao_id, 'crediario'), false) then 'módulo Crediário inativo'
    when coalesce(v_tel, '') = '' then 'cliente sem telefone'
  end;
  select string_agg(pa2.numero || 'ª ' || public.reais(pa2.valor) || ' em '
                    || to_char(pa2.vence_em, 'DD/MM'), '; ' order by pa2.numero)
    into v_lista
    from public.crediario_parcelas pa2 where pa2.crediario_id = r.id;
  v_motivo := coalesce(v_comum, case
    when not public.notif_liga(r.salao_id, 'notifCredCompra', true) then 'desligado pelo restaurante' end);
  perform public.gravar_aviso_do_pacote(r.salao_id, 'crediario_compra', 'crediario_compra:' || r.id,
    v_motivo, r.criado_em, interval '-1 hour', r.criado_em + interval '6 hours',
    v_tel, r.cliente_id, null,
    'Olá, ' || v_nome || '. Resumo da sua compra no crediário em ' || r.casa || '.'
      || E'\n\n💰 Valor no crediário: ' || public.reais(r.valor)
      || E'\n🗓️ Parcelas: ' || coalesce(v_lista, '—')
      || E'\n\nGuarde esta mensagem. Mensagem automática do sistema do restaurante.',
    jsonb_build_array(v_nome, public.variavel_limpa(r.casa),
                      public.variavel_limpa(public.reais(r.valor)), public.variavel_limpa(v_lista)));
  for pa in select p.id, p.numero, p.valor, p.vence_em from public.crediario_parcelas p
             where p.crediario_id = r.id order by p.numero loop
    v_saldo := public.saldo_da_parcela(pa.id);
    v_qual := pa.numero || ' de ' || r.parcelas;
    v_venc := to_char(pa.vence_em, 'DD/MM');
    v_10h := ((pa.vence_em - 2) + time '10:00') at time zone r.fuso;
    v_motivo := coalesce(v_comum, case
      when v_saldo <= 0 then 'parcela paga'
      when not public.notif_liga(r.salao_id, 'notifCredLembrete', true) then 'desligado pelo restaurante' end);
    perform public.gravar_aviso_do_pacote(r.salao_id, 'crediario_lembrete', 'crediario_lembrete:' || pa.id,
      v_motivo, v_10h, interval '0', (pa.vence_em + time '00:00') at time zone r.fuso,
      v_tel, r.cliente_id, null,
      'Olá, ' || v_nome || '. Lembrete da parcela ' || v_qual || ' do seu crediário em ' || r.casa || '.'
        || E'\n\n💰 Valor: ' || public.reais(v_saldo)
        || E'\n📅 Vencimento: ' || v_venc
        || E'\n💳 Pagamento: ' || v_pag
        || E'\n\nSe você já pagou, desconsidere esta mensagem. Mensagem automática do sistema do restaurante.',
      jsonb_build_array(v_nome, v_qual, public.variavel_limpa(r.casa),
                        public.variavel_limpa(public.reais(v_saldo)), v_venc, public.variavel_limpa(v_pag)));
    v_10h := (pa.vence_em + time '10:00') at time zone r.fuso;
    v_motivo := coalesce(v_comum, case
      when v_saldo <= 0 then 'parcela paga'
      when not public.notif_liga(r.salao_id, 'notifCredVenceHoje', true) then 'desligado pelo restaurante' end);
    perform public.gravar_aviso_do_pacote(r.salao_id, 'crediario_vence_hoje', 'crediario_vence_hoje:' || pa.id,
      v_motivo, v_10h, interval '0', ((pa.vence_em + 1) + time '00:00') at time zone r.fuso,
      v_tel, r.cliente_id, null,
      'Olá, ' || v_nome || '. A parcela ' || v_qual || ' do seu crediário em ' || r.casa || ' vence hoje.'
        || E'\n\n💰 Valor: ' || public.reais(v_saldo)
        || E'\n💳 Pagamento: ' || v_pag
        || E'\n\nSe você já pagou, desconsidere esta mensagem. Mensagem automática do sistema do restaurante.',
      jsonb_build_array(v_nome, v_qual, public.variavel_limpa(r.casa),
                        public.variavel_limpa(public.reais(v_saldo)), public.variavel_limpa(v_pag)));
    v_10h := ((pa.vence_em + 1) + time '10:00') at time zone r.fuso;
    v_motivo := coalesce(v_comum, case
      when v_saldo <= 0 then 'parcela paga'
      when not public.notif_liga(r.salao_id, 'notifCredAtraso', true) then 'desligado pelo restaurante' end);
    perform public.gravar_aviso_do_pacote(r.salao_id, 'crediario_atraso', 'crediario_atraso:' || pa.id,
      v_motivo, v_10h, interval '0', ((pa.vence_em + 2) + time '00:00') at time zone r.fuso,
      v_tel, r.cliente_id, null,
      'Olá, ' || v_nome || '. A parcela ' || v_qual || ' do seu crediário em ' || r.casa
        || ' venceu em ' || v_venc || ' e ainda aparece em aberto.'
        || E'\n\n💰 Valor: ' || public.reais(v_saldo)
        || E'\n💳 Pagamento: ' || v_pag
        || E'\n\nSe você já pagou, desconsidere esta mensagem. Em caso de dúvida, fale com o restaurante. Mensagem automática do sistema do restaurante.',
      jsonb_build_array(v_nome, v_qual, public.variavel_limpa(r.casa), v_venc,
                        public.variavel_limpa(public.reais(v_saldo)), public.variavel_limpa(v_pag)));
  end loop;
end $$;
create or replace function public.refazer_avisos_do_crediario(p_salao uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare x record; v_n int := 0;
begin
  for x in select cr.id from public.crediarios cr
            where (p_salao is null or cr.salao_id = p_salao)
              and cr.desfeito_em is null
              and exists (select 1 from public.crediario_parcelas pa
                           where pa.crediario_id = cr.id and public.saldo_da_parcela(pa.id) > 0) loop
    perform public.avisos_do_crediario(x.id);
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;
create or replace function public.tg_crediario_avisos()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.avisos_do_crediario(new.id);
  return new;
end $$;
drop trigger if exists tg_crediario_avisos on public.crediarios;
create trigger tg_crediario_avisos
  after update of pagamento_id, desfeito_em on public.crediarios
  for each row execute function public.tg_crediario_avisos();
create or replace function public.tg_crediario_receb_avisos()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.avisos_do_crediario(new.crediario_id);
  return new;
end $$;
drop trigger if exists tg_crediario_receb_avisos on public.crediario_recebimentos;
create trigger tg_crediario_receb_avisos
  after insert or update of desfeito_em on public.crediario_recebimentos
  for each row execute function public.tg_crediario_receb_avisos();
create or replace function public.tg_salao_avisos_do_crediario()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (old.cfg->'notifCredCompra') is distinct from (new.cfg->'notifCredCompra')
     or (old.cfg->'notifCredLembrete') is distinct from (new.cfg->'notifCredLembrete')
     or (old.cfg->'notifCredVenceHoje') is distinct from (new.cfg->'notifCredVenceHoje')
     or (old.cfg->'notifCredAtraso') is distinct from (new.cfg->'notifCredAtraso')
     or (old.cfg->'pagamentos') is distinct from (new.cfg->'pagamentos') then
    perform public.refazer_avisos_do_crediario(new.id);
  end if;
  return new;
end $$;
drop trigger if exists tg_salao_avisos_do_crediario on public.saloes;
create trigger tg_salao_avisos_do_crediario
  after update of cfg on public.saloes
  for each row execute function public.tg_salao_avisos_do_crediario();
create or replace function public.crediario_mensagens(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão veem o crediário.' using errcode = 'insufficient_privilege';
  end if;
  return jsonb_build_object(
    'liberadas', public.mensagens_do_crediario(),
    'usadas', public.crediario_mensagens_no_mes(p_salao),
    'teto', public.crediario_teto_mensagens(p_salao),
    'compra', public.notif_liga(p_salao, 'notifCredCompra', true),
    'lembrete', public.notif_liga(p_salao, 'notifCredLembrete', true),
    'venceHoje', public.notif_liga(p_salao, 'notifCredVenceHoje', true),
    'atraso', public.notif_liga(p_salao, 'notifCredAtraso', true));
end $$;
create or replace function public.avisar_remarcado(p_agendamento uuid, p_antes timestamptz,
                                                   p_prof_antes uuid)
returns boolean language plpgsql security definer set search_path = public as $$
declare a record; v_tel text; d jsonb; v_antes text;
  v_dias text[] := array['domingo','segunda','terça','quarta','quinta','sexta','sábado'];
begin
  select ag.id, ag.salao_id, ag.cliente_id, ag.inicio, ag.status, ag.profissional_id,
         coalesce(sa.fuso, 'America/Sao_Paulo') as fuso, c.telefone
    into a
    from public.agendamentos ag
    join public.saloes sa on sa.id = ag.salao_id
    left join public.clientes c on c.id = ag.cliente_id
   where ag.id = p_agendamento;
  if a.id is null or a.inicio <= now() or a.status not in ('pendente', 'confirmado') then
    return false;
  end if;
  if a.inicio = p_antes then return false; end if;
  if not public.mensagem_remarcado() or not public.notif_liga(a.salao_id, 'notifRemarcado', true) then
    return false;
  end if;
  v_tel := public.so_digitos(a.telefone);
  if coalesce(v_tel, '') = '' then return false; end if;
  d := public.pecas_agendamento(a.id);
  v_antes := v_dias[extract(dow from (p_antes at time zone a.fuso))::int + 1] || ', '
             || to_char(p_antes at time zone a.fuso, 'DD/MM "às" HH24:MI');
  update public.notificacoes
     set status = 'cancelado', motivo = 'remarcado de novo'
   where agendamento_id = a.id and tipo = 'remarcado' and status = 'pendente';
  insert into public.notificacoes
    (salao_id, tipo, destino, cliente_id, agendamento_id, quando, corpo, chave, modelo, variaveis)
  values (a.salao_id, 'remarcado', v_tel, a.cliente_id, a.id, now(),
          'Olá, ' || (d->>'primeiro') || '. Seu horário no ' || (d->>'casa') || ' foi remarcado.'
            || E'\n\n🔁 Antes: ' || v_antes
            || E'\n📅 Nova data: ' || (d->>'data')
            || E'\n🕐 Novo horário: ' || (d->>'hora')
            || E'\n✂️ Serviço: ' || (d->>'servico')
            || E'\n👤 Profissional: ' || (d->>'prof')
            || E'\n\nSe o novo horário não for bom para você, fale com o restaurante. Aviso automático do sistema de agendamento.',
          'remarcado:' || a.id || ':' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSUS'),
          public.modelo_de('remarcado'),
          jsonb_build_array(public.variavel_limpa(d->>'primeiro'), public.variavel_limpa(d->>'casa'),
                            public.variavel_limpa(v_antes), public.variavel_limpa(d->>'data'),
                            public.variavel_limpa(d->>'hora'), public.variavel_limpa(d->>'servico'),
                            public.variavel_limpa(d->>'prof')))
  on conflict (salao_id, chave) do nothing;
  return true;
end $$;
create or replace function public.definir_mensagens_do_crediario(p_ligar boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma liga os modelos de mensagem.' using errcode = 'insufficient_privilege';
  end if;
  insert into public.plataforma_ajustes (chave, valor, atualizado_em)
       values ('mensagensCrediario', to_jsonb(coalesce(p_ligar, false)), now())
  on conflict (chave) do update set valor = excluded.valor, atualizado_em = now();
  v_n := public.refazer_avisos_do_crediario(null);
  if not coalesce(p_ligar, false) then
    update public.notificacoes
       set status = 'cancelado', motivo = 'mensagens do crediário desligadas'
     where tipo like 'crediario%' and status = 'pendente';
  end if;
  return jsonb_build_object('ligado', public.mensagens_do_crediario(), 'vendas', v_n);
end $$;
create or replace function public.definir_mensagem_remarcado(p_ligar boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma liga os modelos de mensagem.' using errcode = 'insufficient_privilege';
  end if;
  insert into public.plataforma_ajustes (chave, valor, atualizado_em)
       values ('mensagemRemarcado', to_jsonb(coalesce(p_ligar, false)), now())
  on conflict (chave) do update set valor = excluded.valor, atualizado_em = now();
  if not coalesce(p_ligar, false) then
    update public.notificacoes
       set status = 'cancelado', motivo = 'mensagem de remarcado desligada'
     where tipo = 'remarcado' and status = 'pendente';
  end if;
  return jsonb_build_object('ligado', public.mensagem_remarcado());
end $$;
create or replace function public.ajustes_da_plataforma()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê os ajustes.' using errcode = 'insufficient_privilege';
  end if;
  return jsonb_build_object('mensagensComPagamento', public.mensagens_com_pagamento(),
    'mensagensPacote', coalesce((select a.valor = 'true'::jsonb from public.plataforma_ajustes a
                                  where a.chave = 'mensagensPacote'), false),
    'mensagensCrediario', public.mensagens_do_crediario(),
    'mensagemRemarcado', public.mensagem_remarcado());
end $$;
revoke all on function public.crediario_teto_mensagens(uuid) from public, anon, authenticated;
revoke all on function public.crediario_mensagens_no_mes(uuid) from public, anon, authenticated;
revoke all on function public.pode_enviar_tipo(uuid, text) from public, anon, authenticated;
revoke all on function public.mensagens_no_mes(uuid) from public, anon, authenticated;
grant execute on function public.mensagens_no_mes(uuid) to service_role;
revoke all on function public.mensagens_do_crediario() from public, anon;
grant execute on function public.mensagens_do_crediario() to authenticated;
revoke all on function public.mensagem_remarcado() from public, anon;
grant execute on function public.mensagem_remarcado() to authenticated;
revoke all on function public.avisos_do_crediario(uuid) from public, anon, authenticated;
revoke all on function public.refazer_avisos_do_crediario(uuid) from public, anon, authenticated;
revoke all on function public.tg_crediario_avisos() from public, anon, authenticated;
revoke all on function public.tg_crediario_receb_avisos() from public, anon, authenticated;
revoke all on function public.tg_salao_avisos_do_crediario() from public, anon, authenticated;
revoke all on function public.avisar_remarcado(uuid, timestamptz, uuid) from public, anon, authenticated;
revoke all on function public.crediario_mensagens(uuid) from public, anon;
grant execute on function public.crediario_mensagens(uuid) to authenticated;
revoke all on function public.definir_mensagens_do_crediario(boolean) from public, anon;
grant execute on function public.definir_mensagens_do_crediario(boolean) to authenticated;
revoke all on function public.definir_mensagem_remarcado(boolean) from public, anon;
grant execute on function public.definir_mensagem_remarcado(boolean) to authenticated;
revoke all on function public.ajustes_da_plataforma() from public, anon;
grant execute on function public.ajustes_da_plataforma() to authenticated;

create table if not exists public.pedidos_loja (
  id               uuid primary key default gen_random_uuid(),
  salao_id         uuid not null references public.saloes(id) on delete cascade,
  numero           int  not null,
  cliente_id       uuid not null references public.clientes(id) on delete cascade,
  perfil_id        uuid references public.perfis(id) on delete set null,
  status           text not null default 'novo' check (status in ('novo', 'vendido', 'cancelado')),
  cupom            text,
  total_estimado   numeric(10,2) not null default 0,
  criado_em        timestamptz not null default now(),
  vendido_em       timestamptz,
  vendido_por      uuid references public.perfis(id) on delete set null,
  comanda_id       uuid references public.comandas(id) on delete set null,
  crediario_id     uuid references public.crediarios(id) on delete set null,
  cancelado_em     timestamptz,
  cancelado_por    uuid references public.perfis(id) on delete set null,
  cancelado_motivo text,
  unique (salao_id, numero)
);
create index if not exists ix_pedido_loja_salao on public.pedidos_loja(salao_id, status, criado_em desc);
create index if not exists ix_pedido_loja_cliente on public.pedidos_loja(cliente_id);
create table if not exists public.pedido_loja_itens (
  id          uuid primary key default gen_random_uuid(),
  pedido_id   uuid not null references public.pedidos_loja(id) on delete cascade,
  produto_id  uuid references public.produtos(id) on delete set null,
  descricao   text not null,
  qtd         numeric(10,2) not null check (qtd > 0),
  preco_unit  numeric(10,2) not null check (preco_unit >= 0)
);
create index if not exists ix_pedido_loja_itens on public.pedido_loja_itens(pedido_id);
alter table public.pedidos_loja enable row level security;
alter table public.pedido_loja_itens enable row level security;
drop policy if exists pedidos_loja_ler on public.pedidos_loja;
create policy pedidos_loja_ler on public.pedidos_loja for select to authenticated
  using (public.ve_agenda_toda(salao_id) or perfil_id = auth.uid());
drop policy if exists pedido_loja_itens_ler on public.pedido_loja_itens;
create policy pedido_loja_itens_ler on public.pedido_loja_itens for select to authenticated
  using (exists (select 1 from public.pedidos_loja p where p.id = pedido_id
                  and (public.ve_agenda_toda(p.salao_id) or p.perfil_id = auth.uid())));
revoke all on public.pedidos_loja, public.pedido_loja_itens from anon, authenticated;
grant select on public.pedidos_loja, public.pedido_loja_itens to authenticated;
drop function if exists public.fazer_pedido_loja(uuid, jsonb, text);
create or replace function public.fazer_pedido_loja(p_salao uuid, p_itens jsonb, p_cupom text default null,
                                                    p_pedido uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_eu uuid := auth.uid(); v_cfg jsonb; f jsonb; v_cliente uuid; v_tel text;
  v_id uuid; v_num int; v_total numeric := 0; x record; v_ant public.pedidos_loja%rowtype;
begin
  if v_eu is null then
    raise exception 'Faça seu cadastro (ou entre) para enviar o pedido.' using errcode = 'insufficient_privilege';
  end if;
  select s.cfg into v_cfg from public.saloes s where s.id = p_salao and s.status = 'ativo';
  if not found then
    raise exception 'Este restaurante não está recebendo pedidos agora.' using errcode = 'check_violation';
  end if;
  if lower(btrim(coalesce(v_cfg->>'loja', 'true'))) in ('false', 'f', '0', 'no', 'nao', 'não') then
    raise exception 'Este restaurante não está recebendo pedidos agora.' using errcode = 'check_violation';
  end if;
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'O carrinho está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_itens) > 50 then
    raise exception 'Pedido grande demais: combine com o restaurante pelo WhatsApp.' using errcode = 'check_violation';
  end if;
  select c.id into v_cliente from public.clientes c
   where c.salao_id = p_salao and c.perfil_id = v_eu order by c.criado_em limit 1;
  if v_cliente is null then
    f := public.cadastrar_minha_ficha(p_salao);
    v_cliente := nullif(f->>'ficha', '')::uuid;
    if v_cliente is null and f->>'motivo' = 'telefone_de_outra_ficha' then
      select public.telefone_nacional(p.telefone) into v_tel from public.perfis p where p.id = v_eu;
      select c.id into v_cliente from public.clientes c
       where c.salao_id = p_salao and public.telefone_nacional(c.telefone) = v_tel
       order by c.criado_em limit 1;
    end if;
    if v_cliente is null then
      if f->>'motivo' = 'sem_telefone' then
        raise exception 'Falta o seu WhatsApp no cadastro: complete e envie de novo.' using errcode = 'check_violation';
      end if;
      raise exception 'Não consegui fazer seu cadastro neste restaurante. Fale com ele pelo WhatsApp.'
        using errcode = 'check_violation';
    end if;
  end if;
  if p_pedido is not null then
    select * into v_ant from public.pedidos_loja p
     where p.id = p_pedido and p.salao_id = p_salao and p.perfil_id = v_eu for update;
    if v_ant.id is not null and v_ant.status = 'novo' then
      v_id := v_ant.id; v_num := v_ant.numero;
      delete from public.pedido_loja_itens where pedido_id = v_id;
      update public.pedidos_loja
         set cupom = coalesce(nullif(left(btrim(coalesce(p_cupom, '')), 40), ''), cupom)
       where id = v_id;
    end if;
  end if;
  if v_id is null then
    if (select count(*) from public.pedidos_loja p
         where p.salao_id = p_salao and p.cliente_id = v_cliente and p.status = 'novo') >= 5 then
      raise exception 'Você já tem pedidos esperando o restaurante. Aguarde a resposta pelo WhatsApp.'
        using errcode = 'check_violation';
    end if;
    perform pg_advisory_xact_lock(hashtext('pedido_loja:' || p_salao::text));
    select coalesce(max(p.numero), 0) + 1 into v_num from public.pedidos_loja p where p.salao_id = p_salao;
    insert into public.pedidos_loja (salao_id, numero, cliente_id, perfil_id, cupom)
         values (p_salao, v_num, v_cliente, v_eu, nullif(left(btrim(coalesce(p_cupom, '')), 40), ''))
      returning id into v_id;
  end if;
  for x in
    select pr.id, pr.nome, pr.preco, sum(greatest(1, least(99, coalesce(nullif(i->>'qtd', '')::numeric, 1))))::numeric as qtd
      from jsonb_array_elements(p_itens) i
      join public.produtos pr on pr.id = nullif(i->>'id', '')::uuid
     where pr.salao_id = p_salao and pr.ativo and pr.venda_online
     group by pr.id, pr.nome, pr.preco
  loop
    insert into public.pedido_loja_itens (pedido_id, produto_id, descricao, qtd, preco_unit)
         values (v_id, x.id, x.nome, least(x.qtd, 99), coalesce(x.preco, 0));
    v_total := v_total + least(x.qtd, 99) * coalesce(x.preco, 0);
  end loop;
  if not exists (select 1 from public.pedido_loja_itens where pedido_id = v_id) then
    raise exception 'Estes produtos não estão mais na loja. Atualize a página.' using errcode = 'check_violation';
  end if;
  update public.pedidos_loja set total_estimado = round(v_total, 2) where id = v_id;
  return jsonb_build_object('ok', true, 'pedido', v_id, 'numero', v_num, 'total', round(v_total, 2),
                            'atualizado', v_id = p_pedido);
end $$;
create or replace function public.pedidos_loja_painel(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão veem os pedidos.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', p.id, 'numero', p.numero, 'status', p.status, 'criadoEm', p.criado_em,
             'clienteId', p.cliente_id, 'cliente', c.nome, 'telefone', c.telefone,
             'cupom', p.cupom, 'total', p.total_estimado,
             'vendidoEm', p.vendido_em, 'comandaId', p.comanda_id, 'crediarioId', p.crediario_id,
             'canceladoEm', p.cancelado_em, 'motivo', p.cancelado_motivo,
             'vendaTotal', (select ct.total from public.comandas_totais ct where ct.id = p.comanda_id),
             'vendaFormas', (select jsonb_agg(distinct pg.forma) from public.pagamentos pg
                              where pg.comanda_id = p.comanda_id),
             'itens', coalesce((select jsonb_agg(jsonb_build_object(
                         'produtoId', i.produto_id, 'descricao', i.descricao,
                         'qtd', i.qtd, 'preco', i.preco_unit) order by i.descricao)
                         from public.pedido_loja_itens i where i.pedido_id = p.id), '[]'::jsonb))
           order by (p.status = 'novo') desc, p.criado_em desc)
      from public.pedidos_loja p
      join public.clientes c on c.id = p.cliente_id
     where p.salao_id = p_salao
       and (p.status = 'novo' or p.criado_em > now() - interval '30 days')), '[]'::jsonb);
end $$;
create or replace function public.pedido_para_vender(p_pedido uuid)
returns public.pedidos_loja language plpgsql security definer set search_path = public as $$
declare p public.pedidos_loja%rowtype;
begin
  select * into p from public.pedidos_loja where id = p_pedido for update;
  if p.id is null then
    raise exception 'Pedido não encontrado.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(p.salao_id) then
    raise exception 'Só o balcão e a gestão vendem.' using errcode = 'insufficient_privilege';
  end if;
  if p.status <> 'novo' then
    raise exception 'Este pedido já foi %.', case when p.status = 'vendido' then 'vendido' else 'cancelado' end
      using errcode = 'check_violation';
  end if;
  return p;
end $$;
create or replace function public.vender_pedido_loja(
  p_pedido uuid, p_itens jsonb, p_forma text, p_desconto numeric default 0, p_profissional uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.pedidos_loja%rowtype; v_com uuid; x jsonb; v_qtd numeric; v_preco numeric; v_desc text; v_total numeric;
begin
  p := public.pedido_para_vender(p_pedido);
  if coalesce(p_forma, '') not in ('pix', 'dinheiro', 'debito', 'credito', 'transferencia') then
    raise exception 'Escolha como ela pagou: Pix, dinheiro, cartão ou transferência.' using errcode = 'check_violation';
  end if;
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Deixe pelo menos um item na venda.' using errcode = 'check_violation';
  end if;
  if p_profissional is not null and not exists (
       select 1 from public.profissionais pr where pr.id = p_profissional and pr.salao_id = p.salao_id) then
    raise exception 'Quem vendeu não é deste restaurante.' using errcode = 'check_violation';
  end if;
  insert into public.comandas (salao_id, cliente_id, status) values (p.salao_id, p.cliente_id, 'aberta')
    returning id into v_com;
  for x in select * from jsonb_array_elements(p_itens) loop
    v_qtd := coalesce(nullif(x->>'qtd', '')::numeric, 1);
    if v_qtd <= 0 or v_qtd > 999 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    select pr.nome, pr.preco into v_desc, v_preco from public.produtos pr
     where pr.id = nullif(x->>'id', '')::uuid and pr.salao_id = p.salao_id;
    if v_desc is null then
      raise exception 'Um dos produtos não é deste restaurante.' using errcode = 'check_violation';
    end if;
    insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit, profissional_id)
         values (v_com, 'produto', nullif(x->>'id', '')::uuid, v_desc, v_qtd, coalesce(v_preco, 0), p_profissional);
  end loop;
  if coalesce(p_desconto, 0) < 0 then
    raise exception 'O desconto não pode ser negativo.' using errcode = 'check_violation';
  end if;
  if coalesce(p_desconto, 0) > 0 then
    update public.comandas set desconto = round(p_desconto, 2) where id = v_com;
  end if;
  select t.total into v_total from public.comandas_totais t where t.id = v_com;
  if coalesce(v_total, 0) > 0 then
    insert into public.pagamentos (comanda_id, forma, valor) values (v_com, p_forma, round(v_total, 2));
  end if;
  update public.comandas set status = 'fechada', fechada_em = now() where id = v_com;
  update public.pedidos_loja
     set status = 'vendido', vendido_em = now(), vendido_por = auth.uid(), comanda_id = v_com
   where id = p.id;
  return jsonb_build_object('ok', true, 'comanda', v_com, 'total', round(coalesce(v_total, 0), 2));
end $$;
create or replace function public.vender_pedido_no_crediario(
  p_pedido uuid, p_itens jsonb, p_profissional uuid, p_desconto numeric,
  p_entrada numeric, p_forma_entrada text, p_parcelas int, p_primeiro date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.pedidos_loja%rowtype; r jsonb;
begin
  p := public.pedido_para_vender(p_pedido);
  r := public.nova_venda_no_crediario(p.salao_id, p.cliente_id, p_itens, p_profissional,
         p_desconto, p_entrada, p_forma_entrada, p_parcelas, p_primeiro);
  update public.pedidos_loja
     set status = 'vendido', vendido_em = now(), vendido_por = auth.uid(),
         comanda_id = nullif(r->>'comanda', '')::uuid, crediario_id = nullif(r->>'crediario', '')::uuid
   where id = p.id;
  return r || jsonb_build_object('pedido', p.id);
end $$;
create or replace function public.cancelar_pedido_loja(p_pedido uuid, p_motivo text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.pedidos_loja%rowtype;
begin
  p := public.pedido_para_vender(p_pedido);
  update public.pedidos_loja
     set status = 'cancelado', cancelado_em = now(), cancelado_por = auth.uid(),
         cancelado_motivo = nullif(left(btrim(coalesce(p_motivo, '')), 200), '')
   where id = p.id;
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.recibo_do_pedido_loja(p_pedido uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare p public.pedidos_loja%rowtype; s public.saloes%rowtype; t record; c record;
begin
  select * into p from public.pedidos_loja where id = p_pedido;
  if p.id is null then
    raise exception 'Pedido não encontrado.' using errcode = 'check_violation';
  end if;
  if not public.ve_agenda_toda(p.salao_id) then
    raise exception 'Só o balcão e a gestão veem o recibo.' using errcode = 'insufficient_privilege';
  end if;
  if p.status <> 'vendido' or p.comanda_id is null then
    raise exception 'Este pedido ainda não foi vendido.' using errcode = 'check_violation';
  end if;
  select * into s from public.saloes where id = p.salao_id;
  select ct.numero, ct.subtotal, ct.desconto, ct.acrescimo, ct.total, ct.fechada_em into t
    from public.comandas_totais ct where ct.id = p.comanda_id;
  select cl.nome, cl.telefone into c from public.clientes cl where cl.id = p.cliente_id;
  return jsonb_build_object(
    'salao', jsonb_build_object('nome', s.nome,
               'telefone', coalesce(nullif(btrim(coalesce(s.whatsapp, '')), ''), s.telefone),
               'endereco', s.endereco),
    'numero', p.numero, 'comanda', t.numero,
    'vendidoEm', coalesce(p.vendido_em, t.fechada_em),
    'vendidoPor', (select pf.nome from public.perfis pf where pf.id = p.vendido_por),
    'cliente', c.nome, 'telefone', c.telefone,
    'itens', coalesce((select jsonb_agg(jsonb_build_object('descricao', i.descricao, 'qtd', i.qtd,
                 'preco', i.preco_unit, 'total', round(i.qtd * i.preco_unit, 2)) order by i.descricao)
                 from public.comanda_itens i where i.comanda_id = p.comanda_id), '[]'::jsonb),
    'subtotal', t.subtotal, 'desconto', t.desconto, 'acrescimo', t.acrescimo, 'total', t.total,
    'pagamentos', coalesce((select jsonb_agg(jsonb_build_object('forma', pg.forma, 'valor', pg.valor)
                 order by (pg.forma = 'crediario'), pg.recebido_em)
                 from public.pagamentos pg where pg.comanda_id = p.comanda_id), '[]'::jsonb),
    'parcelas', coalesce((select jsonb_agg(jsonb_build_object('numero', pa.numero, 'valor', pa.valor,
                 'venceEm', pa.vence_em) order by pa.numero)
                 from public.crediario_parcelas pa where pa.crediario_id = p.crediario_id), '[]'::jsonb));
end $$;
revoke all on function public.fazer_pedido_loja(uuid, jsonb, text, uuid) from public, anon;
grant execute on function public.fazer_pedido_loja(uuid, jsonb, text, uuid) to authenticated;
revoke all on function public.pedidos_loja_painel(uuid) from public, anon;
grant execute on function public.pedidos_loja_painel(uuid) to authenticated;
revoke all on function public.pedido_para_vender(uuid) from public, anon, authenticated;
revoke all on function public.vender_pedido_loja(uuid, jsonb, text, numeric, uuid) from public, anon;
grant execute on function public.vender_pedido_loja(uuid, jsonb, text, numeric, uuid) to authenticated;
revoke all on function public.vender_pedido_no_crediario(uuid, jsonb, uuid, numeric, numeric, text, int, date) from public, anon;
grant execute on function public.vender_pedido_no_crediario(uuid, jsonb, uuid, numeric, numeric, text, int, date) to authenticated;
revoke all on function public.cancelar_pedido_loja(uuid, text) from public, anon;
grant execute on function public.cancelar_pedido_loja(uuid, text) to authenticated;
revoke all on function public.recibo_do_pedido_loja(uuid) from public, anon;
grant execute on function public.recibo_do_pedido_loja(uuid) to authenticated;

create table if not exists public.avisos_plataforma (
  id            uuid primary key default gen_random_uuid(),
  titulo        text not null check (length(btrim(titulo)) between 3 and 120),
  texto         text not null check (length(btrim(texto)) between 3 and 2000),
  para          text not null default 'gestao' check (para in ('gestao', 'equipe')),
  publicado_em  timestamptz not null default now(),
  ate           date,
  arquivado_em  timestamptz,
  criado_por    uuid references public.perfis(id) on delete set null
);
create index if not exists ix_avisos_plataforma_vivos
  on public.avisos_plataforma(publicado_em desc) where arquivado_em is null;
alter table public.avisos_plataforma
  add column if not exists salao_id uuid references public.saloes(id) on delete cascade;
create table if not exists public.avisos_lidos (
  aviso_id   uuid not null references public.avisos_plataforma(id) on delete cascade,
  perfil_id  uuid not null references public.perfis(id) on delete cascade,
  lido_em    timestamptz not null default now(),
  primary key (aviso_id, perfil_id)
);
alter table public.avisos_plataforma enable row level security;
alter table public.avisos_lidos enable row level security;
revoke all on public.avisos_plataforma from public, anon, authenticated;
revoke all on public.avisos_lidos from public, anon, authenticated;
create or replace function public.sino_do_painel(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_toda boolean; v_gestor boolean; v_prof uuid; v_hoje date; v_fuso text;
  v_itens jsonb := '[]'::jsonb; v_avisos jsonb; n int; v_valor numeric;
  v_uso int; v_teto int; s record; v_cfg jsonb; v_nomes text[]; v_hor int; v_pac int;
begin
  if auth.uid() is null or p_salao is null or not public.e_equipe(p_salao) then
    raise exception 'Só a equipe do restaurante vê os avisos.' using errcode = 'insufficient_privilege';
  end if;
  v_toda   := public.ve_agenda_toda(p_salao);
  v_gestor := public.e_gestor(p_salao);
  v_prof   := public.meu_profissional_id(p_salao);
  v_hoje   := public.hoje_no_salao(p_salao);
  select coalesce(sa.fuso, 'America/Sao_Paulo'), coalesce(sa.cfg, '{}'::jsonb) into v_fuso, v_cfg
    from public.saloes sa where sa.id = p_salao;
  select count(*) into n
    from public.agendamentos ag
   where ag.salao_id = p_salao and ag.status = 'pendente' and ag.arquivado_em is null
     and (ag.inicio at time zone v_fuso)::date >= v_hoje
     and (v_toda or (v_prof is not null and ag.profissional_id = v_prof))
     and not (v_toda and coalesce(ag.sinal_exigido, 0) > 0
              and coalesce(ag.sinal_pago, 0) < ag.sinal_exigido)
     and not exists (select 1 from public.pacote_clientes pc
                      where pc.id = ag.pacote_cliente_id and coalesce(pc.valor, 0) > 0
                        and pc.pago_em is null and pc.cancelado_em is null);
  if n > 0 then
    v_itens := v_itens || jsonb_build_object('tipo', 'a_confirmar', 'qtd', n);
  end if;
  if v_toda then
    select count(*) into n
      from public.agendamentos ag
     where ag.salao_id = p_salao and ag.status = 'pendente' and ag.arquivado_em is null
       and coalesce(ag.sinal_exigido, 0) > 0 and coalesce(ag.sinal_pago, 0) < ag.sinal_exigido
       and (ag.sinal_ate is null or ag.sinal_ate >= now())
       and (ag.inicio at time zone v_fuso)::date >= v_hoje;
    if n > 0 then
      v_itens := v_itens || jsonb_build_object('tipo', 'sinal', 'qtd', n);
    end if;
    select count(*) into n from public.pedidos_loja pl
     where pl.salao_id = p_salao and pl.status = 'novo'
       and lower(btrim(coalesce(v_cfg->>'loja', 'true'))) not in ('false', 'f', '0', 'no', 'nao', 'não');
    if n > 0 then
      v_itens := v_itens || jsonb_build_object('tipo', 'pedidos_loja', 'qtd', n);
    end if;
    select count(*), coalesce(round(sum(x.saldo), 2), 0) into n, v_valor
      from (select public.saldo_da_parcela(pa.id) as saldo
              from public.crediario_parcelas pa
              join public.crediarios cr on cr.id = pa.crediario_id
             where pa.salao_id = p_salao and cr.desfeito_em is null
               and pa.vence_em < v_hoje) x
     where x.saldo > 0;
    if n > 0 then
      v_itens := v_itens || jsonb_build_object('tipo', 'parcelas', 'qtd', n, 'valor', v_valor);
    end if;
    select count(*), (array_agg(c.nome order by c.conta_excluida_em desc))[1:3],
           count(*) filter (where exists (select 1 from public.agendamentos a
                                           where a.cliente_id = c.id and a.arquivado_em is null
                                             and a.status in ('pendente', 'confirmado') and a.inicio > now())),
           count(*) filter (where exists (select 1 from public.pacote_clientes pc
                                           where pc.cliente_id = c.id and pc.cancelado_em is null
                                             and pc.vence_em >= v_hoje))
      into n, v_nomes, v_hor, v_pac
      from public.clientes c
     where c.salao_id = p_salao and c.conta_excluida_em is not null
       and c.conta_excluida_vista_em is null
       and c.conta_excluida_em > now() - interval '30 days';
    if n > 0 then
      v_itens := v_itens || jsonb_build_object('tipo', 'conta_excluida', 'qtd', n,
        'nomes', to_jsonb(coalesce(v_nomes, '{}'::text[])), 'comHorario', v_hor, 'comPacote', v_pac);
    end if;
  end if;
  select count(*) into n from public.pedidos pe
   where pe.salao_id = p_salao and pe.status = 'recebido';
  if n > 0 then
    v_itens := v_itens || jsonb_build_object('tipo', 'pedidos', 'qtd', n);
  end if;
  if v_gestor then
    select count(*) into n from public.notificacoes nt
     where nt.salao_id = p_salao and nt.status = 'falhou'
       and nt.criado_em >= now() - interval '7 days';
    if n > 0 then
      v_itens := v_itens || jsonb_build_object('tipo', 'mensagens', 'qtd', n);
    end if;
    v_teto := public.teto_mensagens(p_salao);
    if coalesce(v_teto, 0) > 0 then
      v_uso := public.mensagens_no_mes(p_salao);
      if v_uso >= ceil(v_teto * 0.8) then
        v_itens := v_itens || jsonb_build_object('tipo', 'franquia', 'qtd', 1,
          'usado', v_uso, 'teto', v_teto, 'pct', least(round(v_uso * 100.0 / v_teto), 100));
      end if;
    end if;
    select a.status, a.trial_ate, a.vence_em, a.mp_preapproval into s
      from public.assinaturas a where a.salao_id = p_salao;
    if s.status = 'inadimplente' then
      v_itens := v_itens || jsonb_build_object('tipo', 'assinatura', 'qtd', 1, 'situacao', 'inadimplente');
    elsif s.status = 'trial' and s.trial_ate between v_hoje and v_hoje + 3 then
      v_itens := v_itens || jsonb_build_object('tipo', 'assinatura', 'qtd', 1, 'situacao', 'teste',
        'dias', s.trial_ate - v_hoje);
    elsif s.status = 'ativa' and s.vence_em is not null and s.mp_preapproval is null
          and s.vence_em between v_hoje and v_hoje + 5 then
      v_itens := v_itens || jsonb_build_object('tipo', 'assinatura', 'qtd', 1, 'situacao', 'vence',
        'dias', s.vence_em - v_hoje);
    elsif s.status = 'ativa' and s.vence_em is not null
          and s.vence_em < v_hoje and s.vence_em >= v_hoje - 30 then
      v_itens := v_itens || jsonb_build_object('tipo', 'assinatura', 'qtd', 1, 'situacao', 'venceu',
        'dias', v_hoje - s.vence_em);
    end if;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'titulo', x.titulo, 'texto', x.texto,
           'publicadoEm', x.publicado_em) order by x.publicado_em desc), '[]'::jsonb)
    into v_avisos
    from (select ap.* from public.avisos_plataforma ap
           where ap.arquivado_em is null
             and (ap.ate is null or ap.ate >= (now() at time zone 'America/Sao_Paulo')::date)
             and (ap.para = 'equipe' or v_gestor)
             and (ap.salao_id is null or ap.salao_id = p_salao)
             and not exists (select 1 from public.avisos_lidos al
                              where al.aviso_id = ap.id and al.perfil_id = auth.uid())
           order by ap.publicado_em desc limit 10) x;
  return jsonb_build_object('itens', v_itens, 'avisos', v_avisos);
end $$;
revoke all on function public.sino_do_painel(uuid) from public, anon;
grant execute on function public.sino_do_painel(uuid) to authenticated;
create or replace function public.marcar_aviso_lido(p_aviso uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then
    raise exception 'Entre de novo para marcar o aviso.' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from public.avisos_plataforma ap where ap.id = p_aviso) then
    raise exception 'Este aviso não existe mais.' using errcode = 'check_violation';
  end if;
  insert into public.avisos_lidos (aviso_id, perfil_id) values (p_aviso, auth.uid())
  on conflict (aviso_id, perfil_id) do nothing;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.marcar_aviso_lido(uuid) from public, anon;
grant execute on function public.marcar_aviso_lido(uuid) to authenticated;
drop function if exists public.publicar_aviso_plataforma(text, text, text, date);
create or replace function public.publicar_aviso_plataforma(
  p_titulo text, p_texto text, p_para text default 'gestao', p_ate date default null,
  p_salao uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_titulo text := btrim(coalesce(p_titulo, '')); v_texto text := btrim(coalesce(p_texto, ''));
begin
  if not public.is_super() then
    raise exception 'Só a plataforma publica avisos para os restaurantes.' using errcode = 'insufficient_privilege';
  end if;
  if length(v_titulo) < 3 or length(v_titulo) > 120 then
    raise exception 'O título precisa ter de 3 a 120 letras.' using errcode = 'check_violation';
  end if;
  if length(v_texto) < 3 or length(v_texto) > 2000 then
    raise exception 'O texto precisa ter de 3 a 2.000 letras.' using errcode = 'check_violation';
  end if;
  if coalesce(p_para, 'gestao') not in ('gestao', 'equipe') then
    raise exception 'Escolha para quem é o aviso.' using errcode = 'check_violation';
  end if;
  if p_ate is not null and p_ate < (now() at time zone 'America/Sao_Paulo')::date then
    raise exception 'A data de saída já passou.' using errcode = 'check_violation';
  end if;
  if p_salao is not null and not exists (select 1 from public.saloes s where s.id = p_salao) then
    raise exception 'Não achei esse restaurante.' using errcode = 'check_violation';
  end if;
  insert into public.avisos_plataforma (titulo, texto, para, ate, criado_por, salao_id)
       values (v_titulo, v_texto, coalesce(p_para, 'gestao'), p_ate, auth.uid(), p_salao)
    returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;
create or replace function public.arquivar_aviso_plataforma(p_aviso uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma tira avisos do ar.' using errcode = 'insufficient_privilege';
  end if;
  update public.avisos_plataforma set arquivado_em = now()
   where id = p_aviso and arquivado_em is null;
  return jsonb_build_object('ok', found);
end $$;
create or replace function public.avisos_plataforma_admin()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê os avisos publicados.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', ap.id, 'titulo', ap.titulo, 'texto', ap.texto,
           'para', ap.para, 'publicadoEm', ap.publicado_em, 'ate', ap.ate,
           'salaoId', ap.salao_id, 'salao', (select s.nome from public.saloes s where s.id = ap.salao_id),
           'noAr', ap.arquivado_em is null
                    and (ap.ate is null or ap.ate >= (now() at time zone 'America/Sao_Paulo')::date),
           'lidos', (select count(*) from public.avisos_lidos al where al.aviso_id = ap.id))
           order by ap.publicado_em desc)
      from (select * from public.avisos_plataforma order by publicado_em desc limit 30) ap), '[]'::jsonb);
end $$;
revoke all on function public.publicar_aviso_plataforma(text, text, text, date, uuid) from public, anon;
revoke all on function public.arquivar_aviso_plataforma(uuid) from public, anon;
revoke all on function public.avisos_plataforma_admin() from public, anon;
grant execute on function public.publicar_aviso_plataforma(text, text, text, date, uuid) to authenticated;
grant execute on function public.arquivar_aviso_plataforma(uuid) to authenticated;
grant execute on function public.avisos_plataforma_admin() to authenticated;

create or replace function public.relatorio_vendas(p_salao uuid, p_de date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_fuso text; v_ini timestamptz; v_fim timestamptz;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  perform public.exigir_recurso(p_salao, 'relatorios', 'O relatório');
  if p_de is null or p_ate is null or p_ate < p_de then
    raise exception 'Confira as datas do período.' using errcode = 'check_violation';
  end if;
  select coalesce(s.fuso, 'America/Sao_Paulo') into v_fuso from public.saloes s where s.id = p_salao;
  v_ini := (p_de::timestamp) at time zone v_fuso;
  v_fim := ((p_ate + 1)::timestamp) at time zone v_fuso;
  return jsonb_build_object(
    'loja', jsonb_build_object(
      'recebidos', (select count(*) from public.pedidos_loja pl
                     where pl.salao_id = p_salao and pl.criado_em >= v_ini and pl.criado_em < v_fim),
      'vendidos', (select count(*) from public.pedidos_loja pl
                    where pl.salao_id = p_salao and pl.status = 'vendido'
                      and pl.vendido_em >= v_ini and pl.vendido_em < v_fim),
      'noCrediario', (select count(*) from public.pedidos_loja pl
                       where pl.salao_id = p_salao and pl.status = 'vendido' and pl.crediario_id is not null
                         and pl.vendido_em >= v_ini and pl.vendido_em < v_fim),
      'cancelados', (select count(*) from public.pedidos_loja pl
                      where pl.salao_id = p_salao and pl.status = 'cancelado'
                        and pl.cancelado_em >= v_ini and pl.cancelado_em < v_fim),
      'esperando', (select count(*) from public.pedidos_loja pl
                     where pl.salao_id = p_salao and pl.status = 'novo'),
      'valor', coalesce((select round(sum(ct.total), 2) from public.pedidos_loja pl
                          join public.comandas_totais ct on ct.id = pl.comanda_id
                         where pl.salao_id = p_salao and pl.status = 'vendido'
                           and pl.vendido_em >= v_ini and pl.vendido_em < v_fim), 0),
      'produtos', coalesce((select jsonb_agg(jsonb_build_object('nome', y.nome, 'qtd', y.qtd, 'valor', y.valor)
                                    order by y.valor desc)
                              from (select i.descricao as nome, round(sum(i.qtd), 2) as qtd,
                                           round(sum(i.qtd * i.preco_unit), 2) as valor
                                      from public.comanda_itens i
                                      join public.pedidos_loja pl on pl.comanda_id = i.comanda_id
                                     where pl.salao_id = p_salao and pl.status = 'vendido'
                                       and pl.vendido_em >= v_ini and pl.vendido_em < v_fim
                                     group by i.descricao
                                     order by 3 desc limit 8) y), '[]'::jsonb)),
    'pacotes', jsonb_build_object(
      'vendidos', (select count(*) from public.pacote_clientes pc
                     join public.pacotes p on p.id = pc.pacote_id
                    where p.salao_id = p_salao and pc.cancelado_em is null
                      and pc.criado_em >= v_ini and pc.criado_em < v_fim),
      'valorVendido', coalesce((select round(sum(coalesce(pc.valor, p.preco)), 2)
                                  from public.pacote_clientes pc
                                  join public.pacotes p on p.id = pc.pacote_id
                                 where p.salao_id = p_salao and pc.cancelado_em is null
                                   and pc.criado_em >= v_ini and pc.criado_em < v_fim), 0),
      'recebido', coalesce((select round(sum(pc.valor), 2)
                              from public.pacote_clientes pc
                              join public.pacotes p on p.id = pc.pacote_id
                             where p.salao_id = p_salao and pc.pago_em >= v_ini and pc.pago_em < v_fim), 0),
      'aReceber', coalesce((select round(sum(pc.valor), 2)
                              from public.pacote_clientes pc
                              join public.pacotes p on p.id = pc.pacote_id
                             where p.salao_id = p_salao and coalesce(pc.valor, 0) > 0
                               and pc.pago_em is null and pc.cancelado_em is null), 0),
      'sessoesFeitas', (select count(*) from public.agendamentos a
                         where a.salao_id = p_salao and a.pacote_cliente_id is not null
                           and a.status = 'concluido' and a.arquivado_em is null
                           and a.inicio >= v_ini and a.inicio < v_fim),
      'faltas', (select count(*) from public.agendamentos a
                  where a.salao_id = p_salao and a.pacote_cliente_id is not null
                    and a.status = 'faltou' and a.arquivado_em is null
                    and a.inicio >= v_ini and a.inicio < v_fim),
      'porPacote', coalesce((select jsonb_agg(jsonb_build_object('nome', z.nome, 'vendidos', z.n, 'valor', z.valor)
                                     order by z.valor desc, z.nome)
                               from (select p.nome, count(*) as n, round(sum(coalesce(pc.valor, p.preco)), 2) as valor
                                       from public.pacote_clientes pc
                                       join public.pacotes p on p.id = pc.pacote_id
                                      where p.salao_id = p_salao and pc.cancelado_em is null
                                        and pc.criado_em >= v_ini and pc.criado_em < v_fim
                                      group by p.nome) z), '[]'::jsonb))
  );
end $$;
revoke all on function public.relatorio_vendas(uuid, date, date) from public, anon;
grant execute on function public.relatorio_vendas(uuid, date, date) to authenticated;

alter table public.clientes add column if not exists conta_excluida_em timestamptz;
alter table public.clientes add column if not exists conta_excluida_vista_em timestamptz;
create or replace function public.tg_cliente_conta_excluida()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.perfil_id is not null and new.perfil_id is null
     and not exists (select 1 from public.perfis p where p.id = old.perfil_id) then
    new.conta_excluida_em := now();
    new.conta_excluida_vista_em := null;
  elsif new.perfil_id is not null and old.perfil_id is null then
    new.conta_excluida_em := null;
    new.conta_excluida_vista_em := null;
  end if;
  return new;
end $$;
revoke all on function public.tg_cliente_conta_excluida() from public, anon, authenticated;
drop trigger if exists tg_cliente_conta_excluida on public.clientes;
create trigger tg_cliente_conta_excluida
  before update of perfil_id on public.clientes
  for each row execute function public.tg_cliente_conta_excluida();
create or replace function public.ver_contas_excluidas(p_salao uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão veem este aviso.' using errcode = 'insufficient_privilege';
  end if;
  update public.clientes set conta_excluida_vista_em = now()
   where salao_id = p_salao and conta_excluida_em is not null and conta_excluida_vista_em is null;
  get diagnostics n = row_count;
  return jsonb_build_object('ok', true, 'vistas', n);
end $$;
revoke all on function public.ver_contas_excluidas(uuid) from public, anon;
grant execute on function public.ver_contas_excluidas(uuid) to authenticated;

do $$
declare r record;
begin
  for r in
    select p.oid::regprocedure as funcao
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname in ('plano_efetivo', 'limite_profissionais',
                         'recurso_num', 'recurso_bool', 'exigir_recurso',
                         'teto_mensagens', 'usa_comanda',
                         'mensagens_no_mes', 'pode_enviar')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', r.funcao);
    execute format('grant execute on function %s to service_role', r.funcao);
  end loop;
end $$;

alter table public.saloes add column if not exists fuso_mudou_em timestamptz;
create table if not exists public.fuso_mudancas (
  id            bigint generated always as identity primary key,
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  de            text not null,
  para          text not null,
  quando        timestamptz not null default now(),
  quem          uuid,
  agendamentos  int not null default 0,
  bloqueios     int not null default 0,
  lembretes     int not null default 0,
  campanhas     int not null default 0,
  obs           text
);
create index if not exists ix_fuso_mudancas_salao on public.fuso_mudancas(salao_id, id);
alter table public.fuso_mudancas enable row level security;
revoke all on public.fuso_mudancas from public, anon, authenticated;
create or replace function public.fuso_valido(p_fuso text)
returns boolean language sql stable set search_path = public as $$
  select p_fuso is not null
     and (p_fuso = 'UTC' or p_fuso ~ '^[A-Za-z_]+(/[A-Za-z0-9_+-]+){1,2}$')
     and p_fuso !~* '^(posix|right)/'
     and exists (select 1 from pg_timezone_names z where z.name = p_fuso)
$$;
create or replace function public.fuso_mover_horarios(p_salao uuid, p_de text, p_para text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c_longe constant interval := interval '876000 hours';
  g        record;
  v_parados text[] := '{}';
  v_cmd    text;
  n_ag int := 0; n_bl int := 0; n_no int := 0; n_ca int := 0;
  v_obs    text;
begin
  if p_de is not distinct from p_para then
    return jsonb_build_object('agendamentos', 0, 'bloqueios', 0, 'lembretes', 0, 'campanhas', 0);
  end if;
  if not public.fuso_valido(p_de) then
    insert into public.fuso_mudancas (salao_id, de, para, quem, obs)
    values (p_salao, coalesce(p_de, ''), p_para, auth.uid(),
            'o fuso anterior não era válido: nenhum horário foi movido');
    return jsonb_build_object('agendamentos', 0, 'bloqueios', 0, 'lembretes', 0, 'campanhas', 0);
  end if;
  perform public.travar_agenda(p_salao);
  for g in
    select c.relname as tabela, t.tgname
      from pg_trigger t
      join pg_class c on c.oid = t.tgrelid
     where t.tgrelid in ('public.agendamentos'::regclass, 'public.bloqueios'::regclass)
       and not t.tgisinternal and t.tgenabled = 'D'
  loop
    v_parados := v_parados || format('alter table public.%I disable trigger %I', g.tabela, g.tgname);
  end loop;
  alter table public.agendamentos disable trigger user;
  alter table public.bloqueios    disable trigger user;
  update public.agendamentos
     set inicio = inicio + c_longe, fim = fim + c_longe
   where salao_id = p_salao;
  update public.agendamentos
     set inicio = ((inicio - c_longe) at time zone p_de) at time zone p_para,
         fim    = (((inicio - c_longe) at time zone p_de) at time zone p_para) + (fim - inicio),
         sinal_ate = case when sinal_ate is null then null
                          else least(sinal_ate,
                                     ((inicio - c_longe) at time zone p_de) at time zone p_para) end
   where salao_id = p_salao;
  get diagnostics n_ag = row_count;
  update public.bloqueios
     set inicio = (inicio at time zone p_de) at time zone p_para,
         fim    = ((inicio at time zone p_de) at time zone p_para) + (fim - inicio)
   where salao_id = p_salao;
  get diagnostics n_bl = row_count;
  alter table public.agendamentos enable trigger user;
  alter table public.bloqueios    enable trigger user;
  foreach v_cmd in array v_parados loop
    execute v_cmd;
  end loop;
  update public.notificacoes
     set quando = (quando at time zone p_de) at time zone p_para
   where salao_id = p_salao and status = 'pendente' and quando > now();
  get diagnostics n_no = row_count;
  update public.campanhas
     set agendada_para = (agendada_para at time zone p_de) at time zone p_para
   where salao_id = p_salao and status in ('rascunho', 'agendada')
     and agendada_para is not null and agendada_para > now();
  get diagnostics n_ca = row_count;
  insert into public.fuso_mudancas
    (salao_id, de, para, quem, agendamentos, bloqueios, lembretes, campanhas, obs)
  values (p_salao, p_de, p_para, auth.uid(), n_ag, n_bl, n_no, n_ca, v_obs);
  return jsonb_build_object('agendamentos', n_ag, 'bloqueios', n_bl,
                            'lembretes', n_no, 'campanhas', n_ca);
exception
  when exclusion_violation then
    raise exception 'Não deu para trocar o fuso: dois horários do mesmo profissional ficariam um em cima do outro. Nada foi alterado. Fale com o suporte.'
      using errcode = 'exclusion_violation';
end $$;
create or replace function public.tg_salao_fuso()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.fuso := nullif(btrim(coalesce(new.fuso, '')), '');
  if tg_op = 'INSERT' then
    if new.fuso is null then new.fuso := 'America/Sao_Paulo'; end if;
    if new.fuso <> 'America/Sao_Paulo' and not public.fuso_valido(new.fuso) then
      raise exception 'Não conheço o fuso horário "%". Use um nome como America/Sao_Paulo ou America/Manaus.', new.fuso
        using errcode = 'check_violation';
    end if;
    new.fuso_mudou_em := null;
    return new;
  end if;
  if new.fuso is null then
    raise exception 'O restaurante precisa de um fuso horário.' using errcode = 'check_violation';
  end if;
  if new.fuso is distinct from old.fuso then
    if not public.fuso_valido(new.fuso) then
      raise exception 'Não conheço o fuso horário "%". Use um nome como America/Sao_Paulo ou America/Manaus.', new.fuso
        using errcode = 'check_violation';
    end if;
    new.fuso_mudou_em := case
      when old.criado_em > now() - interval '10 minutes' then old.fuso_mudou_em
      else now() end;
  elsif coalesce(current_setting('role', true), 'none') in ('anon', 'authenticated') then
    new.fuso_mudou_em := old.fuso_mudou_em;
  end if;
  return new;
end $$;
drop trigger if exists tg_salao_fuso on public.saloes;
create trigger tg_salao_fuso
  before insert or update on public.saloes
  for each row execute function public.tg_salao_fuso();
create or replace function public.tg_salao_fuso_mover()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.fuso is distinct from old.fuso then
    perform public.fuso_mover_horarios(new.id, old.fuso, new.fuso);
  end if;
  return null;
end $$;
drop trigger if exists tg_salao_fuso_mover on public.saloes;
create trigger tg_salao_fuso_mover
  after update of fuso on public.saloes
  for each row execute function public.tg_salao_fuso_mover();
create or replace function public.tg_fuso_recem_mudado()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.saloes s
              where s.id = new.salao_id
                and s.fuso_mudou_em is not null
                and s.fuso_mudou_em > now() - interval '90 seconds') then
    raise exception 'O relógio do restaurante acabou de ser ajustado. Espere um minuto, atualize a página e tente de novo.'
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  return new;
end $$;
drop trigger if exists aa_fuso_recente on public.agendamentos;
create trigger aa_fuso_recente
  before insert or update of inicio, fim on public.agendamentos
  for each row execute function public.tg_fuso_recem_mudado();
drop trigger if exists aa_fuso_recente on public.bloqueios;
create trigger aa_fuso_recente
  before insert or update of inicio, fim on public.bloqueios
  for each row execute function public.tg_fuso_recem_mudado();
create or replace function public.mudar_fuso(p_salao uuid, p_fuso text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_de   text;
  v_para text := nullif(btrim(coalesce(p_fuso, '')), '');
  v_log  public.fuso_mudancas%rowtype;
begin
  if auth.uid() is null or p_salao is null
     or not (public.e_gestor(p_salao) or public.is_super()) then
    raise exception 'Só quem administra o restaurante troca o fuso horário.'
      using errcode = 'insufficient_privilege';
  end if;
  if v_para is null or not public.fuso_valido(v_para) then
    raise exception 'Não conheço o fuso horário "%".', coalesce(p_fuso, '')
      using errcode = 'check_violation';
  end if;
  select s.fuso into v_de from public.saloes s where s.id = p_salao for update;
  if not found then
    raise exception 'Não achei este restaurante.' using errcode = 'no_data_found';
  end if;
  if v_de = v_para then
    return jsonb_build_object('ok', true, 'mudou', false, 'fuso', v_para);
  end if;
  update public.saloes set fuso = v_para where id = p_salao;
  select * into v_log from public.fuso_mudancas
   where salao_id = p_salao order by id desc limit 1;
  return jsonb_build_object(
    'ok', true, 'mudou', true, 'de', v_de, 'fuso', v_para,
    'agendamentos', coalesce(v_log.agendamentos, 0),
    'bloqueios',    coalesce(v_log.bloqueios, 0),
    'lembretes',    coalesce(v_log.lembretes, 0),
    'campanhas',    coalesce(v_log.campanhas, 0));
end $$;
revoke all on function public.fuso_valido(text)                      from public, anon, authenticated;
revoke all on function public.fuso_mover_horarios(uuid, text, text)  from public, anon, authenticated;
revoke all on function public.tg_salao_fuso()                        from public, anon, authenticated;
revoke all on function public.tg_salao_fuso_mover()                  from public, anon, authenticated;
revoke all on function public.tg_fuso_recem_mudado()                 from public, anon, authenticated;
revoke all on function public.mudar_fuso(uuid, text)                 from public, anon;
grant execute on function public.mudar_fuso(uuid, text) to authenticated;

create table if not exists public.push_config (
  um        boolean primary key default true check (um),
  chaves    jsonb not null,
  criado_em timestamptz not null default now()
);
alter table public.push_config enable row level security;
revoke all on table public.push_config from public, anon, authenticated;
create or replace function public.push_config_ler()
returns jsonb language sql stable security definer set search_path = public as $$
  select chaves from public.push_config
$$;
create or replace function public.push_config_gravar(p_chaves jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if jsonb_typeof(p_chaves) <> 'object'
     or coalesce(p_chaves->>'publica', '') = ''
     or p_chaves->'privadaJwk' is null then
    raise exception 'Chaves incompletas.' using errcode = 'check_violation';
  end if;
  insert into public.push_config (chaves) values (p_chaves)
  on conflict (um) do nothing;
  return (select chaves from public.push_config);
end $$;
create or replace function public.push_chave_publica()
returns text language sql stable security definer set search_path = public as $$
  select chaves->>'publica' from public.push_config
$$;
create table if not exists public.push_aparelhos (
  id        uuid primary key default gen_random_uuid(),
  salao_id  uuid not null references public.saloes(id) on delete cascade,
  perfil_id uuid not null,
  endpoint  text not null check (endpoint like 'https://%' and length(endpoint) <= 1024),
  p256dh    text not null check (length(p256dh) between 32 and 256),
  auth      text not null check (length(auth) between 8 and 64),
  rotulo    text,
  falhas    int  not null default 0,
  criado_em timestamptz not null default now(),
  unique (salao_id, endpoint)
);
create index if not exists ix_push_aparelho_perfil on public.push_aparelhos(perfil_id, salao_id);
alter table public.push_aparelhos enable row level security;
revoke all on table public.push_aparelhos from public, anon, authenticated;
create or replace function public.push_registrar(
  p_salao uuid, p_endpoint text, p_p256dh text, p_auth text, p_rotulo text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null or not public.e_equipe(p_salao) then
    raise exception 'Só a equipe do restaurante liga os avisos.' using errcode = 'insufficient_privilege';
  end if;
  select count(*) into n from public.push_aparelhos
   where salao_id = p_salao and perfil_id = auth.uid();
  if n >= 20 and not exists (select 1 from public.push_aparelhos
     where salao_id = p_salao and endpoint = p_endpoint) then
    delete from public.push_aparelhos where id in (
      select id from public.push_aparelhos
       where salao_id = p_salao and perfil_id = auth.uid()
       order by criado_em asc limit 1);
  end if;
  insert into public.push_aparelhos (salao_id, perfil_id, endpoint, p256dh, auth, rotulo)
  values (p_salao, auth.uid(), p_endpoint, p_p256dh, p_auth,
          nullif(left(btrim(coalesce(p_rotulo, '')), 80), ''))
  on conflict (salao_id, endpoint) do update
     set perfil_id = excluded.perfil_id, p256dh = excluded.p256dh,
         auth = excluded.auth, falhas = 0,
         rotulo = coalesce(excluded.rotulo, push_aparelhos.rotulo);
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.push_remover(p_endpoint text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null then
    raise exception 'Sem login.' using errcode = 'insufficient_privilege';
  end if;
  delete from public.push_aparelhos
   where endpoint = p_endpoint and perfil_id = auth.uid();
  get diagnostics n = row_count;
  return jsonb_build_object('ok', true, 'removidos', n);
end $$;
create or replace function public.push_remover_aparelho(p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null then
    raise exception 'Sem login.' using errcode = 'insufficient_privilege';
  end if;
  delete from public.push_aparelhos where id = p_id and perfil_id = auth.uid();
  get diagnostics n = row_count;
  return jsonb_build_object('ok', true, 'removidos', n);
end $$;
create or replace function public.push_meus_aparelhos(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', a.id, 'rotulo', a.rotulo, 'criadoEm', a.criado_em,
           'falhas', a.falhas) order by a.criado_em), '[]'::jsonb)
    from public.push_aparelhos a
   where a.salao_id = p_salao and a.perfil_id = auth.uid()
$$;
create or replace function public.push_ligado(p_salao uuid, p_endpoint text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.push_aparelhos a
                  where a.salao_id = p_salao and a.endpoint = p_endpoint
                    and a.perfil_id = auth.uid())
$$;
create table if not exists public.push_fila (
  id          bigint generated always as identity primary key,
  salao_id    uuid not null references public.saloes(id) on delete cascade,
  aparelho_id uuid not null references public.push_aparelhos(id) on delete cascade,
  titulo      text not null check (length(titulo) <= 80),
  corpo       text not null check (length(corpo) <= 200),
  url         text not null default './app.html',
  chave       text unique,
  status      text not null default 'pendente'
              check (status in ('pendente','enviando','enviado','falhou','cancelado')),
  tentativas  int not null default 0,
  motivo      text,
  criado_em   timestamptz not null default now(),
  tentada_em  timestamptz,
  enviado_em  timestamptz
);
create index if not exists ix_push_fila_pend on public.push_fila(status, id) where status = 'pendente';
alter table public.push_fila enable row level security;
revoke all on table public.push_fila from public, anon, authenticated;
create or replace function public.push_avisar(
  p_salao uuid, p_perfis uuid[], p_titulo text, p_corpo text,
  p_url text default './app.html', p_chave text default null)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  insert into public.push_fila (salao_id, aparelho_id, titulo, corpo, url, chave)
  select a.salao_id, a.id, left(p_titulo, 80), left(coalesce(p_corpo, ''), 200),
         coalesce(p_url, './app.html'),
         case when p_chave is null then null else p_chave || ':' || a.id end
    from public.push_aparelhos a
   where a.salao_id = p_salao and a.perfil_id = any(p_perfis)
  on conflict (chave) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;
create or replace function public.push_quem_cuida(p_salao uuid)
returns uuid[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(v.perfil_id), '{}')
    from public.vinculos v
   where v.salao_id = p_salao and v.status = 'ativo'
     and v.papel in ('dono', 'admin', 'recepcao')
$$;
create or replace function public.push_proxima(p_lote int default 5)
returns table (id bigint, titulo text, corpo text, url text,
               endpoint text, p256dh text, auth text)
language plpgsql security definer set search_path = public as $$
begin
  update public.push_fila f
     set status = 'cancelado', motivo = 'venceu'
   where f.status = 'pendente' and f.criado_em < now() - interval '2 hours';
  update public.push_fila f
     set status = 'pendente'
   where f.status = 'enviando'
     and coalesce(f.tentada_em, f.criado_em) < now() - interval '10 minutes';
  return query
  with pega as (
    select f.id from public.push_fila f
     where f.status = 'pendente'
     order by f.id
     for update skip locked
     limit greatest(1, least(p_lote, 20))
  )
  update public.push_fila f
     set status = 'enviando', tentativas = f.tentativas + 1, tentada_em = now()
    from pega, public.push_aparelhos a
   where f.id = pega.id and a.id = f.aparelho_id
  returning f.id, f.titulo, f.corpo, f.url, a.endpoint, a.p256dh, a.auth;
end $$;
create or replace function public.push_resultado(p_id bigint, p_ok boolean, p_codigo text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_ap uuid;
begin
  select aparelho_id into v_ap from public.push_fila where id = p_id;
  if v_ap is null then return; end if;
  if p_ok then
    update public.push_fila set status = 'enviado', enviado_em = now(), motivo = null
     where id = p_id;
    update public.push_aparelhos set falhas = 0 where id = v_ap;
    return;
  end if;
  if p_codigo = 'sumiu' then
    delete from public.push_aparelhos where id = v_ap;
    return;
  end if;
  update public.push_fila
     set status = case when tentativas >= 3 then 'falhou' else 'pendente' end,
         motivo = left(coalesce(p_codigo, 'falhou'), 120)
   where id = p_id;
  update public.push_aparelhos set falhas = falhas + 1 where id = v_ap;
end $$;
create or replace function public.push_testar(p_salao uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null or not public.e_equipe(p_salao) then
    raise exception 'Só a equipe do restaurante testa os avisos.' using errcode = 'insufficient_privilege';
  end if;
  n := public.push_avisar(p_salao, array[auth.uid()], 'Aviso de teste',
         'Se você está lendo isto, os avisos do PediHub chegam neste aparelho.',
         './app.html', 'teste:' || auth.uid() || ':' || to_char(now(), 'YYYYMMDDHH24MI'));
  return jsonb_build_object('ok', true, 'aparelhos', n);
end $$;
create or replace function public.tg_push_agendamento()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_fuso text; v_quem text; v_prof uuid; v_nome text;
begin
  if new.origem <> 'online' or new.status not in ('pendente', 'confirmado')
     or new.arquivado_em is not null then
    return null;
  end if;
  select coalesce(nullif(s.fuso, ''), 'America/Sao_Paulo') into v_fuso
    from public.saloes s where s.id = new.salao_id;
  select p.perfil_id, coalesce(p.apelido, p.nome) into v_prof, v_nome
    from public.profissionais p where p.id = new.profissional_id;
  v_quem := coalesce(nullif(btrim(coalesce(new.atendido_nome, '')), ''),
                     (select c.nome from public.clientes c where c.id = new.cliente_id),
                     'Cliente');
  perform public.push_avisar(new.salao_id,
    public.push_quem_cuida(new.salao_id) || coalesce(v_prof, '00000000-0000-0000-0000-000000000000'),
    'Horário novo pelo link',
    v_quem || ' · ' || to_char(new.inicio at time zone v_fuso, 'DD/MM "às" HH24:MI')
           || coalesce(' · com ' || v_nome, ''),
    './app.html#agenda',
    'ag-novo:' || new.id);
  return null;
end $$;
drop trigger if exists tg_push_agendamento on public.agendamentos;
create trigger tg_push_agendamento
  after insert on public.agendamentos
  for each row execute function public.tg_push_agendamento();
create or replace function public.tg_push_cancelado()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_fuso text; v_quem text; v_prof uuid; v_motivo text;
begin
  if old.status not in ('pendente', 'confirmado') or new.status <> 'cancelado' then
    return null;
  end if;
  if new.inicio <= now() then return null; end if;
  if public.e_equipe(new.salao_id) then return null; end if;
  select coalesce(nullif(s.fuso, ''), 'America/Sao_Paulo') into v_fuso
    from public.saloes s where s.id = new.salao_id;
  select p.perfil_id into v_prof
    from public.profissionais p where p.id = new.profissional_id;
  v_quem := coalesce(nullif(btrim(coalesce(new.atendido_nome, '')), ''),
                     (select c.nome from public.clientes c where c.id = new.cliente_id),
                     'Cliente');
  v_motivo := case when new.cancelado_motivo = 'sinal não pago no prazo'
                   then ' · sinal não pago' else '' end;
  perform public.push_avisar(new.salao_id,
    public.push_quem_cuida(new.salao_id) || coalesce(v_prof, '00000000-0000-0000-0000-000000000000'),
    'Horário cancelado',
    v_quem || ' · ' || to_char(new.inicio at time zone v_fuso, 'DD/MM "às" HH24:MI')
           || v_motivo || ' — a vaga voltou a ficar livre',
    './app.html#agenda',
    'ag-cancel:' || new.id);
  return null;
end $$;
drop trigger if exists tg_push_cancelado on public.agendamentos;
create trigger tg_push_cancelado
  after update of status on public.agendamentos
  for each row execute function public.tg_push_cancelado();
create or replace function public.tg_push_pedido()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.push_avisar(new.salao_id, public.push_quem_cuida(new.salao_id),
    'Pedido novo',
    coalesce(nullif(btrim(coalesce(new.nome, '')), ''), 'Cliente')
      || ' · R$ ' || replace(to_char(coalesce(new.total, 0), 'FM999990.00'), '.', ',')
      || case when new.tipo_entrega = 'entrega' then ' · entrega' else ' · retirada' end,
    './app.html#pedidos',
    'pedido:' || new.id);
  return null;
end $$;
drop trigger if exists tg_push_pedido on public.pedidos;
create trigger tg_push_pedido
  after insert on public.pedidos
  for each row execute function public.tg_push_pedido();
create or replace function public.tg_push_pedido_loja()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.push_avisar(new.salao_id, public.push_quem_cuida(new.salao_id),
    'Pedido da loja',
    coalesce((select c.nome from public.clientes c where c.id = new.cliente_id), 'Cliente')
      || ' · R$ ' || replace(to_char(coalesce(new.total_estimado, 0), 'FM999990.00'), '.', ','),
    './app.html#pedidos',
    'pedido-loja:' || new.id);
  return null;
end $$;
drop trigger if exists tg_push_pedido_loja on public.pedidos_loja;
create trigger tg_push_pedido_loja
  after insert on public.pedidos_loja
  for each row execute function public.tg_push_pedido_loja();
revoke all on function public.push_config_ler()                       from public, anon, authenticated;
revoke all on function public.push_config_gravar(jsonb)               from public, anon, authenticated;
revoke all on function public.push_proxima(int)                       from public, anon, authenticated;
revoke all on function public.push_resultado(bigint, boolean, text)   from public, anon, authenticated;
revoke all on function public.push_avisar(uuid, uuid[], text, text, text, text) from public, anon, authenticated;
revoke all on function public.push_quem_cuida(uuid)                   from public, anon, authenticated;
revoke all on function public.tg_push_agendamento()                   from public, anon, authenticated;
revoke all on function public.tg_push_cancelado()                     from public, anon, authenticated;
revoke all on function public.tg_push_pedido()                        from public, anon, authenticated;
revoke all on function public.tg_push_pedido_loja()                   from public, anon, authenticated;
grant execute on function public.push_config_ler()                     to service_role;
grant execute on function public.push_config_gravar(jsonb)             to service_role;
grant execute on function public.push_proxima(int)                     to service_role;
grant execute on function public.push_resultado(bigint, boolean, text) to service_role;
revoke all on function public.push_chave_publica()        from public, anon;
revoke all on function public.push_registrar(uuid, text, text, text, text) from public, anon;
revoke all on function public.push_remover(text)          from public, anon;
revoke all on function public.push_remover_aparelho(uuid) from public, anon;
revoke all on function public.push_meus_aparelhos(uuid)   from public, anon;
revoke all on function public.push_ligado(uuid, text)     from public, anon;
revoke all on function public.push_testar(uuid)           from public, anon;
grant execute on function public.push_chave_publica()        to authenticated;
grant execute on function public.push_registrar(uuid, text, text, text, text) to authenticated;
grant execute on function public.push_remover(text)          to authenticated;
grant execute on function public.push_remover_aparelho(uuid) to authenticated;
grant execute on function public.push_meus_aparelhos(uuid)   to authenticated;
grant execute on function public.push_ligado(uuid, text)     to authenticated;
grant execute on function public.push_testar(uuid)           to authenticated;

create table if not exists public.link_visitas (
  salao_id    uuid not null references public.saloes(id) on delete cascade,
  dia         date not null,
  visitante   text not null,
  origem      text not null default 'direto'
              check (origem in ('instagram','whatsapp','facebook','google','tiktok','direto','outro')),
  vezes       int  not null default 1,
  primeira_em timestamptz not null default now(),
  primary key (salao_id, dia, visitante)
);
create index if not exists ix_link_visitas_dia on public.link_visitas(salao_id, dia);
alter table public.link_visitas enable row level security;
revoke all on table public.link_visitas from public, anon, authenticated;
create or replace function public.registrar_visita(p_slug text, p_visitante text, p_origem text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_salao uuid; v_fuso text; v_dia date; v_origem text; n int;
begin
  if p_visitante is null or p_visitante !~ '^[A-Za-z0-9_-]{16,64}$' then return; end if;
  select s.id, coalesce(nullif(s.fuso, ''), 'America/Sao_Paulo') into v_salao, v_fuso
    from public.saloes s where s.slug = p_slug and s.status = 'ativo';
  if v_salao is null then return; end if;
  if auth.uid() is not null and public.e_equipe(v_salao) then return; end if;
  v_dia := (now() at time zone v_fuso)::date;
  v_origem := lower(coalesce(p_origem, ''));
  if v_origem not in ('instagram','whatsapp','facebook','google','tiktok','direto') then
    v_origem := case when v_origem = '' then 'direto' else 'outro' end;
  end if;
  select count(*) into n from public.link_visitas where salao_id = v_salao and dia = v_dia;
  if n >= 5000 then return; end if;
  insert into public.link_visitas (salao_id, dia, visitante, origem)
  values (v_salao, v_dia, md5(v_salao::text || v_dia::text || p_visitante), v_origem)
  on conflict (salao_id, dia, visitante)
  do update set vezes = least(public.link_visitas.vezes + 1, 100);
end $$;
create or replace function public.dashboard(p_salao uuid, p_de date, p_ate date)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_gestor boolean;
  v_prof   uuid;
  v_fuso   text;
  v_ini    timestamptz;
  v_fim    timestamptz;
  v_ini_a  timestamptz;
  v_dias   int;
  r        jsonb;
begin
  if auth.uid() is null or p_salao is null or not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  v_gestor := coalesce(public.e_gestor(p_salao), false);
  if not v_gestor then
    select p.id into v_prof from public.profissionais p
     where p.salao_id = p_salao and p.perfil_id = auth.uid() and p.ativo
     order by p.criado_em limit 1;
    if v_prof is null then
      raise exception 'O Ranking é da gestão do restaurante e de quem atende.'
        using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform public.exigir_recurso(p_salao, 'relatorios', 'O Ranking');
  if p_de is null or p_ate is null or p_ate < p_de or p_ate - p_de > 400 then
    raise exception 'Confira as datas do período.' using errcode = 'check_violation';
  end if;
  select coalesce(nullif(fuso, ''), 'America/Sao_Paulo') into v_fuso
    from public.saloes where id = p_salao;
  v_ini   := (p_de::timestamp) at time zone v_fuso;
  v_fim   := ((p_ate + 1)::timestamp) at time zone v_fuso;
  v_dias  := (p_ate - p_de) + 1;
  v_ini_a := v_ini - make_interval(days => v_dias);
  with
  todos as (
    select a.* from public.agendamentos a
     where a.salao_id = p_salao and a.arquivado_em is null
       and (v_prof is null or a.profissional_id = v_prof)
  ),
  ag as (select * from todos where inicio >= v_ini and inicio < v_fim),
  ag_a as (select * from todos where inicio >= v_ini_a and inicio < v_ini),
  primeira as (
    select distinct on (a.cliente_id) a.cliente_id, a.inicio, a.origem, a.profissional_id
      from public.agendamentos a
     where a.salao_id = p_salao and a.cliente_id is not null
       and a.status <> 'cancelado' and a.arquivado_em is null
     order by a.cliente_id, a.inicio
  ),
  novas as (
    select * from primeira
     where inicio >= v_ini and inicio < v_fim
       and (v_prof is null or profissional_id = v_prof)
  ),
  novas_a as (
    select * from primeira
     where inicio >= v_ini_a and inicio < v_ini
       and (v_prof is null or profissional_id = v_prof)
  ),
  vieram as (
    select a.cliente_id, count(*) as n
      from ag a where a.cliente_id is not null and a.status <> 'cancelado'
     group by a.cliente_id
  ),
  por_cliente as (
    select a.cliente_id,
           count(*) filter (where a.status <> 'cancelado')                         as marcados,
           count(*) filter (where a.status = 'concluido')                          as atendidos,
           count(*) filter (where a.status = 'faltou')                             as faltas,
           coalesce(sum(a.valor_previsto) filter (where a.status = 'concluido'), 0) as valor,
           max(a.inicio) filter (where a.status <> 'cancelado')                    as ultima
      from ag a where a.cliente_id is not null
     group by a.cliente_id
  ),
  por_prof as (
    select a.profissional_id,
           count(*) filter (where a.status = 'concluido')                          as atendidos,
           count(*) filter (where a.status <> 'cancelado')                         as marcados,
           count(*) filter (where a.status = 'faltou')                             as faltas,
           count(*) filter (where a.status = 'cancelado')                          as cancelados,
           count(*) filter (where a.origem = 'online' and a.status <> 'cancelado') as pelo_link,
           count(distinct a.cliente_id) filter (where a.status = 'concluido')      as clientes,
           coalesce(sum(a.valor_previsto) filter (where a.status = 'concluido'), 0) as valor
      from ag a group by a.profissional_id
  ),
  visitas as (
    select * from public.link_visitas v
     where v.salao_id = p_salao and v.dia between p_de and p_ate and v_prof is null
  )
  select jsonb_build_object(
    'de', p_de, 'ate', p_ate, 'dias', v_dias,
    'escopo', case when v_prof is null then 'salao' else 'meu' end,
    'resumo', jsonb_build_object(
      'marcados',   (select count(*) from ag where status <> 'cancelado'),
      'atendidos',  (select count(*) from ag where status = 'concluido'),
      'cancelados', (select count(*) from ag where status = 'cancelado'),
      'faltas',     (select count(*) from ag where status = 'faltou'),
      'peloLink',   (select count(*) from ag where origem = 'online' and status <> 'cancelado'),
      'valor',      (select coalesce(sum(valor_previsto), 0) from ag where status = 'concluido'),
      'clientes',   (select count(*) from vieram),
      'novas',      (select count(*) from novas),
      'novasPeloLink', (select count(*) from novas where origem = 'online'),
      'novasNoBalcao', (select count(*) from novas where origem <> 'online'),
      'recorrentes', (select count(*) from vieram v
                       where exists (select 1 from todos t
                                      where t.cliente_id = v.cliente_id
                                        and t.status <> 'cancelado' and t.inicio < v_ini)),
      'maisDeUmaVez', (select count(*) from vieram where n >= 2),
      'cadastrosPeloLink', case when v_prof is null then
          (select count(*) from public.clientes c
            where c.salao_id = p_salao and c.pelo_link
              and c.criado_em >= v_ini and c.criado_em < v_fim) end
    ),
    'antes', jsonb_build_object(
      'marcados',  (select count(*) from ag_a where status <> 'cancelado'),
      'atendidos', (select count(*) from ag_a where status = 'concluido'),
      'peloLink',  (select count(*) from ag_a where origem = 'online' and status <> 'cancelado'),
      'valor',     (select coalesce(sum(valor_previsto), 0) from ag_a where status = 'concluido'),
      'novas',     (select count(*) from novas_a),
      'visitantes', case when v_prof is null then
          (select count(*) from public.link_visitas v where v.salao_id = p_salao
             and v.dia between p_de - v_dias and p_de - 1) end
    ),
    'clientesQueMaisMarcaram', coalesce((
      select jsonb_agg(t.x order by t.ord) from (
        select row_number() over (order by pc.marcados desc, pc.valor desc, c.nome) as ord,
               jsonb_build_object('nome', c.nome, 'marcados', pc.marcados, 'atendidos', pc.atendidos,
                                  'faltas', pc.faltas, 'valor', pc.valor,
                                  'ultima', pc.ultima) as x
          from por_cliente pc join public.clientes c on c.id = pc.cliente_id
         where pc.marcados > 0
         order by pc.marcados desc, pc.valor desc, c.nome limit 10) t), '[]'::jsonb),
    'clientesQueMaisGastaram', coalesce((
      select jsonb_agg(t.x order by t.ord) from (
        select row_number() over (order by pc.valor desc, pc.atendidos desc, c.nome) as ord,
               jsonb_build_object('nome', c.nome, 'valor', pc.valor, 'atendidos', pc.atendidos) as x
          from por_cliente pc join public.clientes c on c.id = pc.cliente_id
         where pc.valor > 0
         order by pc.valor desc, pc.atendidos desc, c.nome limit 10) t), '[]'::jsonb),
    'profissionais', coalesce((
      select jsonb_agg(t.x order by t.ord) from (
        select row_number() over (order by pp.atendidos desc, pp.valor desc, p.nome) as ord,
               jsonb_build_object('nome', coalesce(p.apelido, p.nome), 'atendidos', pp.atendidos,
                                  'marcados', pp.marcados, 'faltas', pp.faltas,
                                  'cancelados', pp.cancelados, 'peloLink', pp.pelo_link,
                                  'clientes', pp.clientes, 'valor', pp.valor) as x
          from por_prof pp join public.profissionais p on p.id = pp.profissional_id
         order by pp.atendidos desc, pp.valor desc, p.nome) t), '[]'::jsonb),
    'servicos', coalesce((
      select jsonb_agg(t.x order by t.ord) from (
        select row_number() over (order by count(*) desc, s.nome) as ord,
               jsonb_build_object('nome', s.nome, 'vezes', count(*),
                                  'valor', coalesce(sum(i.preco) filter (where a.status = 'concluido'), 0)) as x
          from ag a join public.agendamento_servicos i on i.agendamento_id = a.id
                    join public.servicos s on s.id = i.servico_id
         where a.status <> 'cancelado'
         group by s.id, s.nome
         order by count(*) desc, s.nome limit 10) t), '[]'::jsonb),
    'sumidas', coalesce((
      select jsonb_agg(t.x order by t.ord) from (
        select row_number() over (order by count(*) desc, max(t.inicio) desc) as ord,
               jsonb_build_object('nome', c.nome, 'atendimentos', count(*),
                                  'ultima', max(t.inicio)) as x
          from todos t join public.clientes c on c.id = t.cliente_id
         where t.status = 'concluido'
         group by c.id, c.nome
        having count(*) >= 3
           and max(t.inicio) < v_fim - interval '45 days'
           and not exists (select 1 from todos f where f.cliente_id = c.id
                             and f.status <> 'cancelado' and f.inicio >= v_fim - interval '45 days')
         order by count(*) desc, max(t.inicio) desc limit 10) t), '[]'::jsonb),
    'porDiaDaSemana', (
      select jsonb_agg(coalesce(n, 0) order by d) from generate_series(0, 6) d
        left join (select extract(dow from inicio at time zone v_fuso)::int as dw, count(*) as n
                     from ag where status <> 'cancelado' group by 1) q on q.dw = d),
    'porHora', coalesce((
      select jsonb_agg(jsonb_build_object('hora', h, 'n', n) order by h)
        from (select extract(hour from inicio at time zone v_fuso)::int as h, count(*) as n
                from ag where status <> 'cancelado' group by 1) q), '[]'::jsonb),
    'link', case when v_prof is null then jsonb_build_object(
      'contandoDesde', (select min(dia) from public.link_visitas where salao_id = p_salao),
      'visitantes', (select count(*) from visitas),
      'visitas',    (select coalesce(sum(vezes), 0) from visitas),
      'marcaramPeloLink', (select count(*) from public.agendamentos a
                            where a.salao_id = p_salao and a.origem = 'online'
                              and a.status <> 'cancelado' and a.arquivado_em is null
                              and a.criado_em >= v_ini and a.criado_em < v_fim),
      'porOrigem', coalesce((select jsonb_agg(jsonb_build_object('origem', origem, 'n', n) order by n desc)
                               from (select origem, count(*) as n from visitas group by origem) q), '[]'::jsonb),
      'porDia', coalesce((select jsonb_agg(jsonb_build_object('dia', dia, 'n', n) order by dia)
                            from (select dia, count(*) as n from visitas group by dia) q), '[]'::jsonb)
    ) end
  ) into r;
  return r;
end $$;
revoke all on function public.registrar_visita(text, text, text) from public;
grant execute on function public.registrar_visita(text, text, text) to anon, authenticated;
revoke all on function public.dashboard(uuid, date, date) from public, anon;
grant execute on function public.dashboard(uuid, date, date) to authenticated;

update public.planos
   set max_profissionais = 2,
       recursos = recursos || jsonb_build_object(
         'max_clientes', 1000, 'max_servicos', 100, 'max_produtos', 100,
         'mensagens_mes', 100)
 where codigo = 'trial';
create or replace function public.criar_salao(
  p_nome_salao   text,
  p_tipo         text default 'salao',
  p_slug         text default null,
  p_telefone     text default null,
  p_documento    text default null,
  p_origem       text default null,
  p_indicado_por text default null
)
returns table (salao_id uuid, slug text)
language plpgsql security definer set search_path = public as $$
declare
  v_perfil uuid := auth.uid();
  v_slug   text;
  v_salao  uuid;
  v_dias   int := 30;
begin
  if v_perfil is null then
    raise exception 'Faça login antes de criar o restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from public.perfis where id = v_perfil) then
    raise exception 'Complete seu cadastro antes de criar o restaurante.'
      using errcode = 'foreign_key_violation';
  end if;
  if length(btrim(coalesce(p_nome_salao,''))) < 2 then
    raise exception 'Dê um nome ao estabelecimento.'
      using errcode = 'check_violation';
  end if;
  if (select count(*) from public.vinculos
       where perfil_id = v_perfil and papel = 'dono') >= 10 then
    raise exception 'Você já tem 10 estabelecimentos. Fale com a gente para abrir mais.'
      using errcode = 'check_violation';
  end if;
  v_slug := coalesce(nullif(btrim(p_slug), ''), public.sugerir_slug(p_nome_salao));
  v_slug := public.virar_slug(v_slug);
  if not public.slug_disponivel(v_slug) then
    v_slug := public.sugerir_slug(v_slug);
  end if;
  insert into public.saloes (slug, nome, tipo, telefone, whatsapp, status)
  values (v_slug, btrim(p_nome_salao),
          coalesce(nullif(p_tipo,''), 'salao'),
          p_telefone, p_telefone, 'ativo')
  returning id into v_salao;
  insert into public.assinaturas
    (salao_id, plano, status, trial_ate, origem, indicado_por)
  values (v_salao, 'trial', 'trial',
          (now() at time zone coalesce((select s.fuso from public.saloes s where s.id = v_salao),
                                       'America/Sao_Paulo'))::date + v_dias,
          p_origem, p_indicado_por);
  insert into public.vinculos (perfil_id, salao_id, papel, status)
  values (v_perfil, v_salao, 'dono', 'ativo');
  insert into public.profissionais (salao_id, perfil_id, nome, comissao_pct)
  select v_salao, v_perfil, p.nome, 100 from public.perfis p where p.id = v_perfil;
  if p_documento is not null and btrim(p_documento) <> '' then
    insert into public.documentos_cobranca (salao_id, documento)
    values (v_salao, regexp_replace(p_documento, '\D', '', 'g'));
  end if;
  return query select v_salao, v_slug;
end $$;
revoke all on function public.criar_salao(text,text,text,text,text,text,text) from public;
grant execute on function public.criar_salao(text,text,text,text,text,text,text)
  to authenticated;

alter table public.servicos add column if not exists ficha jsonb;
do $$ begin
  alter table public.servicos add constraint servicos_ficha_formato
    check (ficha is null or (jsonb_typeof(ficha) = 'object'
                             and octet_length(ficha::text) <= 16000));
exception when duplicate_object then null; end $$;
create or replace function public.ficha_texto(p jsonb, p_max int)
returns text language sql immutable set search_path = public as $$
  select nullif(left(btrim(p #>> '{}'), p_max), '')
   where p is not null and jsonb_typeof(p) = 'string'
$$;
create or replace function public.ficha_limpa(p jsonb)
returns jsonb language plpgsql immutable set search_path = public as $$
declare
  r jsonb := '{}'::jsonb;
  v text;
  lista jsonb;
  item jsonb;
  k text;
  maximo int;
begin
  if p is null or jsonb_typeof(p) <> 'object' then return null; end if;
  foreach k in array array['explicacao','naoInclui','dura','manutencao',
                           'cuidadosAntes','cuidadosDepois'] loop
    maximo := case k when 'explicacao' then 1200
                     when 'dura' then 40 when 'manutencao' then 40
                     else 500 end;
    v := public.ficha_texto(p -> k, maximo);
    if v is not null then r := r || jsonb_build_object(k, v); end if;
  end loop;
  lista := '[]'::jsonb;
  if jsonb_typeof(p -> 'inclui') = 'array' then
    for item in select x from jsonb_array_elements(p -> 'inclui') x loop
      v := public.ficha_texto(item, 120);
      if v is not null and jsonb_array_length(lista) < 15 then
        lista := lista || to_jsonb(v);
      end if;
    end loop;
  end if;
  if jsonb_array_length(lista) > 0 then r := r || jsonb_build_object('inclui', lista); end if;
  lista := '[]'::jsonb;
  if jsonb_typeof(p -> 'duvidas') = 'array' then
    for item in select x from jsonb_array_elements(p -> 'duvidas') x loop
      if jsonb_typeof(item) = 'object'
         and public.ficha_texto(item -> 'p', 150) is not null
         and public.ficha_texto(item -> 'r', 600) is not null
         and jsonb_array_length(lista) < 8 then
        lista := lista || jsonb_build_object('p', public.ficha_texto(item -> 'p', 150),
                                             'r', public.ficha_texto(item -> 'r', 600));
      end if;
    end loop;
  end if;
  if jsonb_array_length(lista) > 0 then r := r || jsonb_build_object('duvidas', lista); end if;
  v := public.ficha_texto(p -> 'compararCom', 40);
  if v ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    r := r || jsonb_build_object('compararCom', lower(v));
  end if;
  if r = '{}'::jsonb then return null; end if;
  return r;
end $$;
create or replace function public.tg_servico_ficha()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.ficha := public.ficha_limpa(new.ficha);
  if new.ficha ? 'compararCom' and (
       (new.ficha->>'compararCom')::uuid = new.id
       or not exists (select 1 from public.servicos s
                       where s.id = (new.ficha->>'compararCom')::uuid
                         and s.salao_id = new.salao_id)) then
    new.ficha := nullif(new.ficha - 'compararCom', '{}'::jsonb);
  end if;
  return new;
end $$;
drop trigger if exists tg_servico_ficha on public.servicos;
create trigger tg_servico_ficha before insert or update of ficha on public.servicos
  for each row execute function public.tg_servico_ficha();
create or replace function public.fichas_dos_servicos(p_slug text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(v.id, v.ficha), '{}'::jsonb)
    from public.servicos v
    join public.saloes s on s.id = v.salao_id
   where s.slug = p_slug and s.status = 'ativo'
     and v.ativo and v.aceita_online and v.ficha is not null
$$;
revoke all on function public.ficha_texto(jsonb, int) from public, anon, authenticated;
revoke all on function public.ficha_limpa(jsonb) from public, anon, authenticated;
revoke all on function public.tg_servico_ficha() from public, anon, authenticated;
revoke all on function public.fichas_dos_servicos(text) from public;
grant execute on function public.fichas_dos_servicos(text) to anon, authenticated;

create or replace function public.duvidas_limpas(p jsonb)
returns jsonb language sql immutable set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('p', x.p, 'r', x.r) order by x.n), '[]'::jsonb)
    from (
      select n,
             nullif(left(btrim(e ->> 'p'), 150), '')  as p,
             nullif(left(btrim(e ->> 'r'), 2000), '') as r
        from jsonb_array_elements(case when jsonb_typeof(p) = 'array' then p
                                       else '[]'::jsonb end) with ordinality as t(e, n)
       where jsonb_typeof(e) = 'object'
         and jsonb_typeof(e -> 'p') = 'string'
         and jsonb_typeof(e -> 'r') = 'string'
         and nullif(btrim(e ->> 'p'), '') is not null
         and nullif(btrim(e ->> 'r'), '') is not null
       order by n
       limit 20
    ) x
$$;
create or replace function public.duvidas_da_casa(p_slug text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('duvidas',
    coalesce((select public.duvidas_limpas(s.cfg -> 'duvidas')
                from public.saloes s
               where s.slug = p_slug and s.status = 'ativo'), '[]'::jsonb))
$$;
revoke all on function public.duvidas_limpas(jsonb) from public, anon, authenticated;
revoke all on function public.duvidas_da_casa(text) from public;
grant execute on function public.duvidas_da_casa(text) to anon, authenticated;

alter table public.saloes alter column tipo set default 'restaurante';
create or replace function public.saloes_so_restaurante()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.tipo := 'restaurante';
  return new;
end $$;
drop trigger if exists saloes_so_restaurante on public.saloes;
create trigger saloes_so_restaurante
  before insert or update of tipo on public.saloes
  for each row execute function public.saloes_so_restaurante();
update public.saloes set tipo = 'restaurante' where tipo is distinct from 'restaurante';

alter table public.pedidos
  add column if not exists comanda_id uuid references public.comandas(id) on delete set null;
alter table public.pedidos
  add column if not exists venda_erro text;
create or replace function public.pedido_vira_venda(p_pedido uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  p       public.pedidos%rowtype;
  v_cli   uuid;
  v_com   uuid;
  v_total numeric;
begin
  select * into p from public.pedidos where id = p_pedido for update;
  if p.id is null or p.status <> 'entregue' or p.comanda_id is not null then
    return p.comanda_id;
  end if;
  v_cli := p.cliente_id;
  if v_cli is null then
    begin
      v_cli := public.ficha_do_cliente(p.salao_id, p.nome, p.telefone);
    exception when others then
      v_cli := null;
    end;
  end if;
  if v_cli is null then
    update public.pedidos
       set venda_erro = 'Não deu para criar a ficha do cliente; a venda não entrou no caixa.'
     where id = p.id;
    return null;
  end if;
  insert into public.comandas (salao_id, cliente_id, status, acrescimo)
       values (p.salao_id, v_cli, 'aberta', coalesce(p.taxa_entrega, 0))
    returning id into v_com;
  insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit)
  select v_com, 'produto', i.produto_id, i.nome, i.quantidade, i.preco
    from public.pedido_itens i
   where i.pedido_id = p.id
   order by i.ordem;
  select t.total into v_total from public.comandas_totais t where t.id = v_com;
  if coalesce(v_total, 0) > 0 then
    insert into public.pagamentos (comanda_id, forma, valor)
         values (v_com, case p.pagamento when 'cartao' then 'credito' else p.pagamento end,
                 round(v_total, 2));
  end if;
  update public.comandas set status = 'fechada', fechada_em = coalesce(p.entregue_em, now())
   where id = v_com;
  update public.pedidos
     set comanda_id = v_com, venda_erro = null,
         cliente_id = coalesce(cliente_id, v_cli)
   where id = p.id;
  return v_com;
end $$;
revoke all on function public.pedido_vira_venda(uuid) from public, anon, authenticated;
create or replace function public.pedido_entregue_vira_venda()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  begin
    perform public.pedido_vira_venda(new.id);
  exception when others then
    update public.pedidos set venda_erro = left('A venda não entrou no caixa: ' || sqlerrm, 300)
     where id = new.id;
  end;
  return null;
end $$;
drop trigger if exists pedido_entregue_vira_venda on public.pedidos;
create trigger pedido_entregue_vira_venda
  after update of status on public.pedidos
  for each row
  when (new.status = 'entregue' and old.status is distinct from 'entregue')
  execute function public.pedido_entregue_vira_venda();

update public.planos set
  nome = 'Grátis', preco_mes = 0, ordem = 0, ativo = true,
  recursos = recursos || jsonb_build_object(
    'loja', true, 'max_produtos', 40, 'pedidos_mes', 50, 'max_clientes', 300,
    'caixa', false, 'relatorios', false, 'cupons', false, 'pacotes', false,
    'aparencia', false, 'crediario', false,
    'mensagens_mes', 0, 'lembrete_whatsapp', false)
 where codigo = 'gratuito';
update public.planos set
  nome = 'Essencial', preco_mes = 129.90, ordem = 2, ativo = true,
  recursos = (recursos - 'pedidos_mes') || jsonb_build_object(
    'loja', true, 'max_produtos', 1000, 'max_clientes', 20000,
    'caixa', true, 'relatorios', true, 'cupons', true, 'pacotes', false,
    'aparencia', true, 'crediario', false,
    'mensagens_mes', 0, 'lembrete_whatsapp', false)
 where codigo = 'individual';
update public.planos set
  nome = 'Profissional', preco_mes = 147.00, ordem = 3, ativo = true,
  recursos = (recursos - 'pedidos_mes') || jsonb_build_object(
    'loja', true, 'max_produtos', 1000, 'max_clientes', 20000,
    'caixa', true, 'relatorios', true, 'cupons', true, 'pacotes', false,
    'aparencia', true, 'crediario', true,
    'mensagens_mes', 1000, 'lembrete_whatsapp', true)
 where codigo = 'time';
update public.planos e
   set recursos = e.recursos || (t.recursos - 'mensagens_mes' - 'lembrete_whatsapp' - 'crediario')
  from public.planos t
 where e.codigo = 'individual' and t.codigo = 'time';
update public.planos set ativo = false
 where codigo in ('basico', 'duo', 'equipe', 'salao');
create or replace function public.pedidos_limite_do_plano()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_teto int; v_feitos int; v_inicio timestamptz; v_fuso text;
begin
  v_teto := public.recurso_num(new.salao_id, 'pedidos_mes');
  if v_teto is null then return new; end if;
  select coalesce(fuso, 'America/Sao_Paulo') into v_fuso from public.saloes where id = new.salao_id;
  v_inicio := date_trunc('month', now() at time zone v_fuso) at time zone v_fuso;
  select count(*) into v_feitos from public.pedidos
   where salao_id = new.salao_id and criado_em >= v_inicio;
  if v_feitos >= v_teto then
    raise exception 'Este restaurante chegou ao limite de pedidos pelo link neste mês. Faça o pedido pelo WhatsApp do restaurante.'
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
drop trigger if exists pedidos_limite_do_plano on public.pedidos;
create trigger pedidos_limite_do_plano
  before insert on public.pedidos
  for each row execute function public.pedidos_limite_do_plano();

create table if not exists public.produto_grupos (
  id          uuid primary key default gen_random_uuid(),
  salao_id    uuid not null references public.saloes(id) on delete cascade,
  produto_id  uuid not null references public.produtos(id) on delete cascade,
  nome        text not null check (length(btrim(nome)) between 1 and 60),
  min         smallint not null default 0 check (min between 0 and 20),
  max         smallint not null default 1 check (max between 1 and 20),
  regra       text not null default 'soma' check (regra in ('soma', 'maior', 'media')),
  ordem       smallint not null default 1,
  check (min <= max)
);
create index if not exists ix_grupo_produto on public.produto_grupos(produto_id, ordem);
create table if not exists public.produto_opcoes (
  id        uuid primary key default gen_random_uuid(),
  grupo_id  uuid not null references public.produto_grupos(id) on delete cascade,
  salao_id  uuid not null references public.saloes(id) on delete cascade,
  nome      text not null check (length(btrim(nome)) between 1 and 60),
  preco     numeric(10,2) not null default 0 check (preco >= 0),
  ativo     boolean not null default true,
  ordem     smallint not null default 1
);
create index if not exists ix_opcao_grupo on public.produto_opcoes(grupo_id, ordem);
alter table public.produto_grupos enable row level security;
alter table public.produto_grupos force row level security;
alter table public.produto_opcoes enable row level security;
alter table public.produto_opcoes force row level security;
revoke all on public.produto_grupos from public, anon, authenticated;
revoke all on public.produto_opcoes from public, anon, authenticated;
alter table public.pedido_itens add column if not exists opcoes jsonb;
create or replace function public.grupos_do_produto(p_produto uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', g.id, 'nome', g.nome, 'min', g.min, 'max', g.max, 'regra', g.regra,
           'opcoes', coalesce((select jsonb_agg(jsonb_build_object(
                         'id', o.id, 'nome', o.nome, 'preco', o.preco, 'ativo', o.ativo)
                         order by o.ordem, o.nome)
                       from public.produto_opcoes o where o.grupo_id = g.id), '[]'::jsonb))
         order by g.ordem, g.nome), '[]'::jsonb)
    from public.produto_grupos g
   where g.produto_id = p_produto
$$;
create or replace function public.opcoes_do_produto(p_produto uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_salao uuid;
begin
  select salao_id into v_salao from public.produtos where id = p_produto;
  if v_salao is null or not public.e_equipe(v_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  return public.grupos_do_produto(p_produto);
end $$;
create or replace function public.salvar_opcoes_do_produto(p_produto uuid, p_grupos jsonb)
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
    insert into public.produto_grupos (id, salao_id, produto_id, nome, min, max, regra, ordem)
    values (coalesce(nullif(g->>'id', '')::uuid, gen_random_uuid()), v_salao, p_produto, v_nome,
            v_min, v_max,
            case when g->>'regra' in ('soma', 'maior', 'media') then g->>'regra' else 'soma' end,
            v_og)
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
  return public.grupos_do_produto(p_produto);
end $$;
create or replace function public.opcoes_da_casa(p_slug text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(pr.id, public.grupos_do_produto(pr.id)), '{}'::jsonb)
    from public.saloes s
    join public.produtos pr on pr.salao_id = s.id and pr.ativo and pr.venda_online
   where s.slug = p_slug and s.status = 'ativo'
     and exists (select 1 from public.produto_grupos g where g.produto_id = pr.id)
$$;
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
  if exists (select 1 from unnest(v_ids) i
              where not exists (select 1 from public.produto_opcoes o
                                  join public.produto_grupos gg on gg.id = o.grupo_id
                                 where o.id = i and gg.produto_id = p_produto and o.ativo)) then
    raise exception 'Uma das opções escolhidas não está mais disponível. Confira o pedido.'
      using errcode = 'check_violation';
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
revoke all on function public.grupos_do_produto(uuid) from public, anon, authenticated;
revoke all on function public.opcoes_do_produto(uuid) from public, anon;
grant execute on function public.opcoes_do_produto(uuid) to authenticated;
revoke all on function public.salvar_opcoes_do_produto(uuid, jsonb) from public, anon;
grant execute on function public.salvar_opcoes_do_produto(uuid, jsonb) to authenticated;
revoke all on function public.opcoes_da_casa(text) from public;
grant execute on function public.opcoes_da_casa(text) to anon, authenticated;
revoke all on function public.preco_com_opcoes(uuid, numeric, jsonb) from public, anon, authenticated;

alter table public.pedidos add column if not exists cupom_codigo text;
alter table public.pedidos add column if not exists desconto numeric(10,2) not null default 0
  check (desconto >= 0);
alter table public.cupom_usos add column if not exists pedido_id uuid
  references public.pedidos(id) on delete cascade;
create or replace function public.cupom_vale_pedido()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.vale_produtos := true;
  return new;
end $$;
drop trigger if exists cupom_vale_pedido on public.cupons;
create trigger cupom_vale_pedido before insert or update on public.cupons
  for each row execute function public.cupom_vale_pedido();
update public.cupons set vale_produtos = true where not vale_produtos;
create or replace function public.cupom_do_pedido(
  p_salao uuid, p_codigo text, p_subtotal numeric, p_tel text, p_travar boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c      public.cupons%rowtype;
  v_cod  text := upper(regexp_replace(coalesce(p_codigo, ''), '\s', '', 'g'));
  v_tel  text := nullif(public.telefone_nacional(p_tel), '');
  v_hoje date;
  v_usos int;
  v_desc numeric(10,2);
begin
  if not coalesce(public.recurso_bool(p_salao, 'cupons'), false) then
    return jsonb_build_object('motivo', 'Este restaurante não está aceitando cupons agora.');
  end if;
  if v_cod = '' then
    return jsonb_build_object('motivo', 'Digite o código do cupom.');
  end if;
  select * into c from public.cupons x where x.salao_id = p_salao and x.codigo = v_cod and x.ativo;
  if not found then
    return jsonb_build_object('motivo', 'Cupom não encontrado. Confira as letras e os números.');
  end if;
  if p_travar then perform 1 from public.cupons x where x.id = c.id for update; end if;
  select (now() at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date into v_hoje
    from public.saloes s where s.id = p_salao;
  if c.inicio is not null and v_hoje < c.inicio then
    return jsonb_build_object('motivo', 'Este cupom começa a valer em ' || to_char(c.inicio, 'DD/MM/YYYY') || '.');
  end if;
  if c.fim is not null and v_hoje > c.fim then
    return jsonb_build_object('motivo', 'Este cupom venceu em ' || to_char(c.fim, 'DD/MM/YYYY') || '.');
  end if;
  if c.limite_total is not null then
    select count(*) into v_usos from public.cupom_usos u
      left join public.pedidos pe on pe.id = u.pedido_id
     where u.cupom_id = c.id and (u.pedido_id is null or pe.status <> 'cancelado');
    if v_usos >= c.limite_total then
      return jsonb_build_object('motivo', 'Este cupom já foi usado o máximo de vezes.');
    end if;
  end if;
  if c.um_por_cliente and v_tel is not null and exists (
       select 1 from public.cupom_usos u left join public.pedidos pe on pe.id = u.pedido_id
        where u.cupom_id = c.id and u.telefone = v_tel
          and (u.pedido_id is null or pe.status <> 'cancelado')) then
    return jsonb_build_object('motivo', 'Você já usou este cupom.');
  end if;
  if coalesce(p_subtotal, 0) <= 0 then
    return jsonb_build_object('motivo', 'Escolha os itens antes de usar o cupom.');
  end if;
  v_desc := case when c.tipo = 'pct' then round(p_subtotal * c.valor / 100, 2)
                 else least(c.valor, p_subtotal) end;
  return jsonb_build_object('cupom_id', c.id, 'codigo', c.codigo, 'desconto', v_desc,
    'rotulo', case when c.tipo = 'pct'
                then replace(trim(trailing '.' from trim(trailing '0' from c.valor::text)), '.', ',') || '%'
                else 'R$ ' || replace(to_char(c.valor, 'FM999999990.00'), '.', ',') end,
    'motivo', null);
end $$;
create or replace function public.cupom_do_pedido_previa(p_slug text, p_codigo text, p_subtotal numeric)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_salao uuid; r jsonb;
begin
  select id into v_salao from public.saloes where slug = p_slug and status = 'ativo';
  if v_salao is null then return jsonb_build_object('motivo', 'Estabelecimento não encontrado.'); end if;
  r := public.cupom_do_pedido(v_salao, p_codigo, p_subtotal, null, false);
  return r - 'cupom_id';
end $$;
create or replace function public.casa_tem_cupom(p_slug text)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(public.recurso_bool(s.id, 'cupons'), false) and exists (
           select 1 from public.cupons c
            where c.salao_id = s.id and c.ativo
              and (c.fim is null or c.fim >= (now() at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date))
    from public.saloes s where s.slug = p_slug and s.status = 'ativo'
$$;
create or replace function public.pedido_vira_venda(p_pedido uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  p       public.pedidos%rowtype;
  v_cli   uuid;
  v_com   uuid;
  v_total numeric;
begin
  select * into p from public.pedidos where id = p_pedido for update;
  if p.id is null or p.status <> 'entregue' or p.comanda_id is not null then
    return p.comanda_id;
  end if;
  v_cli := p.cliente_id;
  if v_cli is null then
    begin
      v_cli := public.ficha_do_cliente(p.salao_id, p.nome, p.telefone);
    exception when others then
      v_cli := null;
    end;
  end if;
  if v_cli is null then
    update public.pedidos
       set venda_erro = 'Não deu para criar a ficha do cliente; a venda não entrou no caixa.'
     where id = p.id;
    return null;
  end if;
  insert into public.comandas (salao_id, cliente_id, status, acrescimo, desconto, desconto_motivo)
       values (p.salao_id, v_cli, 'aberta', coalesce(p.taxa_entrega, 0), coalesce(p.desconto, 0),
               case when coalesce(p.desconto, 0) > 0 then 'Cupom ' || coalesce(p.cupom_codigo, '') end)
    returning id into v_com;
  insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit)
  select v_com, 'produto', i.produto_id, i.nome, i.quantidade, i.preco
    from public.pedido_itens i
   where i.pedido_id = p.id
   order by i.ordem;
  select t.total into v_total from public.comandas_totais t where t.id = v_com;
  if coalesce(v_total, 0) > 0 then
    insert into public.pagamentos (comanda_id, forma, valor)
         values (v_com, case p.pagamento when 'cartao' then 'credito' else p.pagamento end,
                 round(v_total, 2));
  end if;
  update public.comandas set status = 'fechada', fechada_em = coalesce(p.entregue_em, now())
   where id = v_com;
  update public.pedidos
     set comanda_id = v_com, venda_erro = null,
         cliente_id = coalesce(cliente_id, v_cli)
   where id = p.id;
  return v_com;
end $$;
create or replace function public.fazer_pedido(p_slug text, p_pedido jsonb)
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
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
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
  if not (c->>'aceitando')::boolean then
    raise exception 'O % não está recebendo pedidos agora.', s.nome
      using errcode = 'check_violation';
  end if;
  if not public.aberto_agora(s.id) then
    raise exception 'O % está fechado agora. Os pedidos voltam quando abrir.', s.nome
      using errcode = 'check_violation';
  end if;
  v_nome := nullif(left(btrim(coalesce(p_pedido->>'nome', '')), 80), '');
  v_tel  := public.so_digitos(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  if v_tel is null or length(v_tel) < 10 or length(v_tel) > 13 then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
  if not (c->>v_modo)::boolean then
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
        raise exception 'O % não entrega no bairro %.', s.nome, v_end->>'bairro'
          using errcode = 'check_violation';
      end if;
      v_end := v_end || jsonb_build_object('bairro', v_bairro);
    else
      v_taxa := (c->>'taxaPadrao')::numeric;
    end if;
  end if;
  v_pag := p_pedido->>'pagamento';
  if v_pag is null or not (c->'pagamentos') ? v_pag then
    raise exception 'Escolha como vai pagar.' using errcode = 'check_violation';
  end if;
  v_obs := nullif(left(btrim(coalesce(p_pedido->>'observacao', '')), 300), '');
  if jsonb_typeof(p_pedido->'itens') <> 'array' or jsonb_array_length(p_pedido->'itens') = 0 then
    raise exception 'O pedido está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_pedido->'itens') > 50 then
    raise exception 'Itens demais num pedido só.' using errcode = 'check_violation';
  end if;
  if (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.telefone = v_tel and p.status = 'recebido') >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    select pr2.id, pr2.nome, pr2.preco, pr2.preco_visivel into pr
      from public.produtos pr2
     where pr2.id::text = coalesce(v_item->>'produto', '') and pr2.salao_id = s.id
       and pr2.ativo and pr2.venda_online;
    if pr.id is null then
      raise exception 'Um dos itens saiu do cardápio. Confira o pedido.'
        using errcode = 'check_violation';
    end if;
    if not pr.preco_visivel then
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
  if v_subtotal < (c->>'minimo')::numeric then
    raise exception 'O pedido mínimo é de %.', public.reais((c->>'minimo')::numeric)
      using errcode = 'check_violation';
  end if;
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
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
  begin
    v_cliente := public.ficha_do_cliente(s.id, v_nome, v_tel);
  exception when others then
    v_cliente := null;
  end;
  v_numero := public.proximo_numero(s.id, 'pedido');
  insert into public.pedidos
    (salao_id, numero, cliente_id, nome, telefone, tipo_entrega, endereco, bairro,
     subtotal, taxa_entrega, total, pagamento, troco_para, observacao, cupom_codigo, desconto)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' end, v_desc)
  returning id, token into v_pedido, v_token;
  if v_cupom is not null then
    insert into public.cupom_usos (cupom_id, salao_id, origem, telefone, desconto, pedido_id)
         values ((v_cupom->>'cupom_id')::uuid, s.id, 'produtos',
                 nullif(public.telefone_nacional(v_tel), ''), v_desc, v_pedido);
  end if;
  for v_item in select value from jsonb_array_elements(v_linhas) loop
    v_ordem := v_ordem + 1;
    insert into public.pedido_itens (pedido_id, produto_id, nome, preco, quantidade, observacao, ordem, opcoes)
    values (v_pedido, (v_item->>'produto')::uuid, v_item->>'nome', (v_item->>'preco')::numeric,
            (v_item->>'quantidade')::int, v_item->>'observacao', v_ordem,
            case when jsonb_typeof(v_item->'opcoes') = 'array' then v_item->'opcoes' end);
  end loop;
  if (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;
  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'status', 'recebido');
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
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;
revoke all on function public.cupom_do_pedido(uuid, text, numeric, text, boolean) from public, anon, authenticated;
revoke all on function public.cupom_do_pedido_previa(text, text, numeric) from public;
grant execute on function public.cupom_do_pedido_previa(text, text, numeric) to anon, authenticated;
revoke all on function public.casa_tem_cupom(text) from public;
grant execute on function public.casa_tem_cupom(text) to anon, authenticated;
revoke all on function public.pedido_vira_venda(uuid) from public, anon, authenticated;
revoke all on function public.fazer_pedido(text, jsonb) from public;
grant execute on function public.fazer_pedido(text, jsonb) to anon, authenticated;
revoke all on function public.pedidos_da_loja(uuid, int) from public, anon;
grant execute on function public.pedidos_da_loja(uuid, int) to authenticated;

create or replace function public.marcar_esgotado(p_produto uuid, p_esgotado boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_salao uuid;
begin
  select salao_id into v_salao from public.produtos where id = p_produto;
  if v_salao is null or not public.e_equipe(v_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  update public.produtos set ativo = not coalesce(p_esgotado, false) where id = p_produto;
  return jsonb_build_object('ok', true, 'ativo', not coalesce(p_esgotado, false));
end $$;
revoke all on function public.marcar_esgotado(uuid, boolean) from public, anon;
grant execute on function public.marcar_esgotado(uuid, boolean) to authenticated;

alter table public.pedidos add column if not exists origem text not null default 'link';
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'pedidos_origem_check') then
    alter table public.pedidos add constraint pedidos_origem_check
      check (origem in ('link', 'telefone', 'balcao', 'mesa'));
  end if;
end $$;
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
  v_tel  := public.so_digitos(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  if (v_link or v_tel is not null) and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');
  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
  if v_link and not (c->>v_modo)::boolean then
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
        if v_link then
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
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;
  v_pag := p_pedido->>'pagamento';
  if v_pag is null or (v_link and not (c->'pagamentos') ? v_pag)
     or v_pag not in ('pix', 'dinheiro', 'cartao') then
    raise exception 'Escolha como vai pagar.' using errcode = 'check_violation';
  end if;
  v_obs := nullif(left(btrim(coalesce(p_pedido->>'observacao', '')), 300), '');
  if jsonb_typeof(p_pedido->'itens') <> 'array' or jsonb_array_length(p_pedido->'itens') = 0 then
    raise exception 'O pedido está vazio.' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_pedido->'itens') > 50 then
    raise exception 'Itens demais num pedido só.' using errcode = 'check_violation';
  end if;
  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.telefone = v_tel and p.status = 'recebido') >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    select pr2.id, pr2.nome, pr2.preco, pr2.preco_visivel into pr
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
  if v_link and v_subtotal < (c->>'minimo')::numeric then
    raise exception 'O pedido mínimo é de %.', public.reais((c->>'minimo')::numeric)
      using errcode = 'check_violation';
  end if;
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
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
     origem, status, aceito_em)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' end, v_desc,
          coalesce(p_origem, 'link'),
          case when v_link then 'recebido' else 'em_preparo' end,
          case when v_link then null else now() end)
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
  if v_link and (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;
  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'status', case when v_link then 'recebido' else 'em_preparo' end);
end $$;
create or replace function public.fazer_pedido(p_slug text, p_pedido jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_salao uuid;
begin
  select id into v_salao from public.saloes where slug = p_slug and status = 'ativo';
  if v_salao is null then
    raise exception 'Estabelecimento não encontrado.' using errcode = 'no_data_found';
  end if;
  return public.registrar_pedido(v_salao, p_pedido, 'link');
end $$;
create or replace function public.lancar_pedido(p_salao uuid, p_pedido jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_origem text := coalesce(nullif(p_pedido->>'origem', ''), 'balcao');
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  if v_origem not in ('telefone', 'balcao') then
    raise exception 'Origem de pedido desconhecida.' using errcode = 'check_violation';
  end if;
  return public.registrar_pedido(p_salao, p_pedido, v_origem);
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
             'origem', p.origem,
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;
create or replace function public.ficha_do_balcao(p_salao uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  select id into v from public.clientes
   where salao_id = p_salao and nome = 'Cliente do balcão' and telefone is null
   order by criado_em limit 1;
  if v is null then
    insert into public.clientes (salao_id, nome) values (p_salao, 'Cliente do balcão')
    returning id into v;
  end if;
  return v;
end $$;
revoke all on function public.ficha_do_balcao(uuid) from public, anon, authenticated;
create or replace function public.pedido_vira_venda(p_pedido uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  p       public.pedidos%rowtype;
  v_cli   uuid;
  v_com   uuid;
  v_total numeric;
begin
  select * into p from public.pedidos where id = p_pedido for update;
  if p.id is null or p.status <> 'entregue' or p.comanda_id is not null then
    return p.comanda_id;
  end if;
  v_cli := p.cliente_id;
  if v_cli is null then
    begin
      v_cli := public.ficha_do_cliente(p.salao_id, p.nome, p.telefone);
    exception when others then
      v_cli := null;
    end;
  end if;
  if v_cli is null and coalesce(p.telefone, '') = '' then
    v_cli := public.ficha_do_balcao(p.salao_id);
  end if;
  if v_cli is null then
    update public.pedidos
       set venda_erro = 'Não deu para criar a ficha do cliente; a venda não entrou no caixa.'
     where id = p.id;
    return null;
  end if;
  insert into public.comandas (salao_id, cliente_id, status, acrescimo, desconto, desconto_motivo)
       values (p.salao_id, v_cli, 'aberta', coalesce(p.taxa_entrega, 0), coalesce(p.desconto, 0),
               case when coalesce(p.desconto, 0) > 0 then 'Cupom ' || coalesce(p.cupom_codigo, '') end)
    returning id into v_com;
  insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit)
  select v_com, 'produto', i.produto_id, i.nome, i.quantidade, i.preco
    from public.pedido_itens i
   where i.pedido_id = p.id
   order by i.ordem;
  select t.total into v_total from public.comandas_totais t where t.id = v_com;
  if coalesce(v_total, 0) > 0 then
    insert into public.pagamentos (comanda_id, forma, valor)
         values (v_com, case p.pagamento when 'cartao' then 'credito' else p.pagamento end,
                 round(v_total, 2));
  end if;
  update public.comandas set status = 'fechada', fechada_em = coalesce(p.entregue_em, now())
   where id = v_com;
  update public.pedidos
     set comanda_id = v_com, venda_erro = null,
         cliente_id = coalesce(cliente_id, v_cli)
   where id = p.id;
  return v_com;
end $$;
revoke all on function public.pedido_vira_venda(uuid) from public, anon, authenticated;
revoke all on function public.registrar_pedido(uuid, jsonb, text) from public, anon, authenticated;
revoke all on function public.fazer_pedido(text, jsonb) from public;
grant execute on function public.fazer_pedido(text, jsonb) to anon, authenticated;
revoke all on function public.lancar_pedido(uuid, jsonb) from public, anon;
grant execute on function public.lancar_pedido(uuid, jsonb) to authenticated;
revoke all on function public.pedidos_da_loja(uuid, int) from public, anon;
grant execute on function public.pedidos_da_loja(uuid, int) to authenticated;

alter table public.pedidos add column if not exists mesa text;
alter table public.pedidos add column if not exists entregador text;
do $$
declare r record;
begin
  for r in select conname, pg_get_constraintdef(oid) as d from pg_constraint
            where conrelid = 'public.pedidos'::regclass and contype = 'c' loop
    if r.d like '%tipo_entrega%' or (r.d like '%pagamento%' and r.d like '%cartao%') then
      execute format('alter table public.pedidos drop constraint %I', r.conname);
    end if;
  end loop;
end $$;
alter table public.pedidos add constraint pedidos_tipo_entrega_check
  check (tipo_entrega in ('entrega', 'retirada', 'mesa'));
alter table public.pedidos add constraint pedidos_pagamento_check
  check (pagamento in ('pix', 'dinheiro', 'debito', 'credito', 'cartao', 'na_mesa'));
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
                             where x in ('pix','dinheiro','cartao')),
                           '["pix","dinheiro","cartao"]'::jsonb),
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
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
  v_tel  := public.so_digitos(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  if ((v_link and coalesce(p_pedido->>'entrega', '') <> 'mesa') or v_tel is not null)
     and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');
  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada', 'mesa') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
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
        if v_link then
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
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;
  v_pag := p_pedido->>'pagamento';
  if v_pag is null or v_pag not in ('pix', 'dinheiro', 'cartao', 'na_mesa')
     or (v_pag = 'na_mesa' and v_modo <> 'mesa')
     or (v_link and v_pag <> 'na_mesa' and not (c->'pagamentos') ? v_pag) then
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
       where p.salao_id = s.id and p.telefone = v_tel and p.status = 'recebido') >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    select pr2.id, pr2.nome, pr2.preco, pr2.preco_visivel into pr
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
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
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
     origem, status, aceito_em, mesa)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' when v_fid then 'FIDELIDADE' end, v_desc,
          coalesce(p_origem, 'link'),
          case when v_link then 'recebido' else 'em_preparo' end,
          case when v_link then null else now() end,
          case when v_modo = 'mesa' then v_mesa end)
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
  if v_link and (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;
  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'fidelidade', v_fid,
                            'status', case when v_link then 'recebido' else 'em_preparo' end);
end $$;
create or replace function public.pedido_vira_venda(p_pedido uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  p       public.pedidos%rowtype;
  v_cli   uuid;
  v_com   uuid;
  v_total numeric;
begin
  select * into p from public.pedidos where id = p_pedido for update;
  if p.id is null or p.status <> 'entregue' or p.comanda_id is not null then
    return p.comanda_id;
  end if;
  v_cli := p.cliente_id;
  if v_cli is null then
    begin
      v_cli := public.ficha_do_cliente(p.salao_id, p.nome, p.telefone);
    exception when others then
      v_cli := null;
    end;
  end if;
  if v_cli is null and coalesce(p.telefone, '') = '' then
    v_cli := public.ficha_do_balcao(p.salao_id);
  end if;
  if v_cli is null then
    update public.pedidos
       set venda_erro = 'Não deu para criar a ficha do cliente; a venda não entrou no caixa.'
     where id = p.id;
    return null;
  end if;
  insert into public.comandas (salao_id, cliente_id, status, acrescimo, desconto, desconto_motivo)
       values (p.salao_id, v_cli, 'aberta', coalesce(p.taxa_entrega, 0), coalesce(p.desconto, 0),
               case when coalesce(p.desconto, 0) > 0 then 'Cupom ' || coalesce(p.cupom_codigo, '') end)
    returning id into v_com;
  insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit)
  select v_com, 'produto', i.produto_id, i.nome, i.quantidade, i.preco
    from public.pedido_itens i
   where i.pedido_id = p.id
   order by i.ordem;
  select t.total into v_total from public.comandas_totais t where t.id = v_com;
  if coalesce(v_total, 0) > 0 then
    insert into public.pagamentos (comanda_id, forma, valor)
         values (v_com, case p.pagamento when 'cartao' then 'credito' when 'na_mesa' then 'nao_informado'
                                 else p.pagamento end,
                 round(v_total, 2));
  end if;
  update public.comandas set status = 'fechada', fechada_em = coalesce(p.entregue_em, now())
   where id = v_com;
  update public.pedidos
     set comanda_id = v_com, venda_erro = null,
         cliente_id = coalesce(cliente_id, v_cli)
   where id = p.id;
  return v_com;
end $$;
create or replace function public.definir_entregador(p_pedido uuid, p_nome text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  if v.tipo_entrega <> 'entrega' then
    raise exception 'Só pedido de entrega tem entregador.' using errcode = 'check_violation';
  end if;
  update public.pedidos set entregador = nullif(left(btrim(coalesce(p_nome, '')), 40), '') where id = v.id;
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.pagamento_da_mesa(p_pedido uuid, p_forma text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  if v.pagamento <> 'na_mesa' or v.status in ('entregue', 'cancelado') then
    raise exception 'Este pedido já tem a forma de pagamento.' using errcode = 'check_violation';
  end if;
  if p_forma not in ('pix', 'dinheiro', 'cartao') then
    raise exception 'Escolha Pix, dinheiro ou cartão.' using errcode = 'check_violation';
  end if;
  update public.pedidos set pagamento = p_forma where id = v.id;
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.acerto_entregadores(p_salao uuid, p_de date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_fuso text;
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão veem o acerto.' using errcode = 'insufficient_privilege';
  end if;
  select coalesce(fuso, 'America/Sao_Paulo') into v_fuso from public.saloes where id = p_salao;
  return coalesce((
    select jsonb_agg(jsonb_build_object('entregador', x.quem, 'entregas', x.n, 'taxas', x.taxas,
                                        'total', x.total) order by x.n desc, x.quem)
      from (select coalesce(p.entregador, 'Sem entregador') as quem, count(*) as n,
                   coalesce(sum(p.taxa_entrega), 0) as taxas, coalesce(sum(p.total), 0) as total
              from public.pedidos p
             where p.salao_id = p_salao and p.status = 'entregue' and p.tipo_entrega = 'entrega'
               and (p.entregue_em at time zone v_fuso)::date between p_de and p_ate
             group by 1) x), '[]'::jsonb);
end $$;
create or replace function public.pecas_pedido(p_pedido uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'nome',    split_part(btrim(p.nome), ' ', 1),
    'empresa', s.nome,
    'numero',  p.numero::text,
    'total',   public.reais(p.total),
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
    'cancelado_por', p.cancelado_por,
    'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                from public.pedido_itens i where i.pedido_id = p.id),
    'casa', s.nome, 'slug', s.slug, 'whatsapp', coalesce(s.whatsapp, s.telefone),
    'tempo', public.cfg_pedidos(s.id)->>'tempo')
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.token = p_token
$$;
create or replace function public.pedidos_da_casa(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.saloes; c jsonb;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
  if s.id is null then return jsonb_build_object('ligado', false); end if;
  c := public.cfg_pedidos(s.id);
  return (c - 'entregadores') || jsonb_build_object(
    'ligado', s.tipo = 'restaurante' and coalesce(public.recurso_bool(s.id, 'loja'), false),
    'aberto', (c->>'aceitando')::boolean and public.aberto_agora(s.id),
    'servicosTambem', coalesce(s.cfg->>'usaServicos', '') = 'true');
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
             'pagamento', p.pagamento, 'troco', p.troco_para,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;
revoke all on function public.cfg_pedidos(uuid) from public, anon, authenticated;
revoke all on function public.registrar_pedido(uuid, jsonb, text) from public, anon, authenticated;
revoke all on function public.pedido_vira_venda(uuid) from public, anon, authenticated;
revoke all on function public.pecas_pedido(uuid) from public, anon, authenticated;
revoke all on function public.meu_pedido(uuid) from public;
grant execute on function public.meu_pedido(uuid) to anon, authenticated;
revoke all on function public.pedidos_da_loja(uuid, int) from public, anon;
grant execute on function public.pedidos_da_loja(uuid, int) to authenticated;
revoke all on function public.definir_entregador(uuid, text) from public, anon;
grant execute on function public.definir_entregador(uuid, text) to authenticated;
revoke all on function public.pagamento_da_mesa(uuid, text) from public, anon;
grant execute on function public.pagamento_da_mesa(uuid, text) to authenticated;
revoke all on function public.acerto_entregadores(uuid, date, date) from public, anon;
grant execute on function public.acerto_entregadores(uuid, date, date) to authenticated;
revoke all on function public.pedidos_da_casa(text) from public;
grant execute on function public.pedidos_da_casa(text) to anon, authenticated;

do $$
declare r record;
begin
  for r in select conname from pg_constraint
            where conrelid = 'public.pedidos'::regclass and contype = 'c'
              and pg_get_constraintdef(oid) like '%pagamento%' and pg_get_constraintdef(oid) like '%cartao%' loop
    execute format('alter table public.pedidos drop constraint %I', r.conname);
  end loop;
end $$;
alter table public.pedidos add constraint pedidos_pagamento_check
  check (pagamento in ('pix', 'dinheiro', 'debito', 'credito', 'cartao', 'na_mesa'));
update public.saloes set cfg = jsonb_set(cfg, '{pedidos,pagamentos}',
  (select jsonb_agg(distinct y) from jsonb_array_elements_text(cfg->'pedidos'->'pagamentos') x,
          lateral unnest(case when x = 'cartao' then array['debito','credito'] else array[x] end) y))
 where jsonb_typeof(cfg->'pedidos'->'pagamentos') = 'array'
   and cfg->'pedidos'->'pagamentos' ? 'cartao';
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
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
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
  v_tel  := public.so_digitos(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  if ((v_link and coalesce(p_pedido->>'entrega', '') <> 'mesa') or v_tel is not null)
     and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');
  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada', 'mesa') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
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
        if v_link then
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
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;
  v_pag := p_pedido->>'pagamento';
  if v_pag is null or v_pag not in ('pix', 'dinheiro', 'debito', 'credito', 'cartao', 'na_mesa')
     or (v_pag = 'na_mesa' and v_modo <> 'mesa')
     or (v_link and v_pag <> 'na_mesa' and not (c->'pagamentos') ? v_pag) then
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
       where p.salao_id = s.id and p.telefone = v_tel and p.status = 'recebido') >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    select pr2.id, pr2.nome, pr2.preco, pr2.preco_visivel into pr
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
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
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
     origem, status, aceito_em, mesa)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' when v_fid then 'FIDELIDADE' end, v_desc,
          coalesce(p_origem, 'link'),
          case when v_link then 'recebido' else 'em_preparo' end,
          case when v_link then null else now() end,
          case when v_modo = 'mesa' then v_mesa end)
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
  if v_link and (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;
  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'fidelidade', v_fid,
                            'status', case when v_link then 'recebido' else 'em_preparo' end);
end $$;
create or replace function public.pedido_vira_venda(p_pedido uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  p       public.pedidos%rowtype;
  v_cli   uuid;
  v_com   uuid;
  v_total numeric;
begin
  select * into p from public.pedidos where id = p_pedido for update;
  if p.id is null or p.status <> 'entregue' or p.comanda_id is not null then
    return p.comanda_id;
  end if;
  v_cli := p.cliente_id;
  if v_cli is null then
    begin
      v_cli := public.ficha_do_cliente(p.salao_id, p.nome, p.telefone);
    exception when others then
      v_cli := null;
    end;
  end if;
  if v_cli is null and coalesce(p.telefone, '') = '' then
    v_cli := public.ficha_do_balcao(p.salao_id);
  end if;
  if v_cli is null then
    update public.pedidos
       set venda_erro = 'Não deu para criar a ficha do cliente; a venda não entrou no caixa.'
     where id = p.id;
    return null;
  end if;
  insert into public.comandas (salao_id, cliente_id, status, acrescimo, desconto, desconto_motivo)
       values (p.salao_id, v_cli, 'aberta', coalesce(p.taxa_entrega, 0), coalesce(p.desconto, 0),
               case when coalesce(p.desconto, 0) > 0 then 'Cupom ' || coalesce(p.cupom_codigo, '') end)
    returning id into v_com;
  insert into public.comanda_itens (comanda_id, tipo, produto_id, descricao, qtd, preco_unit)
  select v_com, 'produto', i.produto_id, i.nome, i.quantidade, i.preco
    from public.pedido_itens i
   where i.pedido_id = p.id
   order by i.ordem;
  select t.total into v_total from public.comandas_totais t where t.id = v_com;
  if coalesce(v_total, 0) > 0 then
    insert into public.pagamentos (comanda_id, forma, valor)
         values (v_com, case p.pagamento when 'cartao' then 'credito' when 'debito' then 'debito' when 'na_mesa' then 'nao_informado'
                                 else p.pagamento end,
                 round(v_total, 2));
  end if;
  update public.comandas set status = 'fechada', fechada_em = coalesce(p.entregue_em, now())
   where id = v_com;
  update public.pedidos
     set comanda_id = v_com, venda_erro = null,
         cliente_id = coalesce(cliente_id, v_cli)
   where id = p.id;
  return v_com;
end $$;
create or replace function public.pagamento_da_mesa(p_pedido uuid, p_forma text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  if v.pagamento <> 'na_mesa' or v.status in ('entregue', 'cancelado') then
    raise exception 'Este pedido já tem a forma de pagamento.' using errcode = 'check_violation';
  end if;
  if p_forma not in ('pix', 'dinheiro', 'debito', 'credito', 'cartao') then
    raise exception 'Escolha Pix, dinheiro, débito ou crédito.' using errcode = 'check_violation';
  end if;
  update public.pedidos set pagamento = p_forma where id = v.id;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.cfg_pedidos(uuid) from public, anon, authenticated;
revoke all on function public.registrar_pedido(uuid, jsonb, text) from public, anon, authenticated;
revoke all on function public.pedido_vira_venda(uuid) from public, anon, authenticated;
revoke all on function public.pagamento_da_mesa(uuid, text) from public, anon;
grant execute on function public.pagamento_da_mesa(uuid, text) to authenticated;

create table if not exists public.mesa_contas (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  mesa          text not null,
  aberta_em     timestamptz not null default now(),
  fechada_em    timestamptz,
  fechada_por   uuid references auth.users(id) on delete set null,
  pagamento     text,
  taxa_servico  numeric(10,2) not null default 0 check (taxa_servico >= 0),
  pessoas       int check (pessoas is null or pessoas between 1 and 50),
  total         numeric(10,2)
);
create unique index if not exists ux_conta_aberta on public.mesa_contas(salao_id, mesa) where fechada_em is null;
create index if not exists ix_conta_salao on public.mesa_contas(salao_id, aberta_em desc);
alter table public.mesa_contas enable row level security;
alter table public.mesa_contas force row level security;
revoke all on public.mesa_contas from public, anon, authenticated;
alter table public.pedidos add column if not exists conta_id uuid references public.mesa_contas(id) on delete set null;
alter table public.pedidos add column if not exists garcom_id uuid references auth.users(id) on delete set null;
alter table public.pedidos add column if not exists garcom_nome text;
alter table public.pedido_itens add column if not exists garcom_nome text;
create or replace function public.pedido_na_conta()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.tipo_entrega = 'mesa' and new.conta_id is null and coalesce(new.mesa, '') <> '' then
    select id into new.conta_id from public.mesa_contas
     where salao_id = new.salao_id and mesa = new.mesa and fechada_em is null;
    if new.conta_id is null then
      insert into public.mesa_contas (salao_id, mesa) values (new.salao_id, new.mesa)
      returning id into new.conta_id;
    end if;
  end if;
  if coalesce(new.origem, 'link') <> 'link' and auth.uid() is not null and new.garcom_id is null then
    new.garcom_id := auth.uid();
    new.garcom_nome := coalesce((select nullif(btrim(split_part(pf.nome, ' ', 1)), '') from public.perfis pf where pf.id = auth.uid()),
                                'Equipe');
  end if;
  return new;
end $$;
drop trigger if exists pedido_na_conta on public.pedidos;
create trigger pedido_na_conta before insert on public.pedidos
  for each row execute function public.pedido_na_conta();
create or replace function public.item_com_garcom()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.garcom_nome is null then
    select garcom_nome into new.garcom_nome from public.pedidos where id = new.pedido_id;
  end if;
  return new;
end $$;
drop trigger if exists item_com_garcom on public.pedido_itens;
create trigger item_com_garcom before insert on public.pedido_itens
  for each row execute function public.item_com_garcom();
create or replace function public.pedido_entregue_vira_venda()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.conta_id is not null and exists (select 1 from public.mesa_contas c
                                          where c.id = new.conta_id and c.fechada_em is null) then
    return null;
  end if;
  begin
    perform public.pedido_vira_venda(new.id);
  exception when others then
    update public.pedidos set venda_erro = left('A venda não entrou no caixa: ' || sqlerrm, 300)
     where id = new.id;
  end;
  return null;
end $$;
create or replace function public.lancar_pedido(p_salao uuid, p_pedido jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_origem text := coalesce(nullif(p_pedido->>'origem', ''), 'balcao');
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  if v_origem not in ('telefone', 'balcao', 'mesa') then
    raise exception 'Origem de pedido desconhecida.' using errcode = 'check_violation';
  end if;
  return public.registrar_pedido(p_salao, p_pedido, v_origem);
end $$;
create or replace function public.conta_da_mesa(p_salao uuid, p_mesa text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c public.mesa_contas;
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  select * into c from public.mesa_contas where salao_id = p_salao and mesa = p_mesa and fechada_em is null;
  if c.id is null then return jsonb_build_object('aberta', false, 'mesa', p_mesa); end if;
  return jsonb_build_object(
    'aberta', true, 'id', c.id, 'mesa', c.mesa, 'abertaEm', c.aberta_em,
    'total', coalesce((select sum(p.total) from public.pedidos p where p.conta_id = c.id and p.status <> 'cancelado'), 0),
    'esperando', (select count(*) from public.pedidos p where p.conta_id = c.id and p.status = 'recebido'),
    'itens', coalesce((select jsonb_agg(jsonb_build_object(
        'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco, 'observacao', i.observacao,
        'garcom', coalesce(i.garcom_nome, case when p.origem = 'link' then 'Cliente (QR)' end),
        'status', p.status, 'pedido', p.numero, 'em', p.criado_em)
        order by p.criado_em, i.ordem)
      from public.pedidos p join public.pedido_itens i on i.pedido_id = p.id
     where p.conta_id = c.id and p.status <> 'cancelado'), '[]'::jsonb));
end $$;
create or replace function public.mesas_abertas(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'mesa', c.mesa, 'abertaEm', c.aberta_em,
      'total', coalesce((select sum(p.total) from public.pedidos p where p.conta_id = c.id and p.status <> 'cancelado'), 0),
      'itens', coalesce((select sum(i.quantidade) from public.pedidos p join public.pedido_itens i on i.pedido_id = p.id
                          where p.conta_id = c.id and p.status <> 'cancelado'), 0),
      'esperando', (select count(*) from public.pedidos p where p.conta_id = c.id and p.status = 'recebido'),
      'prontos', (select count(*) from public.pedidos p where p.conta_id = c.id and p.status = 'pronto')))
    from public.mesa_contas c where c.salao_id = p_salao and c.fechada_em is null), '[]'::jsonb);
end $$;
create or replace function public.fechar_conta_mesa(p_salao uuid, p_mesa text, p_forma text,
                                                    p_servico_pct numeric default 0, p_pessoas int default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c        public.mesa_contas;
  v_sub    numeric(10,2);
  v_serv   numeric(10,2);
  v_com    uuid;
  v_cli    uuid;
  p        record;
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  if p_forma not in ('pix', 'dinheiro', 'debito', 'credito') then
    raise exception 'Escolha Pix, dinheiro, débito ou crédito.' using errcode = 'check_violation';
  end if;
  if coalesce(p_servico_pct, 0) < 0 or coalesce(p_servico_pct, 0) > 20 then
    raise exception 'A taxa de serviço vai de 0 a 20%%.' using errcode = 'check_violation';
  end if;
  select * into c from public.mesa_contas
   where salao_id = p_salao and mesa = p_mesa and fechada_em is null for update;
  if c.id is null then
    raise exception 'A mesa % não tem conta aberta.', p_mesa using errcode = 'check_violation';
  end if;
  if exists (select 1 from public.pedidos where conta_id = c.id and status = 'recebido') then
    raise exception 'Há pedido desta mesa esperando "Aceitar". Aceite ou cancele antes de fechar.'
      using errcode = 'check_violation';
  end if;
  select coalesce(sum(total), 0) into v_sub from public.pedidos where conta_id = c.id and status <> 'cancelado';
  v_serv := round(v_sub * coalesce(p_servico_pct, 0) / 100, 2);
  update public.mesa_contas set fechada_em = now(), fechada_por = auth.uid(), pagamento = p_forma,
         taxa_servico = v_serv, pessoas = p_pessoas, total = v_sub + v_serv
   where id = c.id;
  update public.pedidos set pagamento = p_forma where conta_id = c.id and status <> 'cancelado';
  for p in select id, status from public.pedidos where conta_id = c.id and status <> 'cancelado' loop
    if p.status = 'entregue' then
      begin
        perform public.pedido_vira_venda(p.id);
      exception when others then
        update public.pedidos set venda_erro = left('A venda não entrou no caixa: ' || sqlerrm, 300) where id = p.id;
      end;
    else
      update public.pedidos set status = 'entregue', entregue_em = now() where id = p.id;
    end if;
  end loop;
  if v_serv > 0 then
    v_cli := public.ficha_do_balcao(p_salao);
    insert into public.comandas (salao_id, cliente_id, status) values (p_salao, v_cli, 'aberta') returning id into v_com;
    insert into public.comanda_itens (comanda_id, tipo, descricao, qtd, preco_unit)
         values (v_com, 'produto', 'Taxa de serviço (' || trim(to_char(p_servico_pct, 'FM990.##')) || '%) — Mesa ' || p_mesa, 1, v_serv);
    insert into public.pagamentos (comanda_id, forma, valor) values (v_com, p_forma, v_serv);
    update public.comandas set status = 'fechada', fechada_em = now() where id = v_com;
  end if;
  return jsonb_build_object('ok', true, 'subtotal', v_sub, 'servico', v_serv, 'total', v_sub + v_serv,
                            'porPessoa', case when coalesce(p_pessoas, 0) > 0
                                              then round((v_sub + v_serv) / p_pessoas, 2) end);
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
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco, 'garcom', i.garcom_nome,
                         'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;
revoke all on function public.pedido_na_conta() from public, anon, authenticated;
revoke all on function public.item_com_garcom() from public, anon, authenticated;
revoke all on function public.lancar_pedido(uuid, jsonb) from public, anon;
grant execute on function public.lancar_pedido(uuid, jsonb) to authenticated;
revoke all on function public.conta_da_mesa(uuid, text) from public, anon;
grant execute on function public.conta_da_mesa(uuid, text) to authenticated;
revoke all on function public.mesas_abertas(uuid) from public, anon;
grant execute on function public.mesas_abertas(uuid) to authenticated;
revoke all on function public.fechar_conta_mesa(uuid, text, text, numeric, int) from public, anon;
grant execute on function public.fechar_conta_mesa(uuid, text, text, numeric, int) to authenticated;
revoke all on function public.pedidos_da_loja(uuid, int) from public, anon;
grant execute on function public.pedidos_da_loja(uuid, int) to authenticated;

alter table public.produtos add column if not exists tempo_preparo smallint;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'produtos_tempo_preparo_faixa') then
    alter table public.produtos add constraint produtos_tempo_preparo_faixa
      check (tempo_preparo is null or tempo_preparo between 1 and 600);
  end if;
end $$;
alter table public.pedido_itens add column if not exists tempo_preparo smallint;
alter table public.pedido_itens add column if not exists pronto_em timestamptz;
create or replace function public.item_com_tempo()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.produto_id is not null then
    select p.tempo_preparo into new.tempo_preparo from public.produtos p where p.id = new.produto_id;
  else
    new.tempo_preparo := null;
  end if;
  new.pronto_em := null;
  return new;
end $$;
drop trigger if exists item_com_tempo on public.pedido_itens;
create trigger item_com_tempo before insert on public.pedido_itens
  for each row execute function public.item_com_tempo();
create or replace function public.minutos_na_cozinha(p_status text, p_aceito timestamptz)
returns int language sql stable set search_path = public as $$
  select case when p_status = 'em_preparo' and p_aceito is not null
              then greatest(0, floor(extract(epoch from now() - p_aceito) / 60))::int end
$$;
create or replace function public.item_atrasado(p_status text, p_aceito timestamptz, p_tempo int, p_pronto timestamptz)
returns boolean language sql stable set search_path = public as $$
  select coalesce(p_status = 'em_preparo' and p_pronto is null and p_tempo is not null
                  and p_aceito is not null and now() - p_aceito > make_interval(mins => p_tempo), false)
$$;
create or replace function public.marcar_item_pronto(p_item uuid, p_pronto boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_salao uuid; v_status text;
begin
  select p.salao_id, p.status into v_salao, v_status
    from public.pedido_itens i join public.pedidos p on p.id = i.pedido_id where i.id = p_item;
  if v_salao is null or not public.e_equipe(v_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  if v_status not in ('recebido', 'em_preparo') then
    raise exception 'Este pedido já saiu da cozinha.';
  end if;
  update public.pedido_itens
     set pronto_em = case when coalesce(p_pronto, true) then coalesce(pronto_em, now()) end
   where id = p_item;
  return jsonb_build_object('id', p_item, 'pronto', coalesce(p_pronto, true));
end $$;
create or replace function public.conta_da_mesa(p_salao uuid, p_mesa text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c public.mesa_contas;
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  select * into c from public.mesa_contas where salao_id = p_salao and mesa = p_mesa and fechada_em is null;
  if c.id is null then return jsonb_build_object('aberta', false, 'mesa', p_mesa); end if;
  return jsonb_build_object(
    'aberta', true, 'id', c.id, 'mesa', c.mesa, 'abertaEm', c.aberta_em,
    'total', coalesce((select sum(p.total) from public.pedidos p where p.conta_id = c.id and p.status <> 'cancelado'), 0),
    'esperando', (select count(*) from public.pedidos p where p.conta_id = c.id and p.status = 'recebido'),
    'atrasados', (select count(*) from public.pedidos p join public.pedido_itens i on i.pedido_id = p.id
                   where p.conta_id = c.id and public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em)),
    'itens', coalesce((select jsonb_agg(jsonb_build_object(
        'id', i.id, 'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco, 'observacao', i.observacao,
        'garcom', coalesce(i.garcom_nome, case when p.origem = 'link' then 'Cliente (QR)' end),
        'status', p.status, 'pedido', p.numero, 'em', p.criado_em,
        'tempo', i.tempo_preparo, 'pronto', i.pronto_em is not null,
        'minutos', case when i.pronto_em is null then public.minutos_na_cozinha(p.status, p.aceito_em) end,
        'atrasado', public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))
        order by p.criado_em, i.ordem)
      from public.pedidos p join public.pedido_itens i on i.pedido_id = p.id
     where p.conta_id = c.id and p.status <> 'cancelado'), '[]'::jsonb));
end $$;
create or replace function public.mesas_abertas(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'mesa', c.mesa, 'abertaEm', c.aberta_em,
      'total', coalesce((select sum(p.total) from public.pedidos p where p.conta_id = c.id and p.status <> 'cancelado'), 0),
      'itens', coalesce((select sum(i.quantidade) from public.pedidos p join public.pedido_itens i on i.pedido_id = p.id
                          where p.conta_id = c.id and p.status <> 'cancelado'), 0),
      'esperando', (select count(*) from public.pedidos p where p.conta_id = c.id and p.status = 'recebido'),
      'prontos', (select count(*) from public.pedidos p where p.conta_id = c.id and p.status = 'pronto'),
      'atrasados', (select count(*) from public.pedidos p join public.pedido_itens i on i.pedido_id = p.id
                     where p.conta_id = c.id and public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))))
    from public.mesa_contas c where c.salao_id = p_salao and c.fechada_em is null), '[]'::jsonb);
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
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
             'criado_em', p.criado_em, 'aceito_em', p.aceito_em,
             'saiu_em', p.saiu_em, 'pronto_em', p.pronto_em,
             'entregue_em', p.entregue_em, 'cancelado_em', p.cancelado_em,
             'minutos', public.minutos_na_cozinha(p.status, p.aceito_em),
             'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                         'id', i.id, 'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                         'garcom', i.garcom_nome, 'observacao', i.observacao,
                         'tempo', i.tempo_preparo, 'pronto', i.pronto_em is not null,
                         'atrasado', public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))
                         order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;
revoke all on function public.item_com_tempo() from public, anon, authenticated;
revoke all on function public.minutos_na_cozinha(text, timestamptz) from public, anon;
grant execute on function public.minutos_na_cozinha(text, timestamptz) to authenticated;
revoke all on function public.item_atrasado(text, timestamptz, int, timestamptz) from public, anon;
grant execute on function public.item_atrasado(text, timestamptz, int, timestamptz) to authenticated;
revoke all on function public.marcar_item_pronto(uuid, boolean) from public, anon;
grant execute on function public.marcar_item_pronto(uuid, boolean) to authenticated;
revoke all on function public.conta_da_mesa(uuid, text) from public, anon;
grant execute on function public.conta_da_mesa(uuid, text) to authenticated;
revoke all on function public.mesas_abertas(uuid) from public, anon;
grant execute on function public.mesas_abertas(uuid) to authenticated;
revoke all on function public.pedidos_da_loja(uuid, int) from public, anon;
grant execute on function public.pedidos_da_loja(uuid, int) to authenticated;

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
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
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
create or replace function public.pedidos_da_casa(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.saloes; c jsonb;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
  if s.id is null then return jsonb_build_object('ligado', false); end if;
  c := public.cfg_pedidos(s.id);
  return (c - 'entregadores' - 'motoboy') || jsonb_build_object(
    'ligado', s.tipo = 'restaurante' and coalesce(public.recurso_bool(s.id, 'loja'), false),
    'aberto', (c->>'aceitando')::boolean and public.aberto_agora(s.id),
    'servicosTambem', coalesce(s.cfg->>'usaServicos', '') = 'true');
end $$;
create or replace function public.contas_dos_entregadores(p_salao uuid, p_de date, p_ate date, p_nome text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_fuso text; m jsonb;
begin
  select coalesce(fuso, 'America/Sao_Paulo') into v_fuso from public.saloes where id = p_salao;
  m := public.cfg_pedidos(p_salao)->'motoboy';
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'entregador', x.quem, 'entregas', x.n, 'dias', x.dias,
             'taxas', x.taxas, 'total', x.total, 'dinheiro', x.dinheiro, 'troco', x.troco,
             'ganha', x.ganha, 'saldo', x.dinheiro - x.ganha)
           order by x.n desc, x.quem)
      from (select y.*,
                   case when y.quem = 'Sem entregador' then 0
                        else (case when m->>'modo' = 'fixo' then y.n * (m->>'valor')::numeric else y.taxas end)
                             + y.dias * (m->>'diaria')::numeric end as ganha
              from (select coalesce(p.entregador, 'Sem entregador') as quem, count(*) as n,
                           count(distinct (p.entregue_em at time zone v_fuso)::date) as dias,
                           coalesce(sum(p.taxa_entrega), 0) as taxas, coalesce(sum(p.total), 0) as total,
                           coalesce(sum(p.total) filter (where p.pagamento = 'dinheiro'), 0) as dinheiro,
                           coalesce(sum(p.troco_para - p.total) filter (where p.pagamento = 'dinheiro'
                                       and p.troco_para > p.total), 0) as troco
                      from public.pedidos p
                     where p.salao_id = p_salao and p.status = 'entregue' and p.tipo_entrega = 'entrega'
                       and (p.entregue_em at time zone v_fuso)::date between p_de and p_ate
                       and (p_nome is null or p.entregador = p_nome)
                     group by 1) y) x), '[]'::jsonb);
end $$;
create or replace function public.acerto_entregadores(p_salao uuid, p_de date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão veem o acerto.' using errcode = 'insufficient_privilege';
  end if;
  return public.contas_dos_entregadores(p_salao, p_de, p_ate, null);
end $$;
create table if not exists public.entregador_links (
  salao_id  uuid not null references public.saloes(id) on delete cascade,
  nome      text not null,
  token     uuid not null default gen_random_uuid() unique,
  criado_em timestamptz not null default now(),
  primary key (salao_id, nome)
);
alter table public.entregador_links enable row level security;
alter table public.entregador_links force row level security;
revoke all on public.entregador_links from anon, authenticated;
create or replace function public.link_do_entregador(p_salao uuid, p_nome text, p_novo boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := left(btrim(coalesce(p_nome, '')), 40); v_token uuid;
begin
  if not public.ve_agenda_toda(p_salao) then
    raise exception 'Só o balcão e a gestão mandam o link do entregador.' using errcode = 'insufficient_privilege';
  end if;
  if not (public.cfg_pedidos(p_salao)->'entregadores') ? v_nome then
    raise exception 'Ponha o entregador na lista (Entrega e pagamento) antes.' using errcode = 'check_violation';
  end if;
  insert into public.entregador_links (salao_id, nome) values (p_salao, v_nome)
  on conflict (salao_id, nome) do update
     set token = case when coalesce(p_novo, false) then gen_random_uuid() else entregador_links.token end,
         criado_em = case when coalesce(p_novo, false) then now() else entregador_links.criado_em end
  returning token into v_token;
  return jsonb_build_object('nome', v_nome, 'token', v_token);
end $$;
create or replace function public.entregador_do_link(p_token uuid)
returns public.entregador_links language sql stable security definer set search_path = public as $$
  select l.* from public.entregador_links l join public.saloes s on s.id = l.salao_id
   where l.token = p_token and s.status = 'ativo'
     and (public.cfg_pedidos(l.salao_id)->'entregadores') ? l.nome
$$;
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
create or replace function public.entregador_entregou(p_token uuid, p_pedido uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare l public.entregador_links; v public.pedidos;
begin
  l := public.entregador_do_link(p_token);
  if l.salao_id is null then
    raise exception 'Este link de entregador não vale mais. Peça outro ao restaurante.' using errcode = 'insufficient_privilege';
  end if;
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or v.salao_id <> l.salao_id or v.entregador is distinct from l.nome then
    raise exception 'Este pedido não está com você.' using errcode = 'insufficient_privilege';
  end if;
  if v.status <> 'saiu' then
    raise exception 'Este pedido não está mais a caminho.' using errcode = 'check_violation';
  end if;
  update public.pedidos set status = 'entregue', entregue_em = now() where id = v.id;
  update public.notificacoes set status = 'cancelado', motivo = 'o pedido mudou de etapa'
   where pedido_id = v.id and status = 'pendente';
  return jsonb_build_object('ok', true, 'numero', v.numero);
end $$;
revoke all on function public.contas_dos_entregadores(uuid, date, date, text) from public, anon, authenticated;
revoke all on function public.entregador_do_link(uuid) from public, anon, authenticated;
revoke all on function public.acerto_entregadores(uuid, date, date) from public, anon;
grant execute on function public.acerto_entregadores(uuid, date, date) to authenticated;
revoke all on function public.link_do_entregador(uuid, text, boolean) from public, anon;
grant execute on function public.link_do_entregador(uuid, text, boolean) to authenticated;
revoke all on function public.entregas_do_entregador(uuid) from public;
grant execute on function public.entregas_do_entregador(uuid) to anon, authenticated;
revoke all on function public.entregador_entregou(uuid, uuid) from public;
grant execute on function public.entregador_entregou(uuid, uuid) to anon, authenticated;
revoke all on function public.cfg_pedidos(uuid) from public, anon, authenticated;
revoke all on function public.pedidos_da_casa(text) from public;
grant execute on function public.pedidos_da_casa(text) to anon, authenticated;

create or replace function public.exigir_plano_a_venda(p_salao uuid, p_plano text)
returns void language plpgsql stable security definer set search_path = public as $$
begin
  if exists (select 1 from public.planos where codigo = p_plano and not ativo)
     and not exists (select 1 from public.assinaturas where salao_id = p_salao and plano = p_plano)
     and not public.is_super() then
    raise exception 'Este plano não está mais à venda. Escolha um dos planos da tela.'
      using errcode = 'check_violation';
  end if;
end $$;
revoke all on function public.exigir_plano_a_venda(uuid, text) from public, anon, authenticated;
grant execute on function public.exigir_plano_a_venda(uuid, text) to service_role;
create or replace function public.abrir_cobranca(
  p_salao uuid, p_plano text, p_metodo text, p_quem uuid)
returns public.cobrancas
language plpgsql security definer set search_path = public as $$
declare
  v_preco numeric(10,2);
  v_itens jsonb;
  v_dias  int;
  v_ja    public.cobrancas;
  v_nova  public.cobrancas;
begin
  if p_quem is null then
    raise exception 'Cobrança sem responsável.' using errcode = 'check_violation';
  end if;
  if not exists (
        select 1 from public.vinculos v
         where v.perfil_id = p_quem and v.salao_id = p_salao
           and v.status = 'ativo' and v.papel in ('dono','admin'))
     and not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  if p_metodo = 'boleto' then
    raise exception 'O boleto foi descontinuado. Use o Pix.'
      using errcode = 'check_violation';
  end if;
  if p_metodo <> 'pix' then
    raise exception 'Forma de pagamento desconhecida.' using errcode = 'check_violation';
  end if;
  if not exists (select 1 from public.planos where codigo = p_plano) then
    raise exception 'Plano não encontrado.' using errcode = 'check_violation';
  end if;
  perform public.exigir_plano_a_venda(p_salao, p_plano);
  v_itens := public.itens_da_mensalidade(p_salao, p_plano);
  v_preco := public.soma_dos_itens(v_itens);
  if v_preco is null then
    raise exception 'Plano não encontrado.' using errcode = 'check_violation';
  end if;
  if v_preco <= 0 then
    raise exception 'Este plano não é pago.' using errcode = 'check_violation';
  end if;
  select * into v_ja from public.cobrancas
   where salao_id = p_salao and status = 'pendente'
     and metodo <> 'cartao'
   for update;
  if found then
    if v_ja.plano = p_plano and v_ja.metodo = p_metodo and v_ja.vence_em > now()
       and v_ja.valor = v_preco then
      return v_ja;
    end if;
    update public.cobrancas set status = 'cancelada' where id = v_ja.id;
  end if;
  v_dias := case when p_metodo = 'boleto' then 3 else 1 end;
  insert into public.cobrancas (salao_id, plano, valor, metodo, vence_em, aberta_por, itens)
  values (p_salao, p_plano, v_preco, p_metodo,
          now() + make_interval(days => v_dias), p_quem, v_itens)
  returning * into v_nova;
  return v_nova;
end $$;
revoke all on function public.abrir_cobranca(uuid, text, text, uuid) from public, anon, authenticated;
grant execute on function public.abrir_cobranca(uuid, text, text, uuid) to service_role;
create or replace function public.preparar_cartao(
  p_salao uuid, p_plano text, p_quem uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_preco numeric(10,2);
  v_nome  text;
  v_pre   text;
  v_pag   jsonb;
begin
  if p_quem is null then
    raise exception 'Assinatura sem responsável.' using errcode = 'check_violation';
  end if;
  if not exists (
        select 1 from public.vinculos v
         where v.perfil_id = p_quem and v.salao_id = p_salao
           and v.status = 'ativo' and v.papel in ('dono','admin'))
     and not public.is_super() then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  select preco_mes, nome into v_preco, v_nome
    from public.planos where codigo = p_plano;
  if v_preco is not null then perform public.exigir_plano_a_venda(p_salao, p_plano); end if;
  if v_preco is not null then v_preco := public.valor_da_mensalidade(p_salao, p_plano); end if;
  if v_preco is null then
    raise exception 'Plano não encontrado.' using errcode = 'check_violation';
  end if;
  if v_preco <= 0 then
    raise exception 'Este plano não é pago.' using errcode = 'check_violation';
  end if;
  select mp_preapproval into v_pre
    from public.assinaturas where salao_id = p_salao;
  if not found then
    raise exception 'Este restaurante não tem assinatura para renovar.'
      using errcode = 'check_violation';
  end if;
  v_pag := public.dados_do_pagador(p_salao);
  return jsonb_build_object(
    'plano',     p_plano,
    'nomePlano', v_nome,
    'valor',     v_preco,
    'email',     v_pag->>'email',
    'nome',      v_pag->>'nome',
    'jaLigado',  v_pre is not null);
end $$;
revoke all on function public.preparar_cartao(uuid, text, uuid) from public, anon, authenticated;
grant execute on function public.preparar_cartao(uuid, text, uuid) to service_role;
create or replace function public.exigir_recurso(p_salao uuid, p_chave text, p_nome text)
returns void language plpgsql stable set search_path = public as $$
declare v_nome text; v_minimo text;
begin
  if coalesce(public.recurso_bool(p_salao, p_chave), false) then return; end if;
  begin
    select ad.nome,
           (select pl.nome from public.planos pl where pl.codigo = any(ad.planos) and pl.ativo
             order by pl.preco_mes, pl.ordem limit 1)
      into v_nome, v_minimo
      from public.adicionais ad where ad.recurso = p_chave order by ad.ordem limit 1;
  exception when insufficient_privilege then v_nome := null;
  end;
  if v_nome is not null then
    raise exception '% faz parte do módulo adicional %, a partir do plano %. Contrate em Meu plano.',
      p_nome, v_nome, coalesce(v_minimo, 'Essencial')
      using errcode = 'check_violation';
  end if;
  raise exception '% está disponível a partir do plano Essencial.', p_nome
    using errcode = 'check_violation';
end $$;

create or replace function public.criar_convite(
  p_salao uuid, p_papel text, p_para_quem text default null,
  p_profissional uuid default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_token uuid;
  pr public.profissionais%rowtype;
  v_restaurante boolean;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Só quem administra o restaurante pode convidar.'
      using errcode = 'insufficient_privilege';
  end if;
  if p_papel not in ('admin','recepcao','profissional') then
    raise exception 'Papel inválido para convite.' using errcode = 'check_violation';
  end if;
  select coalesce(tipo, 'restaurante') = 'restaurante' into v_restaurante from public.saloes where id = p_salao;
  if p_papel = 'profissional' and p_profissional is null and not coalesce(v_restaurante, false) then
    raise exception 'Escolha quem é a pessoa. Cadastre-a em Equipe antes de dar o login.'
      using errcode = 'check_violation';
  end if;
  if p_papel = 'profissional' and p_profissional is not null then
    select * into pr from public.profissionais where id = p_profissional;
    if pr.id is null or pr.salao_id <> p_salao then
      raise exception 'Esta pessoa não é deste restaurante.' using errcode = 'check_violation';
    end if;
    if pr.perfil_id is not null then
      raise exception '% já tem login.', pr.nome using errcode = 'check_violation';
    end if;
  elsif p_papel <> 'profissional' then
    p_profissional := null;
  end if;
  insert into public.convites_equipe
         (salao_id, papel, para_quem, profissional_id, criado_por)
       values (p_salao, p_papel,
               nullif(btrim(coalesce(p_para_quem, '')), ''),
               p_profissional, auth.uid())
    returning token into v_token;
  return jsonb_build_object('token', v_token);
end $$;
revoke all on function public.criar_convite(uuid, text, text, uuid) from public;
grant execute on function public.criar_convite(uuid, text, text, uuid) to authenticated;
create or replace function public.tg_push_pedido()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if coalesce(new.origem, 'link') <> 'link' then return null; end if;
  perform public.push_avisar(new.salao_id, public.push_quem_cuida(new.salao_id),
    'Pedido novo',
    coalesce(nullif(btrim(coalesce(new.nome, '')), ''), 'Cliente')
      || ' · R$ ' || replace(to_char(coalesce(new.total, 0), 'FM999990.00'), '.', ',')
      || case new.tipo_entrega when 'entrega' then ' · entrega'
                               when 'mesa' then ' · mesa ' || coalesce(new.mesa, '')
                               else ' · retirada' end,
    './app.html#pedidos',
    'pedido:' || new.id);
  return null;
end $$;
revoke all on function public.tg_push_pedido() from public, anon, authenticated;

create or replace function public.telefone_nacional(p_tel text)
returns text language sql immutable set search_path = public as $$
  select case when length(d) >= 12 and left(d, 2) = '55' then substr(d, 3) else d end
    from (select public.so_digitos(p_tel) as d) t
$$;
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
  v_tel  := public.telefone_nacional(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  if ((v_link and coalesce(p_pedido->>'entrega', '') <> 'mesa') or v_tel is not null)
     and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');
  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada', 'mesa') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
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
        if v_link then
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
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;
  v_pag := p_pedido->>'pagamento';
  if v_pag is null or v_pag not in ('pix', 'dinheiro', 'debito', 'credito', 'cartao', 'na_mesa')
     or (v_pag = 'na_mesa' and v_modo <> 'mesa')
     or (v_link and v_pag <> 'na_mesa' and not (c->'pagamentos') ? v_pag) then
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
       where p.salao_id = s.id and p.telefone = v_tel and p.status = 'recebido') >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
    select pr2.id, pr2.nome, pr2.preco, pr2.preco_visivel into pr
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
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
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
     origem, status, aceito_em, mesa)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' when v_fid then 'FIDELIDADE' end, v_desc,
          coalesce(p_origem, 'link'),
          case when v_link then 'recebido' else 'em_preparo' end,
          case when v_link then null else now() end,
          case when v_modo = 'mesa' then v_mesa end)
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
  if v_link and (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;
  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'fidelidade', v_fid,
                            'status', case when v_link then 'recebido' else 'em_preparo' end);
end $$;
update public.pedidos
   set telefone = public.telefone_nacional(telefone)
 where telefone ~ '^55[0-9]{10,11}$';

alter table public.produtos add column if not exists preco_promo numeric(10,2);
alter table public.produtos add column if not exists promo_ate date;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'produtos_preco_promo_positivo') then
    alter table public.produtos add constraint produtos_preco_promo_positivo
      check (preco_promo is null or preco_promo >= 0);
  end if;
end $$;
create or replace function public.preco_vigente(p_preco numeric, p_promo numeric, p_ate date, p_fuso text)
returns numeric language sql stable set search_path = public as $$
  select case when p_promo is not null and p_preco is not null and p_promo < p_preco
               and (p_ate is null
                    or p_ate >= (now() at time zone coalesce(nullif(p_fuso, ''), 'America/Sao_Paulo'))::date)
              then p_promo else p_preco end
$$;
revoke all on function public.preco_vigente(numeric, numeric, date, text) from public, anon, authenticated;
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
  v_tel  := public.telefone_nacional(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  if ((v_link and coalesce(p_pedido->>'entrega', '') <> 'mesa') or v_tel is not null)
     and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');
  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada', 'mesa') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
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
        if v_link then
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
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;
  v_pag := p_pedido->>'pagamento';
  if v_pag is null or v_pag not in ('pix', 'dinheiro', 'debito', 'credito', 'cartao', 'na_mesa')
     or (v_pag = 'na_mesa' and v_modo <> 'mesa')
     or (v_link and v_pag <> 'na_mesa' and not (c->'pagamentos') ? v_pag) then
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
       where p.salao_id = s.id and p.telefone = v_tel and p.status = 'recebido') >= 3 then
    raise exception 'Você já tem pedidos esperando a confirmação. Aguarde ou cancele um antes de fazer outro.'
      using errcode = 'check_violation';
  end if;
  if v_link and (select count(*) from public.pedidos p
       where p.salao_id = s.id and p.criado_em > now() - interval '10 minutes') >= 60 then
    raise exception 'Muitos pedidos agora. Tente de novo em alguns minutos.'
      using errcode = 'check_violation';
  end if;
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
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
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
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
     origem, status, aceito_em, mesa)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' when v_fid then 'FIDELIDADE' end, v_desc,
          coalesce(p_origem, 'link'),
          case when v_link then 'recebido' else 'em_preparo' end,
          case when v_link then null else now() end,
          case when v_modo = 'mesa' then v_mesa end)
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
  if v_link and (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;
  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'fidelidade', v_fid,
                            'status', case when v_link then 'recebido' else 'em_preparo' end);
end $$;
create or replace function public.pedidos_da_casa(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.saloes; c jsonb;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
  if s.id is null then return jsonb_build_object('ligado', false); end if;
  c := public.cfg_pedidos(s.id);
  return (c - 'entregadores' - 'motoboy') || jsonb_build_object(
    'ligado', s.tipo = 'restaurante' and coalesce(public.recurso_bool(s.id, 'loja'), false),
    'aberto', (c->>'aceitando')::boolean and public.aberto_agora(s.id),
    'servicosTambem', coalesce(s.cfg->>'usaServicos', '') = 'true',
    'promocoes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'preco', v.preco, 'cheio', p.preco, 'ate', p.promo_ate)
             order by p.nome)
        from public.produtos p,
             lateral (select public.preco_vigente(p.preco, p.preco_promo, p.promo_ate, s.fuso) as preco) v
       where p.salao_id = s.id and p.ativo and p.venda_online and p.preco_visivel
         and v.preco < p.preco), '[]'::jsonb));
end $$;
revoke all on function public.pedidos_da_casa(text) from public;
grant execute on function public.pedidos_da_casa(text) to anon, authenticated;

create table if not exists public.avaliacoes (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  pedido_id     uuid not null unique references public.pedidos(id) on delete cascade,
  nota          smallint not null check (nota between 1 and 5),
  comentario    text check (comentario is null or char_length(comentario) <= 500),
  nome          text,
  oculta        boolean not null default false,
  criado_em     timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create index if not exists avaliacoes_do_salao on public.avaliacoes (salao_id, criado_em desc);
alter table public.avaliacoes enable row level security;
revoke all on public.avaliacoes from public, anon, authenticated;
create or replace function public.avaliar_pedido(p_token uuid, p_nota integer, p_comentario text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v public.pedidos; v_txt text;
begin
  select * into v from public.pedidos where token = p_token;
  if v.id is null then
    raise exception 'Não achei este pedido.' using errcode = 'no_data_found';
  end if;
  if v.status <> 'entregue' then
    raise exception 'Dá para avaliar depois que o pedido for entregue.' using errcode = 'check_violation';
  end if;
  if coalesce(v.entregue_em, v.criado_em) < now() - interval '15 days' then
    raise exception 'O prazo para avaliar este pedido já acabou.' using errcode = 'check_violation';
  end if;
  if p_nota is null or p_nota not between 1 and 5 then
    raise exception 'Escolha de 1 a 5 estrelas.' using errcode = 'check_violation';
  end if;
  v_txt := nullif(left(btrim(regexp_replace(coalesce(p_comentario, ''), '\s+', ' ', 'g')), 500), '');
  insert into public.avaliacoes (salao_id, pedido_id, nota, comentario, nome)
  values (v.salao_id, v.id, p_nota, v_txt,
          nullif(left(split_part(btrim(coalesce(v.nome, '')), ' ', 1), 40), ''))
  on conflict (pedido_id) do update
    set nota = excluded.nota, comentario = excluded.comentario, atualizado_em = now();
  return jsonb_build_object('ok', true, 'nota', p_nota, 'comentario', v_txt);
end $$;
revoke all on function public.avaliar_pedido(uuid, integer, text) from public;
grant execute on function public.avaliar_pedido(uuid, integer, text) to anon, authenticated;
create or replace function public.avaliacao_do_pedido(p_token uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
           'pode', p.status = 'entregue'
                   and coalesce(p.entregue_em, p.criado_em) >= now() - interval '15 days',
           'nota', a.nota, 'comentario', a.comentario)
    from public.pedidos p
    left join public.avaliacoes a on a.pedido_id = p.id
   where p.token = p_token
$$;
revoke all on function public.avaliacao_do_pedido(uuid) from public;
grant execute on function public.avaliacao_do_pedido(uuid) to anon, authenticated;
create or replace function public.avaliacoes_da_casa(p_slug text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'total', (select count(*) from public.avaliacoes a where a.salao_id = s.id),
    'media', (select round(avg(a.nota)::numeric, 1) from public.avaliacoes a where a.salao_id = s.id),
    'recentes', coalesce((
      select jsonb_agg(jsonb_build_object('nome', coalesce(x.nome, 'Cliente'), 'nota', x.nota,
                                          'comentario', x.comentario, 'quando', x.criado_em::date)
                       order by x.criado_em desc)
        from (select a.* from public.avaliacoes a
               where a.salao_id = s.id and a.nota >= 4 and a.comentario is not null and not a.oculta
               order by a.criado_em desc limit 8) x), '[]'::jsonb))
    from public.saloes s
   where s.slug = p_slug and s.status = 'ativo'
$$;
revoke all on function public.avaliacoes_da_casa(text) from public;
grant execute on function public.avaliacoes_da_casa(text) to anon, authenticated;
create or replace function public.avaliacoes_do_restaurante(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Só a gestão do restaurante vê as avaliações.' using errcode = 'insufficient_privilege';
  end if;
  return jsonb_build_object(
    'total', (select count(*) from public.avaliacoes a where a.salao_id = p_salao),
    'media', (select round(avg(a.nota)::numeric, 1) from public.avaliacoes a where a.salao_id = p_salao),
    'estrelas', (select jsonb_object_agg(n::text, (select count(*) from public.avaliacoes a
                                                    where a.salao_id = p_salao and a.nota = n))
                   from generate_series(1, 5) n),
    'lista', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', a.id, 'numero', p.numero, 'nome', coalesce(a.nome, p.nome), 'nota', a.nota,
               'comentario', a.comentario, 'quando', a.criado_em, 'oculta', a.oculta,
               'entrega', p.tipo_entrega, 'mesa', p.mesa,
               'itens', (select string_agg(i.quantidade || '× ' || i.nome, ', ' order by i.nome)
                           from public.pedido_itens i where i.pedido_id = p.id))
             order by a.criado_em desc)
        from (select * from public.avaliacoes where salao_id = p_salao
               order by criado_em desc limit 300) a
        join public.pedidos p on p.id = a.pedido_id), '[]'::jsonb));
end $$;
revoke all on function public.avaliacoes_do_restaurante(uuid) from public, anon;
grant execute on function public.avaliacoes_do_restaurante(uuid) to authenticated;
create or replace function public.ocultar_avaliacao(p_avaliacao uuid, p_oculta boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_salao uuid;
begin
  select salao_id into v_salao from public.avaliacoes where id = p_avaliacao;
  if v_salao is null or not public.e_gestor(v_salao) then
    raise exception 'Só a gestão do restaurante mexe nas avaliações.' using errcode = 'insufficient_privilege';
  end if;
  update public.avaliacoes set oculta = coalesce(p_oculta, false) where id = p_avaliacao;
end $$;
revoke all on function public.ocultar_avaliacao(uuid, boolean) from public, anon;
grant execute on function public.ocultar_avaliacao(uuid, boolean) to authenticated;

create table if not exists public.mp_contas (
  salao_id      uuid primary key references public.saloes(id) on delete cascade,
  mp_user_id    text not null,
  access_token  text not null,
  refresh_token text,
  public_key    text,
  expira_em     timestamptz,
  conectado_em  timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
alter table public.mp_contas enable row level security;
revoke all on public.mp_contas from public, anon, authenticated;
create table if not exists public.mp_conexoes (
  estado     text primary key,
  salao_id   uuid not null references public.saloes(id) on delete cascade,
  perfil_id  uuid,
  criado_em  timestamptz not null default now()
);
alter table public.mp_conexoes enable row level security;
revoke all on public.mp_conexoes from public, anon, authenticated;
alter table public.pedidos add column if not exists pago_online boolean not null default false;
alter table public.pedidos add column if not exists pago_em timestamptz;
alter table public.pedidos add column if not exists mp_pagamento_id text;
alter table public.pedidos add column if not exists pix_copia_cola text;
alter table public.pedidos add column if not exists pix_qr text;
alter table public.pedidos add column if not exists pix_expira_em timestamptz;
do $$
declare r record;
begin
  for r in select conname from pg_constraint
            where conrelid = 'public.pedidos'::regclass and contype = 'c'
              and pg_get_constraintdef(oid) like '%em_preparo%' loop
    execute format('alter table public.pedidos drop constraint %I', r.conname);
  end loop;
end $$;
alter table public.pedidos add constraint pedidos_status_check
  check (status in ('aguardando_pagamento', 'recebido', 'em_preparo', 'saiu', 'pronto', 'entregue', 'cancelado'));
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
    'pixOnline', coalesce(case when p->>'pixOnline' in ('true','false') then (p->>'pixOnline')::boolean end, false),
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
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
  v_online   boolean := false;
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
  v_tel  := public.telefone_nacional(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  if ((v_link and coalesce(p_pedido->>'entrega', '') <> 'mesa') or v_tel is not null)
     and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');
  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada', 'mesa') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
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
        if v_link then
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
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;
  v_pag := p_pedido->>'pagamento';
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
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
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
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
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
     origem, status, aceito_em, mesa, pago_online, pix_expira_em)
  values (s.id, v_numero, v_cliente, v_nome, v_tel, v_modo,
          case when v_modo = 'entrega' then v_end end,
          case when v_modo = 'entrega' then v_bairro end,
          v_subtotal, v_taxa, v_total, v_pag, v_troco, v_obs,
          case when v_cupom is not null then v_cupom->>'codigo' when v_fid then 'FIDELIDADE' end, v_desc,
          coalesce(p_origem, 'link'),
          case when v_online then 'aguardando_pagamento' when v_link then 'recebido' else 'em_preparo' end,
          case when v_link then null else now() end,
          case when v_modo = 'mesa' then v_mesa end,
          v_online, case when v_online then now() + interval '30 minutes' end)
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
  if v_link and not v_online and (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v_pedido, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;
  return jsonb_build_object('numero', v_numero, 'token', v_token,
                            'subtotal', v_subtotal, 'desconto', v_desc, 'taxa', v_taxa, 'total', v_total,
                            'fidelidade', v_fid,
                            'pixOnline', v_online,
                            'status', case when v_online then 'aguardando_pagamento'
                                           when v_link then 'recebido' else 'em_preparo' end);
end $$;
create or replace function public.pedidos_da_casa(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.saloes; c jsonb;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
  if s.id is null then return jsonb_build_object('ligado', false); end if;
  c := public.cfg_pedidos(s.id);
  return (c - 'entregadores' - 'motoboy') || jsonb_build_object(
    'ligado', s.tipo = 'restaurante' and coalesce(public.recurso_bool(s.id, 'loja'), false),
    'aberto', (c->>'aceitando')::boolean and public.aberto_agora(s.id),
    'servicosTambem', coalesce(s.cfg->>'usaServicos', '') = 'true',
    'pixOnline', coalesce((c->>'pixOnline')::boolean, false)
                 and exists (select 1 from public.mp_contas m where m.salao_id = s.id),
    'promocoes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'preco', v.preco, 'cheio', p.preco, 'ate', p.promo_ate)
             order by p.nome)
        from public.produtos p,
             lateral (select public.preco_vigente(p.preco, p.preco_promo, p.promo_ate, s.fuso) as preco) v
       where p.salao_id = s.id and p.ativo and p.venda_online and p.preco_visivel
         and v.preco < p.preco), '[]'::jsonb));
end $$;
revoke all on function public.pedidos_da_casa(text) from public;
grant execute on function public.pedidos_da_casa(text) to anon, authenticated;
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
                         'tempo', i.tempo_preparo, 'pronto', i.pronto_em is not null,
                         'atrasado', public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))
                         order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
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
    'cancelado_por', p.cancelado_por,
    'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                'observacao', i.observacao) order by i.ordem), '[]'::jsonb)
                from public.pedido_itens i where i.pedido_id = p.id),
    'casa', s.nome, 'slug', s.slug, 'whatsapp', coalesce(s.whatsapp, s.telefone),
    'tempo', public.cfg_pedidos(s.id)->>'tempo')
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.token = p_token
$$;
revoke all on function public.meu_pedido(uuid) from public;
grant execute on function public.meu_pedido(uuid) to anon, authenticated;
create or replace function public.tg_push_pedido()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if coalesce(new.origem, 'link') <> 'link' then return null; end if;
  if new.status = 'aguardando_pagamento' then return null; end if;
  if tg_op = 'UPDATE' and not (old.status = 'aguardando_pagamento' and new.status = 'recebido') then
    return null;
  end if;
  perform public.push_avisar(new.salao_id, public.push_quem_cuida(new.salao_id),
    'Pedido novo',
    coalesce(nullif(btrim(coalesce(new.nome, '')), ''), 'Cliente')
      || ' · R$ ' || replace(to_char(coalesce(new.total, 0), 'FM999990.00'), '.', ',')
      || case new.tipo_entrega when 'entrega' then ' · entrega'
                               when 'mesa' then ' · mesa ' || coalesce(new.mesa, '')
                               else ' · retirada' end,
    './app.html#pedidos',
    'pedido:' || new.id);
  return null;
end $$;
drop trigger if exists tg_push_pedido_pago on public.pedidos;
create trigger tg_push_pedido_pago
  after update of status on public.pedidos
  for each row when (old.status = 'aguardando_pagamento' and new.status = 'recebido')
  execute function public.tg_push_pedido();
create or replace function public.mp_conta_status(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((select jsonb_build_object('conectado', true, 'desde', m.conectado_em,
                                             'conta', right(m.mp_user_id, 4))
                     from public.mp_contas m where m.salao_id = p_salao),
                  jsonb_build_object('conectado', false));
end $$;
revoke all on function public.mp_conta_status(uuid) from public, anon;
grant execute on function public.mp_conta_status(uuid) to authenticated;
create or replace function public.mp_conexao_iniciar(p_salao uuid)
returns text language plpgsql security definer set search_path = public as $$
declare v_estado text;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Só a gestão do restaurante conecta o Mercado Pago.' using errcode = 'insufficient_privilege';
  end if;
  delete from public.mp_conexoes where criado_em < now() - interval '1 day';
  v_estado := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
  insert into public.mp_conexoes (estado, salao_id, perfil_id) values (v_estado, p_salao, auth.uid());
  return v_estado;
end $$;
revoke all on function public.mp_conexao_iniciar(uuid) from public, anon;
grant execute on function public.mp_conexao_iniciar(uuid) to authenticated;
create or replace function public.mp_conexao_concluir(p_estado text, p_user_id text, p_access text,
                                                      p_refresh text, p_public_key text, p_expira_em timestamptz)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_salao uuid;
begin
  delete from public.mp_conexoes
   where estado = p_estado and criado_em > now() - interval '15 minutes'
  returning salao_id into v_salao;
  if v_salao is null then
    raise exception 'A conexão expirou. Toque em "Conectar Mercado Pago" de novo.' using errcode = 'check_violation';
  end if;
  if coalesce(p_access, '') = '' or coalesce(p_user_id, '') = '' then
    raise exception 'O Mercado Pago não devolveu a conta.' using errcode = 'check_violation';
  end if;
  insert into public.mp_contas (salao_id, mp_user_id, access_token, refresh_token, public_key, expira_em)
  values (v_salao, p_user_id, p_access, p_refresh, p_public_key, p_expira_em)
  on conflict (salao_id) do update
    set mp_user_id = excluded.mp_user_id, access_token = excluded.access_token,
        refresh_token = excluded.refresh_token, public_key = excluded.public_key,
        expira_em = excluded.expira_em, conectado_em = now(), atualizado_em = now();
  update public.saloes
     set cfg = coalesce(cfg, '{}'::jsonb)
             || jsonb_build_object('pedidos', case when jsonb_typeof(cfg->'pedidos') = 'object'
                                                   then cfg->'pedidos' else '{}'::jsonb end
                                              || '{"pixOnline": true}'::jsonb)
   where id = v_salao;
  return v_salao;
end $$;
revoke all on function public.mp_conexao_concluir(text, text, text, text, text, timestamptz) from public, anon, authenticated;
grant execute on function public.mp_conexao_concluir(text, text, text, text, text, timestamptz) to service_role;
create or replace function public.mp_token_atualizar(p_salao uuid, p_access text, p_refresh text, p_expira_em timestamptz)
returns void language sql security definer set search_path = public as $$
  update public.mp_contas
     set access_token = p_access, refresh_token = coalesce(p_refresh, refresh_token),
         expira_em = p_expira_em, atualizado_em = now()
   where salao_id = p_salao;
$$;
revoke all on function public.mp_token_atualizar(uuid, text, text, timestamptz) from public, anon, authenticated;
grant execute on function public.mp_token_atualizar(uuid, text, text, timestamptz) to service_role;
create or replace function public.mp_desconectar(p_salao uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Só a gestão do restaurante desconecta o Mercado Pago.' using errcode = 'insufficient_privilege';
  end if;
  delete from public.mp_contas where salao_id = p_salao;
end $$;
revoke all on function public.mp_desconectar(uuid) from public, anon;
grant execute on function public.mp_desconectar(uuid) to authenticated;
create or replace function public.pix_do_pedido(p_token uuid default null, p_pedido uuid default null)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
           'id', p.id, 'numero', p.numero, 'status', p.status, 'total', p.total,
           'nome', p.nome, 'salao', p.salao_id, 'casa', s.nome,
           'pagoOnline', p.pago_online, 'pagoEm', p.pago_em,
           'mpPagamentoId', p.mp_pagamento_id, 'copiaCola', p.pix_copia_cola, 'qr', p.pix_qr,
           'expiraEm', p.pix_expira_em,
           'conta', case when m.salao_id is not null then jsonb_build_object(
                      'userId', m.mp_user_id, 'access', m.access_token, 'refresh', m.refresh_token,
                      'expiraEm', m.expira_em) end)
    from public.pedidos p
    join public.saloes s on s.id = p.salao_id
    left join public.mp_contas m on m.salao_id = p.salao_id
   where (p_token is not null and p.token = p_token) or (p_pedido is not null and p.id = p_pedido)
   limit 1
$$;
revoke all on function public.pix_do_pedido(uuid, uuid) from public, anon, authenticated;
grant execute on function public.pix_do_pedido(uuid, uuid) to service_role;
create or replace function public.pix_anotar(p_pedido uuid, p_mp_id text, p_copia_cola text, p_qr text default null)
returns void language sql security definer set search_path = public as $$
  update public.pedidos set mp_pagamento_id = p_mp_id, pix_copia_cola = p_copia_cola,
         pix_qr = case when length(coalesce(p_qr, '')) between 1 and 60000 then p_qr end
   where id = p_pedido and status = 'aguardando_pagamento';
$$;
revoke all on function public.pix_anotar(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.pix_anotar(uuid, text, text, text) to service_role;
create or replace function public.pix_confirmar(p_pedido uuid, p_mp_id text, p_valor numeric)
returns boolean language plpgsql security definer set search_path = public as $$
declare v public.pedidos; c jsonb; s public.saloes;
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not v.pago_online then return false; end if;
  if v.pago_em is not null then return true; end if;
  if p_valor is null or abs(p_valor - v.total) > 0.01 then
    raise exception 'Valor pago (%) diferente do pedido (%).', p_valor, v.total using errcode = 'check_violation';
  end if;
  update public.pedidos
     set status = case when status in ('aguardando_pagamento', 'cancelado') then 'recebido' else status end,
         pago_em = now(), mp_pagamento_id = coalesce(p_mp_id, mp_pagamento_id),
         motivo = case when status = 'cancelado' then null else motivo end,
         cancelado_por = case when status = 'cancelado' then null else cancelado_por end,
         cancelado_em = case when status = 'cancelado' then null else cancelado_em end
   where id = p_pedido;
  select * into s from public.saloes where id = v.salao_id;
  c := public.cfg_pedidos(v.salao_id);
  if (c->>'avisarCasa')::boolean then
    perform public.enfileirar_pedido(v.id, 'pedido_novo', coalesce(s.whatsapp, s.telefone));
  end if;
  return true;
end $$;
revoke all on function public.pix_confirmar(uuid, text, numeric) from public, anon, authenticated;
grant execute on function public.pix_confirmar(uuid, text, numeric) to service_role;
create or replace function public.pix_vencer(p_pedido uuid)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  update public.pedidos
     set status = 'cancelado', cancelado_em = now(), cancelado_por = 'casa',
         motivo = 'o Pix não foi pago em 30 minutos'
   where id = p_pedido and status = 'aguardando_pagamento' and pago_em is null
     and pix_expira_em < now();
  return found;
end $$;
revoke all on function public.pix_vencer(uuid) from public, anon, authenticated;
grant execute on function public.pix_vencer(uuid) to service_role;

alter table public.produtos add column if not exists numero smallint;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'produtos_numero_faixa') then
    alter table public.produtos add constraint produtos_numero_faixa
      check (numero is null or numero between 1 and 9999);
  end if;
end $$;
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
    'pixOnline', coalesce(case when p->>'pixOnline' in ('true','false') then (p->>'pixOnline')::boolean end, false),
    'cardapio', jsonb_build_object(
       'estilo',  case when p->'cardapio'->>'estilo' = 'lista' then 'lista' else 'fotos' end,
       'numerar', coalesce(case when p->'cardapio'->>'numerar' in ('true','false')
                                then (p->'cardapio'->>'numerar')::boolean end, false),
       'fixar',   coalesce(case when p->'cardapio'->>'fixar' in ('true','false')
                                then (p->'cardapio'->>'fixar')::boolean end, true)),
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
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
create or replace function public.pedidos_da_casa(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.saloes; c jsonb;
begin
  select * into s from public.saloes where slug = p_slug and status = 'ativo';
  if s.id is null then return jsonb_build_object('ligado', false); end if;
  c := public.cfg_pedidos(s.id);
  return (c - 'entregadores' - 'motoboy') || jsonb_build_object(
    'ligado', s.tipo = 'restaurante' and coalesce(public.recurso_bool(s.id, 'loja'), false),
    'aberto', (c->>'aceitando')::boolean and public.aberto_agora(s.id),
    'servicosTambem', coalesce(s.cfg->>'usaServicos', '') = 'true',
    'pixOnline', coalesce((c->>'pixOnline')::boolean, false)
                 and exists (select 1 from public.mp_contas m where m.salao_id = s.id),
    'promocoes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'preco', v.preco, 'cheio', p.preco, 'ate', p.promo_ate)
             order by p.nome)
        from public.produtos p,
             lateral (select public.preco_vigente(p.preco, p.preco_promo, p.promo_ate, s.fuso) as preco) v
       where p.salao_id = s.id and p.ativo and p.venda_online and p.preco_visivel
         and v.preco < p.preco), '[]'::jsonb),
    'numeros', coalesce((
      select jsonb_agg(jsonb_build_object('id', p.id, 'numero', p.numero) order by p.numero)
        from public.produtos p
       where p.salao_id = s.id and p.ativo and p.venda_online and p.numero is not null), '[]'::jsonb));
end $$;
revoke all on function public.pedidos_da_casa(text) from public;
grant execute on function public.pedidos_da_casa(text) to anon, authenticated;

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
    'pixOnline', coalesce(case when p->>'pixOnline' in ('true','false') then (p->>'pixOnline')::boolean end, false),
    'cardapio', jsonb_build_object(
       'estilo',  case when p->'cardapio'->>'estilo' = 'lista' then 'lista' else 'fotos' end,
       'numerar', coalesce(case when p->'cardapio'->>'numerar' in ('true','false')
                                then (p->'cardapio'->>'numerar')::boolean end, false),
       'fixar',   coalesce(case when p->'cardapio'->>'fixar' in ('true','false')
                                then (p->'cardapio'->>'fixar')::boolean end, true)),
    'segmento', case when p->>'segmento' in ('restaurante','lanchonete','hamburgueria','pizzaria',
                        'acaiteria','pastelaria','padaria','cafeteria','doceria','sorveteria',
                        'marmitaria','espetaria','bar','adega','food_truck')
                     then p->>'segmento' else 'restaurante' end,
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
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

create or replace function public.ficha_do_cliente(
  p_salao uuid, p_nome text, p_tel text
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_perfil  uuid := case when public.e_equipe(p_salao) then null else auth.uid() end;
  v_cliente uuid;
begin
  p_tel := nullif(public.so_digitos(p_tel), '');
  if length(p_tel) >= 12 and left(p_tel, 2) = '55' then p_tel := substr(p_tel, 3); end if;
  if v_perfil is not null then
    select c.id into v_cliente from public.clientes c
     where c.salao_id = p_salao and c.perfil_id = v_perfil;
  end if;
  if v_cliente is null and p_tel is not null then
    select c.id into v_cliente from public.clientes c
     where c.salao_id = p_salao and c.telefone = p_tel;
    if v_cliente is null then
      select c.id into v_cliente from public.clientes c
       where c.salao_id = p_salao and c.telefone = '55' || p_tel
       limit 1;
    end if;
  end if;
  if v_cliente is null then
    insert into public.clientes (salao_id, perfil_id, nome, telefone)
         values (p_salao, v_perfil, p_nome, p_tel)
      returning clientes.id into v_cliente;
    return v_cliente;
  end if;
  update public.clientes c
     set perfil_id = case
           when c.perfil_id is not null then c.perfil_id
           when v_perfil is null then null
           when public.mesmo_primeiro_nome(c.nome, p_nome) then v_perfil
           else null end,
         telefone  = case
           when p_tel is null or p_tel = c.telefone then c.telefone
           when exists (select 1 from public.clientes o
                         where o.salao_id = p_salao
                           and o.telefone = p_tel
                           and o.id <> c.id) then c.telefone
           else p_tel end
   where c.id = v_cliente;
  return v_cliente;
end $$;
revoke all on function public.ficha_do_cliente(uuid, text, text) from public;
create or replace function public.consertar_fichas_da_equipe()
returns int language plpgsql security definer set search_path = public as $conserto$
declare
  n       int := 0;
  f       record;
  p       record;
  v_certo text;
  v_outra uuid;
begin
  for f in
    select c.id, c.salao_id, c.nome, c.telefone from public.clientes c
     where c.perfil_id is not null
       and exists (select 1 from public.vinculos v
                    where v.salao_id = c.salao_id and v.perfil_id = c.perfil_id
                      and v.papel in ('dono','admin','recepcao','profissional'))
       and exists (select 1 from public.pedidos q where q.cliente_id = c.id)
  loop
    select q.telefone into v_certo from public.pedidos q
     where q.cliente_id = f.id and coalesce(q.telefone, '') <> ''
       and public.mesmo_primeiro_nome(q.nome, f.nome)
     order by q.criado_em limit 1;
    if v_certo is not null and v_certo is distinct from f.telefone
       and not exists (select 1 from public.clientes o
                        where o.salao_id = f.salao_id and o.telefone = v_certo and o.id <> f.id) then
      update public.clientes set telefone = v_certo where id = f.id;
      f.telefone := v_certo;
    end if;
    update public.clientes set perfil_id = null where id = f.id;
    n := n + 1;
    for p in
      select q.id, q.nome, q.telefone, q.comanda_id from public.pedidos q
       where q.cliente_id = f.id and coalesce(q.telefone, '') <> ''
         and q.telefone is distinct from f.telefone
       order by q.criado_em
    loop
      v_outra := null;
      select o.id into v_outra from public.clientes o
       where o.salao_id = f.salao_id and o.id <> f.id
         and (o.telefone = p.telefone or o.telefone = '55' || p.telefone)
       limit 1;
      if v_outra is null then
        insert into public.clientes (salao_id, nome, telefone)
             values (f.salao_id, coalesce(nullif(btrim(p.nome), ''), 'Cliente'), p.telefone)
          returning id into v_outra;
      end if;
      update public.pedidos set cliente_id = v_outra where id = p.id;
      if p.comanda_id is not null then
        update public.comandas set cliente_id = v_outra
         where id = p.comanda_id and cliente_id = f.id;
      end if;
    end loop;
  end loop;
  return n;
end
$conserto$;
revoke all on function public.consertar_fichas_da_equipe() from public, anon, authenticated;
do $roda$ begin perform public.consertar_fichas_da_equipe(); end $roda$;
create or replace function public.aniversario_do_pedido(p_token uuid, p_nascimento date)
returns boolean language plpgsql security definer set search_path = public as $$
declare
  v_cli uuid;
begin
  if p_token is null or p_nascimento is null then return false; end if;
  if p_nascimento > current_date or p_nascimento < date '1900-01-01' then
    raise exception 'Confira a data do aniversário.' using errcode = 'check_violation';
  end if;
  select q.cliente_id into v_cli from public.pedidos q
   where q.token = p_token and q.criado_em > now() - interval '1 day';
  if v_cli is null then return false; end if;
  update public.clientes set nascimento = p_nascimento
   where id = v_cli and nascimento is null;
  return found;
end $$;
revoke all on function public.aniversario_do_pedido(uuid, date) from public;
grant execute on function public.aniversario_do_pedido(uuid, date) to anon, authenticated;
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
    'pixOnline', coalesce(case when p->>'pixOnline' in ('true','false') then (p->>'pixOnline')::boolean end, false),
    'cardapio', jsonb_build_object(
       'estilo',  case when p->'cardapio'->>'estilo' = 'lista' then 'lista' else 'fotos' end,
       'numerar', coalesce(case when p->'cardapio'->>'numerar' in ('true','false')
                                then (p->'cardapio'->>'numerar')::boolean end, false),
       'fixar',   coalesce(case when p->'cardapio'->>'fixar' in ('true','false')
                                then (p->'cardapio'->>'fixar')::boolean end, true)),
    'segmento', case when p->>'segmento' in ('restaurante','lanchonete','hamburgueria','pizzaria',
                        'acaiteria','pastelaria','padaria','cafeteria','doceria','sorveteria',
                        'marmitaria','espetaria','bar','adega','food_truck')
                     then p->>'segmento' else 'restaurante' end,
    'aniversario', coalesce(case when p->>'aniversario' in ('true','false')
                                 then (p->>'aniversario')::boolean end, true),
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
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

create or replace function public.vitrine(p_slug text)
returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'salao', jsonb_build_object(
      'id', s.id, 'slug', s.slug, 'nome', s.nome, 'tipo', s.tipo,
      'selo', not coalesce(public.recurso_bool(s.id, 'aparencia'), false),
      'logo', s.logo, 'capa', s.capa,
      'telefone', s.telefone, 'whatsapp', s.whatsapp,
      'endereco', s.endereco, 'fuso', s.fuso,
      'diasLiberados', public.dias_liberados(s.id),
      'cor',  c.cfg->>'cor',
      'tema', c.cfg->>'tema',
      'precoNaCapa', lower(btrim(coalesce(c.cfg->>'precoNaCapa', 'false')))
                       in ('true', 't', '1', 'yes', 'sim'),
      'fundo', c.cfg->>'fundo',
      'brilho', lower(btrim(coalesce(c.cfg->>'brilho', 'true')))
                  not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'letra', c.cfg->>'letra',
      'slideDe', c.cfg->>'slideDe',
      'galeria', coalesce(c.cfg->'galeria', '[]'::jsonb),
      'capaFoco', case when c.cfg->>'capaFoco' ~ '^[0-9]+$'
                       then (c.cfg->>'capaFoco')::int end,
      'veu', case when c.cfg->>'veu' ~ '^[0-9]+$'
                  then (c.cfg->>'veu')::int end,
      'cartoes', c.cfg->>'cartoes',
      'enderecoEstilo', c.cfg->>'enderecoEstilo',
      'moldura', coalesce(c.cfg->>'moldura', 'reta'),
      'loja', lower(btrim(coalesce(c.cfg->>'loja', 'true')))
                not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'usaServicos', lower(btrim(coalesce(c.cfg->>'usaServicos', 'true')))
                       not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'destaques', coalesce(c.cfg->'destaques', '[]'::jsonb),
      'passoHorarios', case
        when c.cfg->>'passoHorarios' in ('15','30','60')
          then (c.cfg->>'passoHorarios')::int else 15 end,
      'exigeSenha', lower(btrim(coalesce(c.cfg->>'exigeSenha', 'false')))
                      in ('true', 't', '1', 'sim', 'yes'),
      'cores',     coalesce(c.cfg->'cores', '{}'::jsonb),
      'modo',      coalesce(c.cfg->>'modo', 'atual'),
      'logoForma', coalesce(c.cfg->>'logoForma', 'circular'),
      'logoBorda', coalesce(c.cfg->>'logoBorda', 'media'),
      'slideForma', coalesce(c.cfg->>'slideForma', 'panoramico'),
      'fitaMetal',  coalesce(c.cfg->>'fitaMetal', 'media'),
      'fitaBrilho', lower(btrim(coalesce(c.cfg->>'fitaBrilho', 'true')))
                      not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'fitaTempo',  coalesce(c.cfg->>'fitaTempo', 'media'),
      'fitaCor',    c.cfg->>'fitaCor',
      'fitaBorda',  coalesce(c.cfg->>'fitaBorda', 'reta'),
      'fundoTipo', coalesce(c.cfg->>'fundoTipo', 'cor'),
      'gradiente', c.cfg->>'gradiente'
    )
    || jsonb_build_object(
      'funcionamento', case when jsonb_typeof(c.cfg->'funcionamento') = 'object'
                            then c.cfg->'funcionamento' end,
      'pagamentos',    case when jsonb_typeof(c.cfg->'pagamentos') = 'object'
                            then c.cfg->'pagamentos' end,
      'sobre',     nullif(left(btrim(coalesce(c.cfg->>'sobre', '')), 600), ''),
      'instagram', nullif(left(regexp_replace(coalesce(c.cfg->>'instagram', ''),
                                              '[^A-Za-z0-9._]', '', 'g'), 30), ''),
      'capaForma', case when c.cfg->>'capaForma' = 'reta' then 'reta' end,
      'atalhos', case when jsonb_typeof(c.cfg->'atalhos') = 'object'
                      then c.cfg->'atalhos' end,
      'rodape', case when jsonb_typeof(c.cfg->'rodape') = 'object'
                     then c.cfg->'rodape' end,
      'botaoProdutos', case when c.cfg->>'botaoProdutos' = 'metal' then 'metal' end,
      'pularComQuem', lower(btrim(coalesce(c.cfg->>'pularComQuem', 'false')))
                        in ('true', 't', '1', 'yes', 'sim'),
      'intro', case when jsonb_typeof(c.cfg->'intro') = 'object'
                    then c.cfg->'intro' end
    ),
    'produtos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', pr.id, 'nome', pr.nome, 'marca', pr.marca,
               'descricao', pr.descricao, 'foto', pr.foto,
               'categoria', nullif(btrim(pr.categoria), ''),
               'preco', case when pr.preco_visivel then pr.preco else null end)
             order by pr.nome)
        from public.produtos pr
       where pr.salao_id = s.id and pr.ativo and pr.venda_online
         and lower(btrim(coalesce(c.cfg->>'loja', 'true')))
               not in ('false', 'f', '0', 'no', 'nao', 'não')), '[]'::jsonb),
    'servicos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', v.id, 'nome', v.nome, 'categoria', v.categoria,
               'descricao', v.descricao, 'duracaoMin', v.duracao_min,
               'preco', v.preco, 'foto', v.foto,
               'dias', case when v.dias is null or cardinality(v.dias) = 0
                            then null else to_jsonb(v.dias) end,
               'precoPorProf', (
                 select jsonb_object_agg(sp.profissional_id, sp.preco)
                   from public.servicos_profissionais sp
                   join public.profissionais p2 on p2.id = sp.profissional_id
                  where sp.servico_id = v.id and sp.preco is not null
                    and sp.preco <> v.preco and p2.ativo and p2.aceita_online),
               'regras', (
                 select jsonb_agg(jsonb_build_object(
                          'profissionalId', r.profissional_id, 'preco', r.preco,
                          'de', r.de, 'ate', r.ate,
                          'dias', case when r.dias is null
                                         or cardinality(r.dias) = 0
                                       then null else to_jsonb(r.dias) end,
                          'horaIni', r.hora_ini, 'horaFim', r.hora_fim)
                        order by (case when r.profissional_id is not null then 8 else 0 end)
                               + (case when r.dias is not null
                                        and cardinality(r.dias) > 0 then 4 else 0 end)
                               + (case when r.hora_ini is not null then 2 else 0 end)
                               + (case when r.de is not null or r.ate is not null
                                       then 1 else 0 end) desc,
                                 r.criado_em desc, r.id desc)
                   from public.precos_regras r
                  where r.servico_id = v.id and r.ativo
                    and (r.ate is null or r.ate >= public.hoje_no_salao(s.id))
                    and (r.de  is null or r.de  <= public.hoje_no_salao(s.id)
                                               + public.dias_liberados(s.id))),
               'precoMin', least(
                 v.preco,
                 (select min(r2.preco) from public.precos_regras r2
                   where r2.ativo and r2.servico_id = v.id
                     and (r2.de  is null or r2.de  <= public.hoje_no_salao(s.id)
                                                    + public.dias_liberados(s.id))
                     and (r2.ate is null or r2.ate >= public.hoje_no_salao(s.id))),
                 (select min(sp.preco) from public.servicos_profissionais sp
                   join public.profissionais p3 on p3.id = sp.profissional_id
                  where sp.servico_id = v.id and sp.preco is not null
                    and p3.ativo and p3.aceita_online)))
             order by v.categoria nulls last, v.nome)
        from public.servicos v
       where v.salao_id = s.id and v.ativo and v.aceita_online
         and lower(btrim(coalesce(c.cfg->>'usaServicos', 'true')))
               not in ('false', 'f', '0', 'no', 'nao', 'não')), '[]'::jsonb),
    'profissionais', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'nome', coalesce(p.apelido, p.nome),
               'foto', p.foto,
               'servicos', (select coalesce(jsonb_agg(sp.servico_id), '[]'::jsonb)
                              from public.servicos_profissionais sp
                             where sp.profissional_id = p.id))
             order by p.criado_em, p.id)
        from public.profissionais p
       where p.salao_id = s.id and p.ativo and p.aceita_online
         and public.profissional_na_cota(p.id)), '[]'::jsonb)
  )
  from public.saloes s
  cross join lateral (select
      case when coalesce(public.recurso_bool(s.id, 'aparencia'), false) then coalesce(s.cfg, '{}'::jsonb)
           else coalesce(s.cfg, '{}'::jsonb) - array[
             'atalhos','botaoProdutos','brilho','capaFoco','capaForma','cartoes','cor','enderecoEstilo',
             'cores','fitaBorda','fitaBrilho','fitaCor','fitaMetal','fitaTempo','fundo',
             'fundoTipo','galeria','gradiente','intro','letra','logoBorda','logoForma',
             'modo','moldura','rodape','slideDe','slideForma','tema','veu']
      end
      || case when coalesce(public.recurso_bool(s.id, 'loja'), false) then '{}'::jsonb
              else '{"loja": "false"}'::jsonb end as cfg) c
  where s.slug = p_slug and s.status = 'ativo'
$$;

create or replace function public.token_do_pedido(p_pedido uuid)
returns uuid language plpgsql stable security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  return v.token;
end $$;
revoke all on function public.token_do_pedido(uuid) from public, anon;
grant execute on function public.token_do_pedido(uuid) to authenticated;

create or replace function public.cliente_para_pedido(p_salao uuid, p_telefone text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_tel text;
  r     jsonb;
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  v_tel := public.telefone_nacional(p_telefone);
  if coalesce(v_tel, '') = '' or length(v_tel) < 10 then return null; end if;
  select jsonb_build_object(
           'pedidos', count(*) filter (where p.status <> 'cancelado'),
           'ultimo',  max(p.criado_em),
           'entrega', (select jsonb_build_object('endereco', q.endereco, 'bairro', q.bairro)
                         from public.pedidos q
                        where q.salao_id = p_salao and q.telefone = v_tel
                          and q.tipo_entrega = 'entrega' and q.endereco is not null
                        order by q.criado_em desc limit 1))
    into r
    from public.pedidos p
   where p.salao_id = p_salao and p.telefone = v_tel;
  return r;
end $$;
revoke all on function public.cliente_para_pedido(uuid, text) from public, anon;
grant execute on function public.cliente_para_pedido(uuid, text) to authenticated;

update public.planos e
   set recursos = e.recursos || (t.recursos - 'mensagens_mes' - 'lembrete_whatsapp' - 'crediario')
                  || jsonb_build_object('mensagens_mes', 0, 'lembrete_whatsapp', false)
  from public.planos t
 where e.codigo = 'individual' and t.codigo = 'time';
update public.planos set
  nome = 'Essencial', preco_mes = 129.90, ordem = 2, ativo = true,
  recursos = recursos || jsonb_build_object('pedidos_faixa', 1000)
 where codigo = 'individual';
update public.planos p set
  nome = v.nome, preco_mes = v.preco, ordem = v.ordem, ativo = true,
  recursos = (e.recursos - 'pedidos_faixa')
             || case when v.faixa is null then '{}'::jsonb
                     else jsonb_build_object('pedidos_faixa', v.faixa) end
  from (values ('duo',    'Avançado', 249.90, 3, 3000),
               ('equipe', 'Grande',   449.90, 4, 10000),
               ('salao',  'Rede',     849.90, 5, null::int)) as v(codigo, nome, preco, ordem, faixa),
       public.planos e
 where p.codigo = v.codigo and e.codigo = 'individual';
update public.planos set recursos = recursos - 'pedidos_faixa' where codigo = 'salao';
update public.planos set ativo = false, ordem = 9 where codigo = 'time';
create or replace function public.plano_de_casa_minha(p_codigo text)
returns boolean language sql stable security definer set search_path = public as $$
  select auth.uid() is not null
     and exists (select 1 from public.assinaturas a
                  where a.plano = p_codigo and public.e_equipe(a.salao_id))
$$;
revoke all on function public.plano_de_casa_minha(text) from public;
grant execute on function public.plano_de_casa_minha(text) to anon, authenticated;
drop policy if exists plano_ler on public.planos;
create policy plano_ler on public.planos for select to anon, authenticated
  using ( ativo or is_super() or public.plano_de_casa_minha(codigo) );
create or replace function public.pedidos_do_mes(p_salao uuid, p_meses_atras int default 0)
returns int language sql stable security definer set search_path = public as $$
  with f as (select coalesce(s.fuso, 'America/Sao_Paulo') as fuso from public.saloes s where s.id = p_salao),
       m as (select date_trunc('month', now() at time zone f.fuso)
                      - make_interval(months => greatest(coalesce(p_meses_atras, 0), 0)) as ini,
                    f.fuso
               from f)
  select count(*)::int
    from public.pedidos p, m
   where p.salao_id = p_salao
     and p.criado_em >= (m.ini at time zone m.fuso)
     and p.criado_em <  ((m.ini + interval '1 month') at time zone m.fuso)
     and p.status not in ('cancelado', 'aguardando_pagamento')
$$;
revoke all on function public.pedidos_do_mes(uuid, int) from public, anon, authenticated;
grant execute on function public.pedidos_do_mes(uuid, int) to service_role;
create or replace function public.plano_exigido_pela_faixa(p_salao uuid)
returns text language plpgsql stable security definer set search_path = public as $$
declare v_menor int;
begin
  v_menor := least(public.pedidos_do_mes(p_salao, 1), public.pedidos_do_mes(p_salao, 2));
  return (select pl.codigo from public.planos pl
           where pl.ativo and pl.preco_mes > 0
             and coalesce((pl.recursos ->> 'pedidos_faixa')::int, 2147483647) >= v_menor
           order by coalesce((pl.recursos ->> 'pedidos_faixa')::int, 2147483647), pl.preco_mes
           limit 1);
end $$;
revoke all on function public.plano_exigido_pela_faixa(uuid) from public, anon, authenticated;
grant execute on function public.plano_exigido_pela_faixa(uuid) to service_role;
create or replace function public.milhar(p_n int)
returns text language sql immutable set search_path = public as $$
  select replace(to_char(p_n, 'FM999,999,999'), ',', '.')
$$;
create or replace function public.exigir_plano_a_venda(p_salao uuid, p_plano text)
returns void language plpgsql stable security definer set search_path = public as $$
declare
  v_faixa    int;
  v_nome     text;
  v_exigido  text;
  v_faixa_ex int;
  v_nome_ex  text;
begin
  if exists (select 1 from public.planos where codigo = p_plano and not ativo)
     and not exists (select 1 from public.assinaturas where salao_id = p_salao and plano = p_plano)
     and not public.is_super() then
    raise exception 'Este plano não está mais à venda. Escolha um dos planos da tela.'
      using errcode = 'check_violation';
  end if;
  if public.is_super() then return; end if;
  select (recursos ->> 'pedidos_faixa')::int, nome into v_faixa, v_nome
    from public.planos where codigo = p_plano;
  if v_faixa is null then return; end if;
  v_exigido := public.plano_exigido_pela_faixa(p_salao);
  select coalesce((recursos ->> 'pedidos_faixa')::int, 2147483647), nome into v_faixa_ex, v_nome_ex
    from public.planos where codigo = v_exigido;
  if v_exigido is not null and v_faixa_ex > v_faixa then
    raise exception 'Nos dois últimos meses o restaurante passou de % pedidos, a faixa do %. A renovação é no plano %.',
      public.milhar(v_faixa), v_nome, v_nome_ex
      using errcode = 'check_violation';
  end if;
end $$;
revoke all on function public.exigir_plano_a_venda(uuid, text) from public, anon, authenticated;
grant execute on function public.exigir_plano_a_venda(uuid, text) to service_role;
create or replace function public.faixa_de_pedidos(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_plano   text;
  v_rec     jsonb;
  v_exigido text;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  v_plano := public.plano_efetivo(p_salao);
  select recursos into v_rec from public.planos where codigo = v_plano;
  v_exigido := public.plano_exigido_pela_faixa(p_salao);
  return jsonb_build_object(
    'plano',        v_plano,
    'faixa',        (v_rec ->> 'pedidos_faixa')::int,
    'tetoGratis',   (v_rec ->> 'pedidos_mes')::int,
    'noMes',        public.pedidos_do_mes(p_salao, 0),
    'mesPassado',   public.pedidos_do_mes(p_salao, 1),
    'retrasado',    public.pedidos_do_mes(p_salao, 2),
    'exigido',      v_exigido,
    'exigidoNome',  (select nome from public.planos where codigo = v_exigido),
    'exigidoFaixa', (select (recursos ->> 'pedidos_faixa')::int from public.planos where codigo = v_exigido),
    'exigidoPreco', (select preco_mes from public.planos where codigo = v_exigido));
end $$;
revoke all on function public.faixa_de_pedidos(uuid) from public, anon;
grant execute on function public.faixa_de_pedidos(uuid) to authenticated;

create or replace function public.painel_grafico(p_salao uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso  text;
  v_hoje  date;
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  select fuso into v_fuso from public.saloes where id = p_salao;
  v_fuso := coalesce(v_fuso, 'America/Sao_Paulo');
  v_hoje := (now() at time zone v_fuso)::date;
  return jsonb_build_object(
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
    'pendentes', (
      select count(*) from public.pedidos p
       where p.salao_id = p_salao and p.status = 'recebido'
         and not (p.pago_online and p.pago_em is null)),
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
revoke all on function public.painel_grafico(uuid) from public, anon;
grant execute on function public.painel_grafico(uuid) to authenticated;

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
  if exists (select 1 from unnest(v_ids) i
              where not exists (select 1 from public.produto_opcoes o
                                  join public.produto_grupos gg on gg.id = o.grupo_id
                                 where o.id = i and gg.produto_id = p_produto and o.ativo)) then
    raise exception 'Uma das opções escolhidas não está mais disponível. Confira o pedido.'
      using errcode = 'check_violation';
  end if;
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
revoke all on function public.grupos_do_produto(uuid) from public, anon, authenticated;
revoke all on function public.salvar_opcoes_do_produto(uuid, jsonb, int) from public, anon;
grant execute on function public.salvar_opcoes_do_produto(uuid, jsonb, int) to authenticated;
revoke all on function public.preco_com_opcoes(uuid, numeric, jsonb) from public, anon, authenticated;

alter table public.produto_grupos add column if not exists repetir boolean not null default false;
create or replace function public.grupos_do_produto(p_produto uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', g.id, 'nome', g.nome, 'min', g.min, 'max', g.max, 'regra', g.regra,
           'contaGratis', g.conta_gratis,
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
    if v_min > jsonb_array_length(g->'opcoes')
       and not (coalesce((g->>'repetir')::boolean, false) and v_regra = 'soma') then
      raise exception 'O grupo "%" pede mais escolhas do que tem opções.', v_nome using errcode = 'check_violation';
    end if;
    insert into public.produto_grupos (id, salao_id, produto_id, nome, min, max, regra, ordem,
                                       conta_gratis, repetir)
    values (coalesce(nullif(g->>'id', '')::uuid, gen_random_uuid()), v_salao, p_produto, v_nome,
            v_min, v_max, v_regra, v_og,
            coalesce((g->>'contaGratis')::boolean, true),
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
  if exists (select 1 from unnest(v_ids) i
              where not exists (select 1 from public.produto_opcoes o
                                  join public.produto_grupos gg on gg.id = o.grupo_id
                                 where o.id = i and gg.produto_id = p_produto and o.ativo)) then
    raise exception 'Uma das opções escolhidas não está mais disponível. Confira o pedido.'
      using errcode = 'check_violation';
  end if;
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
  v_livres   jsonb := '{}'::jsonb;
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
  if exists (select 1 from unnest(v_ids) i
              where not exists (select 1 from public.produto_opcoes o
                                  join public.produto_grupos gg on gg.id = o.grupo_id
                                 where o.id = i and gg.produto_id = p_produto and o.ativo)) then
    raise exception 'Uma das opções escolhidas não está mais disponível. Confira o pedido.'
      using errcode = 'check_violation';
  end if;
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
    if g.regra <> 'soma' and v_sel.distintas > 1 then
      v_frac := case v_sel.distintas when 2 then '½' when 3 then '⅓' when 4 then '¼'
                                     else '1/' || v_sel.distintas end;
      select string_agg(v_frac || ' ' || n, ', ') into v_txt from unnest(v_sel.lista) n;
    else
      v_txt := v_sel.nomes;
    end if;
    v_partes := v_partes || (g.nome || ': ' || v_txt);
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
                         'opcoes', i.opcoes,
                         'tempo', i.tempo_preparo, 'pronto', i.pronto_em is not null,
                         'atrasado', public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))
                         order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       and p.status <> 'aguardando_pagamento'
       and not (p.pago_online and p.pago_em is null)
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;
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

alter table public.pedidos add column if not exists cancelado_perfil uuid
  references public.perfis(id) on delete set null;
alter table public.pedidos add column if not exists cancelado_autorizou uuid
  references public.perfis(id) on delete set null;
alter table public.pedidos add column if not exists cancelado_etapa text;
create table if not exists public.senhas_gerente (
  salao_id  uuid not null references public.saloes(id) on delete cascade,
  perfil_id uuid not null references public.perfis(id) on delete cascade,
  sal       text not null,
  hash      text not null,
  criada_em timestamptz not null default now(),
  primary key (salao_id, perfil_id)
);
alter table public.senhas_gerente enable row level security;
revoke all on public.senhas_gerente from public, anon, authenticated;
create table if not exists public.senha_gerente_tentativas (
  id        bigserial primary key,
  salao_id  uuid not null references public.saloes(id) on delete cascade,
  perfil_id uuid,
  acertou   boolean not null,
  em        timestamptz not null default now()
);
create index if not exists senha_gerente_tentativas_quem on public.senha_gerente_tentativas (perfil_id, em);
alter table public.senha_gerente_tentativas enable row level security;
revoke all on public.senha_gerente_tentativas from public, anon, authenticated;
create or replace function public.hash_senha_gerente(p_sal text, p_senha text)
returns text language sql immutable set search_path = public as $$
  select encode(sha256(convert_to(p_sal || ':' || p_senha, 'UTF8')), 'hex')
$$;
revoke all on function public.hash_senha_gerente(text, text) from public, anon, authenticated;
create or replace function public.definir_senha_gerente(p_salao uuid, p_senha text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_senha text := btrim(coalesce(p_senha, '')); v_sal text;
begin
  if auth.uid() is null or not public.e_gestor(p_salao) then
    raise exception 'Só o dono ou quem administra tem senha de gerente.'
      using errcode = 'insufficient_privilege';
  end if;
  if v_senha = '' then
    delete from public.senhas_gerente where salao_id = p_salao and perfil_id = auth.uid();
    return jsonb_build_object('ok', true, 'tem', false);
  end if;
  if v_senha !~ '^[0-9]{4,8}$' then
    raise exception 'A senha do gerente tem de 4 a 8 números.' using errcode = 'check_violation';
  end if;
  if v_senha ~ '^(.)\1+$' or strpos('0123456789012345678909876543210', v_senha) > 0 then
    raise exception 'Escolha uma senha menos óbvia (nada de 1111 ou 1234).' using errcode = 'check_violation';
  end if;
  v_sal := gen_random_uuid()::text;
  insert into public.senhas_gerente (salao_id, perfil_id, sal, hash)
  values (p_salao, auth.uid(), v_sal, public.hash_senha_gerente(v_sal, v_senha))
  on conflict (salao_id, perfil_id) do update
     set sal = excluded.sal, hash = excluded.hash, criada_em = now();
  return jsonb_build_object('ok', true, 'tem', true);
end $$;
revoke all on function public.definir_senha_gerente(uuid, text) from public, anon;
grant execute on function public.definir_senha_gerente(uuid, text) to authenticated;
create or replace function public.senha_gerente_status(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste estabelecimento.' using errcode = 'insufficient_privilege';
  end if;
  return jsonb_build_object(
    'minha', exists (select 1 from public.senhas_gerente s
                      where s.salao_id = p_salao and s.perfil_id = auth.uid()),
    'alguma', exists (select 1 from public.senhas_gerente s
                        join public.vinculos v on v.perfil_id = s.perfil_id and v.salao_id = s.salao_id
                       where s.salao_id = p_salao and v.status = 'ativo' and v.papel in ('dono', 'admin')));
end $$;
revoke all on function public.senha_gerente_status(uuid) from public, anon;
grant execute on function public.senha_gerente_status(uuid) to authenticated;
create or replace function public.conferir_senha_gerente(p_salao uuid, p_senha text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_erros int; v_dono uuid;
begin
  select count(*) into v_erros from public.senha_gerente_tentativas t
   where t.perfil_id = auth.uid() and t.salao_id = p_salao and not t.acertou
     and t.em > now() - interval '15 minutes'
     and t.em > coalesce((select max(t2.em) from public.senha_gerente_tentativas t2
                           where t2.perfil_id = auth.uid() and t2.salao_id = p_salao and t2.acertou),
                         '-infinity'::timestamptz);
  if v_erros >= 5 then
    return jsonb_build_object('perfil', null, 'travado', true, 'restam', 0);
  end if;
  select s.perfil_id into v_dono
    from public.senhas_gerente s
    join public.vinculos v on v.perfil_id = s.perfil_id and v.salao_id = s.salao_id
   where s.salao_id = p_salao and v.status = 'ativo' and v.papel in ('dono', 'admin')
     and s.hash = public.hash_senha_gerente(s.sal, btrim(coalesce(p_senha, '')))
   limit 1;
  insert into public.senha_gerente_tentativas (salao_id, perfil_id, acertou)
  values (p_salao, auth.uid(), v_dono is not null);
  return jsonb_build_object('perfil', v_dono, 'travado', v_dono is null and v_erros + 1 >= 5,
                            'restam', case when v_dono is null then greatest(0, 4 - v_erros) end);
end $$;
revoke all on function public.conferir_senha_gerente(uuid, text) from public, anon, authenticated;
drop function if exists public.mudar_status_pedido(uuid, text, text);
create or replace function public.mudar_status_pedido(
  p_pedido uuid, p_status text, p_motivo text default null, p_senha text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v    public.pedidos;
  c    jsonb;
  pode text[];
  v_motivo text;
  v_autorizou uuid;
  v_conf jsonb;
  v_quem text;
  v_aut text;
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.e_equipe(v.salao_id) then
    raise exception 'Sem permissão neste estabelecimento.'
      using errcode = 'insufficient_privilege';
  end if;
  pode := case v.status
    when 'recebido'   then array['em_preparo', 'cancelado']
    when 'em_preparo' then array[case v.tipo_entrega when 'entrega' then 'saiu' else 'pronto' end,
                                 'entregue', 'cancelado']
    when 'saiu'       then array['entregue', 'cancelado']
    when 'pronto'     then array['entregue', 'cancelado']
    else array[]::text[] end;
  if not (p_status = any(pode)) then
    raise exception 'Este pedido está "%" e não pode ir para "%".', v.status, p_status
      using errcode = 'check_violation';
  end if;
  if p_status = 'cancelado' then
    v_motivo := nullif(left(btrim(coalesce(p_motivo, '')), 200), '');
    if v_motivo is null or length(v_motivo) < 3 then
      raise exception 'Escreva o motivo do cancelamento.' using errcode = 'check_violation';
    end if;
    if v.status <> 'recebido' then
      if public.e_gestor(v.salao_id) then
        v_autorizou := auth.uid();
      else
        if nullif(btrim(coalesce(p_senha, '')), '') is null then
          return jsonb_build_object('ok', false, 'precisa', 'senha');
        end if;
        v_conf := public.conferir_senha_gerente(v.salao_id, p_senha);
        if v_conf ->> 'perfil' is null then
          return jsonb_build_object('ok', false, 'erro', 'senha',
            'travado', (v_conf ->> 'travado')::boolean, 'restam', (v_conf ->> 'restam')::int);
        end if;
        v_autorizou := (v_conf ->> 'perfil')::uuid;
      end if;
    end if;
  end if;
  update public.pedidos set
    status       = p_status,
    aceito_em    = case when p_status = 'em_preparo' then now() else aceito_em end,
    saiu_em      = case when p_status = 'saiu' then now() else saiu_em end,
    pronto_em    = case when p_status = 'pronto' then now() else pronto_em end,
    entregue_em  = case when p_status = 'entregue' then now() else entregue_em end,
    cancelado_em = case when p_status = 'cancelado' then now() else cancelado_em end,
    cancelado_por = case when p_status = 'cancelado' then 'casa' else cancelado_por end,
    cancelado_perfil = case when p_status = 'cancelado' then auth.uid() else cancelado_perfil end,
    cancelado_autorizou = case when p_status = 'cancelado' then v_autorizou else cancelado_autorizou end,
    cancelado_etapa = case when p_status = 'cancelado' then v.status else cancelado_etapa end,
    motivo       = case when p_status = 'cancelado' then v_motivo else motivo end
   where id = v.id;
  update public.notificacoes set status = 'cancelado', motivo = 'o pedido mudou de etapa'
   where pedido_id = v.id and status = 'pendente';
  c := public.cfg_pedidos(v.salao_id);
  if (c->>'avisarCliente')::boolean then
    perform public.enfileirar_pedido(v.id, case p_status
        when 'em_preparo' then 'pedido_confirmado'
        when 'saiu'       then 'pedido_a_caminho'
        when 'pronto'     then 'pedido_pronto'
        when 'cancelado'  then 'pedido_cancelado' end, v.telefone)
      where p_status <> 'entregue';
  end if;
  if p_status = 'cancelado' and v.status <> 'recebido' then
    select nullif(btrim(nome), '') into v_quem from public.perfis where id = auth.uid();
    if v_autorizou is distinct from auth.uid() then
      select nullif(btrim(nome), '') into v_aut from public.perfis where id = v_autorizou;
    end if;
    perform public.push_avisar(v.salao_id,
      array(select x.perfil_id from public.vinculos x
             where x.salao_id = v.salao_id and x.status = 'ativo' and x.papel in ('dono', 'admin')
               and x.perfil_id is distinct from auth.uid()),
      'Pedido cancelado',
      '#' || v.numero || ' · R$ ' || replace(to_char(coalesce(v.total, 0), 'FM999990.00'), '.', ',')
        || ' · por ' || coalesce(v_quem, 'alguém da equipe')
        || case when v_aut is not null then ' (senha de ' || v_aut || ')' else '' end
        || ' · ' || v_motivo,
      './app.html#pedidos',
      'cancelado:' || v.id);
  end if;
  return jsonb_build_object('ok', true, 'status', p_status,
    'devolverPix', p_status = 'cancelado' and coalesce(v.pago_online, false) and v.pago_em is not null);
end $$;
revoke all on function public.mudar_status_pedido(uuid, text, text, text) from public, anon;
grant execute on function public.mudar_status_pedido(uuid, text, text, text) to authenticated;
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
                         'opcoes', i.opcoes,
                         'tempo', i.tempo_preparo, 'pronto', i.pronto_em is not null,
                         'atrasado', public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))
                         order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
       and p.status <> 'aguardando_pagamento'
       and not (p.pago_online and p.pago_em is null)
       and (p.status not in ('entregue', 'cancelado')
            or p.criado_em > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 24 * 31))))
  ), '[]'::jsonb);
end $$;
create or replace function public.relatorio_cancelamentos(p_salao uuid, p_de date, p_ate date)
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
  return (
    with c as (
      select p.*,
             case when p.cancelado_por = 'cliente' then 'O cliente, pelo link'
                  else coalesce((select nullif(btrim(x.nome), '') from public.perfis x where x.id = p.cancelado_perfil),
                                'Equipe (sem registro)') end as quem,
             (select nullif(btrim(x.nome), '') from public.perfis x
               where x.id = p.cancelado_autorizou and p.cancelado_autorizou is distinct from p.cancelado_perfil) as autorizou,
             case when p.cancelado_por = 'cliente' then 'O cliente cancelou pelo link'
                  else coalesce(nullif(btrim(split_part(coalesce(p.motivo, ''), ':', 1)), ''), 'Sem motivo') end as grupo,
             coalesce(p.cancelado_etapa, 'recebido') <> 'recebido' as depois
        from public.pedidos p
       where p.salao_id = p_salao and p.status = 'cancelado'
         and p.cancelado_em >= v_ini and p.cancelado_em < v_fim
    )
    select jsonb_build_object(
      'qtd', (select count(*) from c),
      'valor', (select coalesce(sum(total), 0) from c),
      'depoisDoAceite', (select count(*) from c where depois),
      'valorDepoisDoAceite', (select coalesce(sum(total), 0) from c where depois),
      'peloCliente', (select count(*) from c where cancelado_por = 'cliente'),
      'pixDevolver', (select count(*) from c where coalesce(pago_online, false) and pago_em is not null),
      'porMotivo', coalesce((select jsonb_agg(jsonb_build_object('motivo', grupo, 'qtd', n, 'valor', v) order by n desc, lower(grupo))
                               from (select grupo, count(*) n, sum(total) v from c group by grupo) m), '[]'::jsonb),
      'porPessoa', coalesce((select jsonb_agg(jsonb_build_object('nome', quem, 'qtd', n, 'depois', d, 'valor', v)
                                              order by n desc, lower(quem))
                               from (select quem, count(*) n, count(*) filter (where depois) d, sum(total) v
                                       from c group by quem) m), '[]'::jsonb),
      'lista', coalesce((select jsonb_agg(jsonb_build_object(
                           'numero', numero, 'quando', cancelado_em, 'cliente', nome, 'total', total,
                           'motivo', motivo, 'etapa', coalesce(cancelado_etapa, 'recebido'),
                           'quem', quem, 'autorizou', autorizou,
                           'pixDevolver', coalesce(pago_online, false) and pago_em is not null)
                           order by cancelado_em desc)
                           from (select * from c order by cancelado_em desc limit 50) l), '[]'::jsonb))
  );
end $$;
revoke all on function public.relatorio_cancelamentos(uuid, date, date) from public, anon;
grant execute on function public.relatorio_cancelamentos(uuid, date, date) to authenticated;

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
                'opcoes', i.opcoes) order by i.ordem), '[]'::jsonb)
                from public.pedido_itens i where i.pedido_id = p.id),
    'casa', s.nome, 'slug', s.slug, 'whatsapp', coalesce(s.whatsapp, s.telefone),
    'tempo', public.cfg_pedidos(s.id)->>'tempo')
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.token = p_token
$$;
revoke all on function public.meu_pedido(uuid) from public;
grant execute on function public.meu_pedido(uuid) to anon, authenticated;

create or replace function public.pedidos_do_periodo(p_salao uuid, p_de date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso text;
  v_ini  timestamptz;
  v_fim  timestamptz;
  v_lim  constant int := 20000;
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

create table if not exists public.chamados (
  id               uuid primary key default gen_random_uuid(),
  numero           bigint generated by default as identity unique,
  salao_id         uuid not null references public.saloes(id) on delete cascade,
  aberto_por       uuid references public.perfis(id) on delete set null,
  assunto          text not null check (length(btrim(assunto)) between 3 and 120),
  tela             text check (tela is null or length(tela) <= 80),
  aparelho         text check (aparelho is null or length(aparelho) <= 120),
  status           text not null default 'aberto'
                   check (status in ('aberto', 'respondido', 'fechado')),
  criado_em        timestamptz not null default now(),
  atualizado_em    timestamptz not null default now(),
  fechado_em       timestamptz,
  lido_suporte_em  timestamptz
);
create index if not exists ix_chamados_salao on public.chamados(salao_id, atualizado_em desc);
create index if not exists ix_chamados_vivos on public.chamados(atualizado_em desc) where status <> 'fechado';
create table if not exists public.chamado_mensagens (
  id          uuid primary key default gen_random_uuid(),
  chamado_id  uuid not null references public.chamados(id) on delete cascade,
  de          text not null check (de in ('restaurante', 'suporte')),
  autor       uuid references public.perfis(id) on delete set null,
  autor_nome  text,
  texto       text not null check (length(btrim(texto)) between 1 and 4000),
  criado_em   timestamptz not null default now()
);
create index if not exists ix_chamado_mensagens on public.chamado_mensagens(chamado_id, criado_em);
create table if not exists public.chamado_lidos (
  chamado_id  uuid not null references public.chamados(id) on delete cascade,
  perfil_id   uuid not null references public.perfis(id) on delete cascade,
  lido_em     timestamptz not null default now(),
  primary key (chamado_id, perfil_id)
);
alter table public.chamados enable row level security;
alter table public.chamado_mensagens enable row level security;
alter table public.chamado_lidos enable row level security;
revoke all on public.chamados from public, anon, authenticated;
revoke all on public.chamado_mensagens from public, anon, authenticated;
revoke all on public.chamado_lidos from public, anon, authenticated;
create or replace function public.chamado_meu(p_chamado uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((
    select public.papel_no_salao(c.salao_id) in ('dono', 'admin')
        or (public.papel_no_salao(c.salao_id) is not null and c.aberto_por = auth.uid())
      from public.chamados c where c.id = p_chamado), false)
$$;
revoke all on function public.chamado_meu(uuid) from public, anon, authenticated;
create or replace function public.chamado_nome_de(p_perfil uuid)
returns text language sql stable security definer set search_path = public as $$
  select coalesce((select nullif(btrim(p.nome), '') from public.perfis p where p.id = p_perfil), 'Equipe')
$$;
revoke all on function public.chamado_nome_de(uuid) from public, anon, authenticated;
create or replace function public.chamado_json(p_chamado uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', c.id, 'numero', c.numero, 'salaoId', c.salao_id,
    'salao', s.nome, 'slug', s.slug,
    'assunto', c.assunto, 'tela', c.tela, 'aparelho', c.aparelho, 'status', c.status,
    'criadoEm', c.criado_em, 'atualizadoEm', c.atualizado_em, 'fechadoEm', c.fechado_em,
    'abertoPor', public.chamado_nome_de(c.aberto_por),
    'mensagens', coalesce((select jsonb_agg(jsonb_build_object(
        'id', m.id, 'de', m.de, 'autor', m.autor_nome, 'texto', m.texto, 'criadoEm', m.criado_em)
        order by m.criado_em, m.id)
      from public.chamado_mensagens m where m.chamado_id = c.id), '[]'::jsonb))
  from public.chamados c join public.saloes s on s.id = c.salao_id
  where c.id = p_chamado
$$;
revoke all on function public.chamado_json(uuid) from public, anon, authenticated;
create or replace function public.abrir_chamado(
  p_salao uuid, p_assunto text, p_texto text,
  p_tela text default null, p_aparelho text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_assunto text := btrim(coalesce(p_assunto, ''));
  v_texto   text := btrim(coalesce(p_texto, ''));
  v_id uuid; v_num bigint;
begin
  if auth.uid() is null then
    raise exception 'Entre de novo para falar com o suporte.' using errcode = 'insufficient_privilege';
  end if;
  if p_salao is null or public.papel_no_salao(p_salao) is null then
    raise exception 'Só a equipe do restaurante abre chamado. No modo suporte, responda pelo painel da plataforma.'
      using errcode = 'insufficient_privilege';
  end if;
  if length(v_assunto) < 3 or length(v_assunto) > 120 then
    raise exception 'Escreva o assunto em poucas palavras (de 3 a 120 letras).' using errcode = 'check_violation';
  end if;
  if length(v_texto) < 3 or length(v_texto) > 4000 then
    raise exception 'Conte o que aconteceu (até 4.000 letras).' using errcode = 'check_violation';
  end if;
  if (select count(*) from public.chamados c
       where c.salao_id = p_salao and c.criado_em > now() - interval '24 hours') >= 10 then
    raise exception 'Muitos chamados abertos hoje. Escreva no chamado que já está aberto.'
      using errcode = 'check_violation';
  end if;
  insert into public.chamados (salao_id, aberto_por, assunto, tela, aparelho)
       values (p_salao, auth.uid(), v_assunto,
               nullif(left(btrim(coalesce(p_tela, '')), 80), ''),
               nullif(left(btrim(coalesce(p_aparelho, '')), 120), ''))
    returning id, numero into v_id, v_num;
  insert into public.chamado_mensagens (chamado_id, de, autor, autor_nome, texto)
       values (v_id, 'restaurante', auth.uid(), public.chamado_nome_de(auth.uid()), v_texto);
  insert into public.chamado_lidos (chamado_id, perfil_id) values (v_id, auth.uid())
  on conflict (chamado_id, perfil_id) do update set lido_em = now();
  return jsonb_build_object('ok', true, 'id', v_id, 'numero', v_num);
end $$;
create or replace function public.chamados_do_restaurante(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_gestor boolean;
begin
  if auth.uid() is null or p_salao is null or public.papel_no_salao(p_salao) is null then
    raise exception 'Só a equipe do restaurante vê os chamados dele.' using errcode = 'insufficient_privilege';
  end if;
  v_gestor := public.papel_no_salao(p_salao) in ('dono', 'admin');
  return coalesce((select jsonb_agg(x.j order by x.atualizado_em desc) from (
    select c.atualizado_em, jsonb_build_object(
      'id', c.id, 'numero', c.numero, 'assunto', c.assunto, 'status', c.status,
      'criadoEm', c.criado_em, 'atualizadoEm', c.atualizado_em,
      'abertoPor', public.chamado_nome_de(c.aberto_por), 'meu', c.aberto_por = auth.uid(),
      'ultima', (select jsonb_build_object('de', m.de, 'texto', left(m.texto, 160), 'criadoEm', m.criado_em)
                   from public.chamado_mensagens m where m.chamado_id = c.id
                  order by m.criado_em desc, m.id desc limit 1),
      'novo', exists (select 1 from public.chamado_mensagens m
                       where m.chamado_id = c.id and m.de = 'suporte'
                         and m.criado_em > coalesce((select l.lido_em from public.chamado_lidos l
                                                      where l.chamado_id = c.id and l.perfil_id = auth.uid()),
                                                    '-infinity'::timestamptz))) as j
      from public.chamados c
     where c.salao_id = p_salao and (v_gestor or c.aberto_por = auth.uid())
     order by c.atualizado_em desc limit 50) x), '[]'::jsonb);
end $$;
create or replace function public.ver_chamado(p_chamado uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or not public.chamado_meu(p_chamado) then
    raise exception 'Este chamado não é seu, ou não existe mais.' using errcode = 'insufficient_privilege';
  end if;
  insert into public.chamado_lidos (chamado_id, perfil_id) values (p_chamado, auth.uid())
  on conflict (chamado_id, perfil_id) do update set lido_em = now();
  return public.chamado_json(p_chamado);
end $$;
create or replace function public.responder_chamado(p_chamado uuid, p_texto text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_texto text := btrim(coalesce(p_texto, '')); v_salao uuid;
begin
  if auth.uid() is null or not public.chamado_meu(p_chamado) then
    raise exception 'Este chamado não é seu, ou não existe mais.' using errcode = 'insufficient_privilege';
  end if;
  if length(v_texto) < 1 or length(v_texto) > 4000 then
    raise exception 'Escreva a mensagem (até 4.000 letras).' using errcode = 'check_violation';
  end if;
  select c.salao_id into v_salao from public.chamados c where c.id = p_chamado;
  if (select count(*) from public.chamado_mensagens m join public.chamados c on c.id = m.chamado_id
       where c.salao_id = v_salao and m.de = 'restaurante' and m.criado_em > now() - interval '1 hour') >= 60 then
    raise exception 'Muitas mensagens em pouco tempo. Espere a resposta do suporte.' using errcode = 'check_violation';
  end if;
  insert into public.chamado_mensagens (chamado_id, de, autor, autor_nome, texto)
       values (p_chamado, 'restaurante', auth.uid(), public.chamado_nome_de(auth.uid()), v_texto);
  update public.chamados set status = 'aberto', fechado_em = null, atualizado_em = now()
   where id = p_chamado;
  insert into public.chamado_lidos (chamado_id, perfil_id) values (p_chamado, auth.uid())
  on conflict (chamado_id, perfil_id) do update set lido_em = now();
  return public.chamado_json(p_chamado);
end $$;
create or replace function public.fechar_chamado(p_chamado uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or not public.chamado_meu(p_chamado) then
    raise exception 'Este chamado não é seu, ou não existe mais.' using errcode = 'insufficient_privilege';
  end if;
  update public.chamados set status = 'fechado', fechado_em = now(), atualizado_em = now()
   where id = p_chamado and status <> 'fechado';
  return public.chamado_json(p_chamado);
end $$;
create or replace function public.chamados_no_sino(p_salao uuid)
returns int language plpgsql stable security definer set search_path = public as $$
declare v_gestor boolean;
begin
  if auth.uid() is null or p_salao is null or public.papel_no_salao(p_salao) is null then
    return 0;
  end if;
  v_gestor := public.papel_no_salao(p_salao) in ('dono', 'admin');
  return (select count(*) from public.chamados c
           where c.salao_id = p_salao and (v_gestor or c.aberto_por = auth.uid())
             and exists (select 1 from public.chamado_mensagens m
                          where m.chamado_id = c.id and m.de = 'suporte'
                            and m.criado_em > coalesce((select l.lido_em from public.chamado_lidos l
                                                         where l.chamado_id = c.id and l.perfil_id = auth.uid()),
                                                       '-infinity'::timestamptz)));
end $$;
revoke all on function public.abrir_chamado(uuid, text, text, text, text) from public, anon;
revoke all on function public.chamados_do_restaurante(uuid) from public, anon;
revoke all on function public.ver_chamado(uuid) from public, anon;
revoke all on function public.responder_chamado(uuid, text) from public, anon;
revoke all on function public.fechar_chamado(uuid) from public, anon;
revoke all on function public.chamados_no_sino(uuid) from public, anon;
grant execute on function public.abrir_chamado(uuid, text, text, text, text) to authenticated;
grant execute on function public.chamados_do_restaurante(uuid) to authenticated;
grant execute on function public.ver_chamado(uuid) to authenticated;
grant execute on function public.responder_chamado(uuid, text) to authenticated;
grant execute on function public.fechar_chamado(uuid) to authenticated;
grant execute on function public.chamados_no_sino(uuid) to authenticated;
create or replace function public.chamados_plataforma()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê os chamados de suporte.' using errcode = 'insufficient_privilege';
  end if;
  return coalesce((select jsonb_agg(x.j order by x.espera desc, x.atualizado_em desc) from (
    select c.status = 'aberto' as espera, c.atualizado_em, jsonb_build_object(
      'id', c.id, 'numero', c.numero, 'salaoId', c.salao_id, 'salao', s.nome, 'slug', s.slug,
      'assunto', c.assunto, 'tela', c.tela, 'status', c.status,
      'criadoEm', c.criado_em, 'atualizadoEm', c.atualizado_em,
      'abertoPor', public.chamado_nome_de(c.aberto_por),
      'ultima', (select jsonb_build_object('de', m.de, 'texto', left(m.texto, 160), 'criadoEm', m.criado_em)
                   from public.chamado_mensagens m where m.chamado_id = c.id
                  order by m.criado_em desc, m.id desc limit 1),
      'novo', exists (select 1 from public.chamado_mensagens m
                       where m.chamado_id = c.id and m.de = 'restaurante'
                         and m.criado_em > coalesce(c.lido_suporte_em, '-infinity'::timestamptz))) as j
      from public.chamados c join public.saloes s on s.id = c.salao_id
     where c.status <> 'fechado' or c.fechado_em > now() - interval '30 days'
     order by (c.status = 'aberto') desc, c.atualizado_em desc limit 200) x), '[]'::jsonb);
end $$;
create or replace function public.ver_chamado_plataforma(p_chamado uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma vê os chamados de suporte.' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from public.chamados c where c.id = p_chamado) then
    raise exception 'Este chamado não existe mais.' using errcode = 'check_violation';
  end if;
  update public.chamados set lido_suporte_em = now() where id = p_chamado;
  return public.chamado_json(p_chamado);
end $$;
create or replace function public.responder_chamado_plataforma(
  p_chamado uuid, p_texto text, p_fechar boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_texto text := btrim(coalesce(p_texto, '')); c record; v_msg uuid;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma responde os chamados.' using errcode = 'insufficient_privilege';
  end if;
  if length(v_texto) < 1 or length(v_texto) > 4000 then
    raise exception 'Escreva a resposta (até 4.000 letras).' using errcode = 'check_violation';
  end if;
  select * into c from public.chamados where id = p_chamado;
  if not found then
    raise exception 'Este chamado não existe mais.' using errcode = 'check_violation';
  end if;
  insert into public.chamado_mensagens (chamado_id, de, autor, autor_nome, texto)
       values (p_chamado, 'suporte', auth.uid(), 'Suporte PediHub', v_texto)
    returning id into v_msg;
  update public.chamados
     set status = case when coalesce(p_fechar, false) then 'fechado' else 'respondido' end,
         fechado_em = case when coalesce(p_fechar, false) then now() else null end,
         atualizado_em = now(), lido_suporte_em = now()
   where id = p_chamado;
  if c.aberto_por is not null then
    begin
      perform public.push_avisar(c.salao_id, array[c.aberto_por],
        'O suporte respondeu',
        'Chamado #' || c.numero || ': ' || left(c.assunto, 150),
        './app.html#suporte', 'chamado:' || v_msg);
    exception when others then
      null;
    end;
  end if;
  return public.chamado_json(p_chamado);
end $$;
create or replace function public.fechar_chamado_plataforma(p_chamado uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_super() then
    raise exception 'Só a plataforma fecha os chamados por aqui.' using errcode = 'insufficient_privilege';
  end if;
  update public.chamados set status = 'fechado', fechado_em = now(), atualizado_em = now(),
                             lido_suporte_em = now()
   where id = p_chamado and status <> 'fechado';
  return public.chamado_json(p_chamado);
end $$;
revoke all on function public.chamados_plataforma() from public, anon;
revoke all on function public.ver_chamado_plataforma(uuid) from public, anon;
revoke all on function public.responder_chamado_plataforma(uuid, text, boolean) from public, anon;
revoke all on function public.fechar_chamado_plataforma(uuid) from public, anon;
grant execute on function public.chamados_plataforma() to authenticated;
grant execute on function public.ver_chamado_plataforma(uuid) to authenticated;
grant execute on function public.responder_chamado_plataforma(uuid, text, boolean) to authenticated;
grant execute on function public.fechar_chamado_plataforma(uuid) to authenticated;

alter table public.pedidos add column if not exists taxa_a_combinar boolean not null default false;
alter table public.pedidos add column if not exists taxa_combinada_em timestamptz;
alter table public.pedidos add column if not exists localizacao jsonb;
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
    'pixOnline', coalesce(case when p->>'pixOnline' in ('true','false') then (p->>'pixOnline')::boolean end, false),
    'cardapio', jsonb_build_object(
       'estilo',  case when p->'cardapio'->>'estilo' = 'lista' then 'lista' else 'fotos' end,
       'numerar', coalesce(case when p->'cardapio'->>'numerar' in ('true','false')
                                then (p->'cardapio'->>'numerar')::boolean end, false),
       'fixar',   coalesce(case when p->'cardapio'->>'fixar' in ('true','false')
                                then (p->'cardapio'->>'fixar')::boolean end, true)),
    'segmento', case when p->>'segmento' in ('restaurante','lanchonete','hamburgueria','pizzaria',
                        'acaiteria','pastelaria','padaria','cafeteria','doceria','sorveteria',
                        'marmitaria','espetaria','bar','adega','food_truck')
                     then p->>'segmento' else 'restaurante' end,
    'aniversario', coalesce(case when p->>'aniversario' in ('true','false')
                                 then (p->>'aniversario')::boolean end, true),
    'foraDaLista', coalesce(case when p->>'foraDaLista' in ('true','false')
                                 then (p->>'foraDaLista')::boolean end, true),
    'localizacao', case when p->>'localizacao' in ('fora', 'pedir', 'exigir')
                        then p->>'localizacao' else 'pedir' end,
    'avisarCliente', coalesce((p->>'avisarCliente')::boolean, true),
    'avisarCasa',    coalesce((p->>'avisarCasa')::boolean, true),
    'mesas', least(greatest(coalesce(case when p->>'mesas' ~ '^[0-9]{1,3}$' then (p->>'mesas')::int end, 0), 0), 200),
    'entregadores', coalesce((select jsonb_agg(left(btrim(e), 40)) from jsonb_array_elements_text(
                       case when jsonb_typeof(p->'entregadores') = 'array' then p->'entregadores' else '[]'::jsonb end) e
                      where btrim(e) <> ''), '[]'::jsonb),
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
  v_online   boolean := false;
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
  v_combinar boolean := false;
  v_local    jsonb;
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
  v_tel  := public.telefone_nacional(p_pedido->>'telefone');
  if v_nome is null then
    raise exception 'Diga o seu nome para o pedido.' using errcode = 'check_violation';
  end if;
  if ((v_link and coalesce(p_pedido->>'entrega', '') <> 'mesa') or v_tel is not null)
     and (v_tel is null or length(v_tel) < 10 or length(v_tel) > 13) then
    raise exception 'Confira o WhatsApp: precisa do DDD.' using errcode = 'check_violation';
  end if;
  v_tel := coalesce(v_tel, '');
  v_modo := p_pedido->>'entrega';
  if v_modo not in ('entrega', 'retirada', 'mesa') or v_modo is null then
    raise exception 'Escolha entre entrega e retirada.' using errcode = 'check_violation';
  end if;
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
    if v_link and v_local is null and c->>'localizacao' = 'exigir' then
      raise exception 'Para entregar, o % pede a sua localização. Toque em "Usar minha localização" e confirme de novo.', s.nome
        using errcode = 'check_violation';
    end if;
    if not v_link and coalesce(p_pedido->>'taxa', '') <> '' then
      if not (p_pedido->>'taxa') ~ '^[0-9]+([.,][0-9]{1,2})?$' then
        raise exception 'Confira a taxa de entrega.' using errcode = 'check_violation';
      end if;
      v_taxa := replace(p_pedido->>'taxa', ',', '.')::numeric;
    end if;
  end if;
  v_pag := p_pedido->>'pagamento';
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
  for v_item in select value from jsonb_array_elements(p_pedido->'itens') loop
    v_qtd := case when coalesce(v_item->>'quantidade', '') ~ '^[0-9]{1,2}$'
                  then (v_item->>'quantidade')::int end;
    if v_qtd is null or v_qtd < 1 or v_qtd > 99 then
      raise exception 'Confira a quantidade dos itens.' using errcode = 'check_violation';
    end if;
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
  v_cod := nullif(upper(regexp_replace(coalesce(p_pedido->>'cupom', ''), '\s', '', 'g')), '');
  if v_cod is not null then
    v_cupom := public.cupom_do_pedido(s.id, v_cod, v_subtotal, v_tel, true);
    if v_cupom->>'motivo' is not null then
      raise exception '%', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desc := least((v_cupom->>'desconto')::numeric, v_subtotal);
  end if;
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
  if coalesce(new.origem, 'link') <> 'link' then return null; end if;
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
             'taxaACombinar', p.taxa_a_combinar and p.taxa_combinada_em is null,
             'taxaCombinada', p.taxa_a_combinar and p.taxa_combinada_em is not null,
             'local', p.localizacao,
             'observacao', p.observacao, 'motivo', p.motivo,
             'cancelado_por', p.cancelado_por,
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
                         'opcoes', i.opcoes,
                         'tempo', i.tempo_preparo, 'pronto', i.pronto_em is not null,
                         'atrasado', public.item_atrasado(p.status, p.aceito_em, i.tempo_preparo, i.pronto_em))
                         order by i.ordem), '[]'::jsonb)
                         from public.pedido_itens i where i.pedido_id = p.id))
           order by p.criado_em desc)
      from public.pedidos p
     where p.salao_id = p_salao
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
    'taxaACombinar', p.taxa_a_combinar and p.taxa_combinada_em is null,
    'taxaCombinada', p.taxa_a_combinar and p.taxa_combinada_em is not null,
    'cancelado_por', p.cancelado_por,
    'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                'nome', i.nome, 'quantidade', i.quantidade, 'preco', i.preco,
                'observacao', i.observacao,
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
        'local', p.localizacao,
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

create table if not exists public.whatsapp_lojas (
  salao_id      uuid primary key references public.saloes(id) on delete cascade,
  waba_id       text not null check (waba_id ~ '^[0-9]{5,30}$'),
  phone_id      text not null check (phone_id ~ '^[0-9]{5,30}$'),
  telefone      text,
  nome          text,
  token         text,
  pin           text,
  coexistencia  boolean not null default false,
  estado        text not null default 'ligado'
                check (estado in ('ligado','sem_cartao','erro')),
  erro          text,
  modelos       jsonb not null default '{}'::jsonb,
  avisos        jsonb not null default
                '{"pedido_confirmado":true,"pedido_a_caminho":true,"pedido_pronto":true,"pedido_cancelado":true}'::jsonb,
  conectado_em  timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
alter table public.whatsapp_lojas enable row level security;
revoke all on table public.whatsapp_lojas from public, anon, authenticated;
alter table public.notificacoes add column if not exists pela_loja boolean not null default false;
create or replace function public.avisos_da_loja()
returns text[] language sql immutable set search_path = public as $$
  select array['pedido_confirmado','pedido_a_caminho','pedido_pronto','pedido_cancelado']
$$;
create or replace function public.whatsapp_conectado(p_salao uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.whatsapp_lojas w
                  where w.salao_id = p_salao and w.estado = 'ligado' and w.token is not null)
$$;
revoke all on function public.whatsapp_conectado(uuid) from public, anon, authenticated;
create or replace function public.whatsapp_da_loja(p_salao uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare w public.whatsapp_lojas;
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  select * into w from public.whatsapp_lojas where salao_id = p_salao;
  if w.salao_id is null then return jsonb_build_object('conectado', false); end if;
  return jsonb_build_object(
    'conectado', true, 'estado', w.estado, 'erro', w.erro,
    'telefone', w.telefone, 'nome', w.nome, 'coexistencia', w.coexistencia,
    'modelos', w.modelos, 'avisos', w.avisos, 'conectadoEm', w.conectado_em,
    'noMes', (select count(*) from public.notificacoes n
               where n.salao_id = p_salao and n.pela_loja
                 and n.status in ('enviado','entregue','lido')
                 and n.enviado_em >= date_trunc('month', now())));
end $$;
create or replace function public.whatsapp_posso_conectar(p_salao uuid)
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_gestor(p_salao) then
    raise exception 'Só o dono ou quem administra conecta o WhatsApp.' using errcode = 'insufficient_privilege';
  end if;
  return true;
end $$;
create or replace function public.whatsapp_avisos_gravar(p_salao uuid, p_avisos jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v jsonb := '{}'::jsonb; k text;
begin
  perform public.whatsapp_posso_conectar(p_salao);
  foreach k in array public.avisos_da_loja() loop
    if jsonb_typeof(p_avisos -> k) = 'boolean' then v := v || jsonb_build_object(k, p_avisos -> k); end if;
  end loop;
  update public.whatsapp_lojas
     set avisos = avisos || v, atualizado_em = now()
   where salao_id = p_salao
  returning avisos into v;
  if v is null then raise exception 'O WhatsApp desta casa não está conectado.' using errcode = 'check_violation'; end if;
  return v;
end $$;
create or replace function public.whatsapp_avisos_dos_pedidos(p_salao uuid, p_horas int default 24)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.e_equipe(p_salao) then
    raise exception 'Sem permissão neste restaurante.' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from public.whatsapp_lojas where salao_id = p_salao) then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('pedido', n.pedido_id, 'tipo', n.tipo, 'status', n.status,
             'enviadoEm', n.enviado_em, 'erro', n.erro_msg) order by n.quando)
      from public.notificacoes n
     where n.salao_id = p_salao and n.pedido_id is not null
       and n.tipo = any (public.avisos_da_loja())
       and (n.pela_loja or n.status in ('pendente','enviando'))
       and n.quando > now() - make_interval(hours => greatest(1, least(coalesce(p_horas, 24), 72)))), '[]'::jsonb);
end $$;
create or replace function public.whatsapp_loja_gravar(
  p_salao uuid, p_waba text, p_phone text, p_telefone text, p_nome text,
  p_token text, p_coexistencia boolean, p_pin text, p_modelos jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  if coalesce(p_token, '') = '' then
    raise exception 'Faltou o token da Meta.' using errcode = 'check_violation';
  end if;
  insert into public.whatsapp_lojas as w
    (salao_id, waba_id, phone_id, telefone, nome, token, coexistencia, pin, modelos)
  values (p_salao, p_waba, p_phone, left(p_telefone, 40), left(p_nome, 120), p_token,
          coalesce(p_coexistencia, false), p_pin, coalesce(p_modelos, '{}'::jsonb))
  on conflict (salao_id) do update
     set waba_id = excluded.waba_id, phone_id = excluded.phone_id,
         telefone = excluded.telefone, nome = excluded.nome, token = excluded.token,
         coexistencia = excluded.coexistencia, pin = coalesce(excluded.pin, w.pin),
         modelos = excluded.modelos, estado = 'ligado', erro = null,
         conectado_em = case when w.phone_id = excluded.phone_id then w.conectado_em else now() end,
         atualizado_em = now();
end $$;
create or replace function public.whatsapp_loja_ler(p_salao uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('waba', w.waba_id, 'phone', w.phone_id, 'token', w.token, 'pin', w.pin,
           'estado', w.estado, 'modelos', w.modelos, 'telefone', w.telefone, 'nome', w.nome)
    from public.whatsapp_lojas w where w.salao_id = p_salao
$$;
create or replace function public.whatsapp_loja_modelos(p_salao uuid, p_modelos jsonb, p_religar boolean default false)
returns void language sql security definer set search_path = public as $$
  update public.whatsapp_lojas
     set modelos = coalesce(p_modelos, modelos),
         estado = case when p_religar then 'ligado' else estado end,
         erro   = case when p_religar then null else erro end,
         atualizado_em = now()
   where salao_id = p_salao
$$;
create or replace function public.whatsapp_loja_estado(p_salao uuid, p_estado text, p_erro text)
returns void language sql security definer set search_path = public as $$
  update public.whatsapp_lojas
     set estado = p_estado, erro = left(p_erro, 300), atualizado_em = now()
   where salao_id = p_salao and p_estado in ('ligado','sem_cartao','erro')
$$;
create or replace function public.whatsapp_loja_desligar(p_salao uuid)
returns void language sql security definer set search_path = public as $$
  delete from public.whatsapp_lojas where salao_id = p_salao
$$;
drop function if exists public.notificacao_proxima_loja(int, uuid);
create or replace function public.notificacao_proxima_loja(p_lote int default 1)
returns table (id uuid, salao_id uuid, destino text, corpo text, tipo text,
               modelo text, variaveis jsonb, phone_id text, token text)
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
     order by n.quando
     limit greatest(1, p_lote)
     for update of n skip locked)
  update public.notificacoes n
     set status = 'enviando', tentativas = n.tentativas + 1,
         proxima_em = now() + interval '10 minutes', pela_loja = true
    from alvo, public.whatsapp_lojas w
   where n.id = alvo.id and w.salao_id = n.salao_id
  returning n.id, n.salao_id, n.destino, n.corpo, n.tipo, n.modelo, n.variaveis, w.phone_id, w.token;
end $$;
create or replace function public.notificacao_proxima(p_lote int default 1)
returns table (id uuid, salao_id uuid, destino text, corpo text, tipo text,
               modelo text, variaveis jsonb)
language plpgsql security definer set search_path = public as $$
begin
  update public.notificacoes
     set status = 'cancelado', motivo = 'venceu antes de ser enviada'
   where status = 'pendente' and quando < now() - interval '6 hours';
  update public.notificacoes n
     set status = 'cancelado', motivo = 'o horário já passou'
    from public.agendamentos a
   where n.status = 'pendente'
     and n.tipo in ('confirmacao', 'lembrete', 'novo', 'lembrete_equipe')
     and n.agendamento_id = a.id
     and a.inicio <= now();
  update public.notificacoes
     set status = 'falhou', erro_codigo = 'sem_resposta',
         erro_msg = 'O envio começou e o servidor não respondeu. Não dá para '
                 || 'saber se chegou — por isso não foi repetida, para não '
                 || 'mandar duas vezes.'
   where status = 'enviando'
     and coalesce(proxima_em, quando + interval '1 hour') < now();
  return query
  with alvo as (
    select n.id
      from public.notificacoes n
     where n.status = 'pendente'
       and n.quando <= now()
       and (n.proxima_em is null or n.proxima_em <= now())
       and public.pode_enviar_tipo(n.salao_id, n.tipo)
       and not (n.tipo = any (public.avisos_da_loja())
                and exists (select 1 from public.whatsapp_lojas w where w.salao_id = n.salao_id))
       and not (n.agendamento_id is not null
                and n.quando > now() - interval '1 minute'
                and not exists (select 1 from public.agendamento_servicos s
                                 where s.agendamento_id = n.agendamento_id))
     order by n.quando
     limit greatest(1, p_lote)
     for update skip locked)
  update public.notificacoes n
     set status = 'enviando', tentativas = n.tentativas + 1,
         proxima_em = now() + interval '10 minutes', pela_loja = false
    from alvo
   where n.id = alvo.id
  returning n.id, n.salao_id, n.destino, n.corpo, n.tipo,
            n.modelo, n.variaveis;
end $$;
create or replace function public.pode_enviar_tipo(p_salao uuid, p_tipo text)
returns boolean language sql stable security definer set search_path = public as $$
  select case
    when p_tipo = any (public.avisos_da_loja()) and public.whatsapp_conectado(p_salao) then true
    when p_tipo like 'crediario%'
      then coalesce(public.recurso_bool(p_salao, 'crediario'), false)
           and public.crediario_mensagens_no_mes(p_salao) < public.crediario_teto_mensagens(p_salao)
    when public.teto_mensagens(p_salao) is null then true
    when p_tipo in ('confirmacao', 'lembrete', 'pedido_confirmado',
                    'pedido_a_caminho', 'pedido_pronto', 'pedido_cancelado',
                    'pacote_renovar', 'pacote_pagamento', 'pacote_agenda', 'remarcado')
      then public.mensagens_no_mes(p_salao) < public.teto_mensagens(p_salao)
    else public.mensagens_no_mes(p_salao) < public.teto_mensagens_salao(p_salao)
  end
$$;
create or replace function public.mensagens_no_mes(p_salao uuid)
returns int language sql stable security definer set search_path = public as $$
  with mes as (select c.ini from public.ciclo_mensagens(p_salao) c)
  select ((select count(*)
             from public.notificacoes n, mes
            where n.salao_id = p_salao
              and n.status in ('enviado','entregue','lido')
              and n.enviado_em >= mes.ini
              and n.tipo not like 'crediario%'
              and not n.pela_loja)
        + (select count(*)
             from public.campanha_destinatarios d, mes
            where d.salao_id = p_salao
              and d.status = 'enviado'
              and d.enviado_em >= mes.ini))::int
$$;
create or replace function public.enfileirar_pedido(p_pedido uuid, p_tipo text, p_destino text)
returns void language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido;
  if v.id is null or coalesce(public.so_digitos(p_destino), '') = ''
     or length(public.so_digitos(p_destino)) < 10 then
    return;
  end if;
  if p_tipo = 'pedido_novo' and public.whatsapp_conectado(v.salao_id) then return; end if;
  if exists (select 1 from public.whatsapp_lojas w
              where w.salao_id = v.salao_id and (w.avisos ->> p_tipo)::boolean is false) then
    return;
  end if;
  insert into public.notificacoes
    (salao_id, tipo, destino, cliente_id, pedido_id, quando, corpo, modelo, variaveis, chave)
  values (v.salao_id, p_tipo, public.so_digitos(p_destino),
          case when p_tipo = 'pedido_novo' then null else v.cliente_id end,
          v.id, now(), public.texto_pedido(v.id, p_tipo),
          public.modelo_de(p_tipo), public.variaveis_pedido(v.id, p_tipo),
          p_tipo || ':' || v.id)
  on conflict (salao_id, chave) do nothing;
end $$;
revoke all on function public.whatsapp_da_loja(uuid) from public, anon;
revoke all on function public.whatsapp_posso_conectar(uuid) from public, anon;
revoke all on function public.whatsapp_avisos_gravar(uuid, jsonb) from public, anon;
revoke all on function public.whatsapp_avisos_dos_pedidos(uuid, int) from public, anon;
grant execute on function public.whatsapp_da_loja(uuid) to authenticated;
grant execute on function public.whatsapp_posso_conectar(uuid) to authenticated;
grant execute on function public.whatsapp_avisos_gravar(uuid, jsonb) to authenticated;
grant execute on function public.whatsapp_avisos_dos_pedidos(uuid, int) to authenticated;
revoke all on function public.whatsapp_loja_gravar(uuid, text, text, text, text, text, boolean, text, jsonb) from public, anon, authenticated;
revoke all on function public.whatsapp_loja_ler(uuid) from public, anon, authenticated;
revoke all on function public.whatsapp_loja_modelos(uuid, jsonb, boolean) from public, anon, authenticated;
revoke all on function public.whatsapp_loja_estado(uuid, text, text) from public, anon, authenticated;
revoke all on function public.whatsapp_loja_desligar(uuid) from public, anon, authenticated;
revoke all on function public.notificacao_proxima_loja(int) from public, anon, authenticated;
revoke all on function public.notificacao_proxima(int) from public, anon, authenticated;
revoke all on function public.pode_enviar_tipo(uuid, text) from public, anon, authenticated;
revoke all on function public.enfileirar_pedido(uuid, text, text) from public, anon, authenticated;
grant execute on function public.whatsapp_loja_gravar(uuid, text, text, text, text, text, boolean, text, jsonb) to service_role;
grant execute on function public.whatsapp_loja_ler(uuid) to service_role;
grant execute on function public.whatsapp_loja_modelos(uuid, jsonb, boolean) to service_role;
grant execute on function public.whatsapp_loja_estado(uuid, text, text) to service_role;
grant execute on function public.whatsapp_loja_desligar(uuid) to service_role;
grant execute on function public.notificacao_proxima_loja(int) to service_role;
grant execute on function public.notificacao_proxima(int) to service_role;
revoke all on function public.mensagens_no_mes(uuid) from public, anon, authenticated;
grant execute on function public.mensagens_no_mes(uuid) to service_role;
revoke all on function public.avisos_da_loja() from public, anon, authenticated;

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
      case when p_tipo = 'pedido_pronto' then 'Retirar no balcão' else 'Retirada no balcão' end)
  end
  from public.pedidos p join public.saloes s on s.id = p.salao_id
  where p.id = p_pedido
$$;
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
  where p.id = p_pedido and (p.token is not null or p_tipo = 'pedido_pronto')
$$;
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
revoke all on function public.nome_do_item_no_aviso(text) from public, anon, authenticated;
revoke all on function public.itens_do_aviso(uuid) from public, anon, authenticated;
revoke all on function public.local_do_aviso(uuid, text) from public, anon, authenticated;
revoke all on function public.pagamento_do_aviso(uuid) from public, anon, authenticated;
revoke all on function public.total_do_aviso(uuid, boolean) from public, anon, authenticated;
revoke all on function public.aviso_completo(uuid, text) from public, anon, authenticated;
revoke all on function public.notificacao_proxima_loja(int, uuid) from public, anon, authenticated;
grant execute on function public.aviso_completo(uuid, text) to service_role;
grant execute on function public.notificacao_proxima_loja(int, uuid) to service_role;

alter table public.agendamentos
  add column if not exists gerenciar_token uuid not null default gen_random_uuid();
alter table public.lista_espera
  add column if not exists gerenciar_token uuid not null default gen_random_uuid();
create unique index if not exists ix_agend_token on public.agendamentos (gerenciar_token);
create unique index if not exists ix_espera_token on public.lista_espera (gerenciar_token);
alter table public.clientes add column if not exists cpf text;
alter table public.agendamentos add column if not exists forma_pagamento text;
alter table public.agendamentos drop constraint if exists agend_forma_pagamento;
alter table public.agendamentos add constraint agend_forma_pagamento
  check (forma_pagamento is null or forma_pagamento in ('pix', 'dinheiro', 'debito', 'credito'));
create or replace function public.tg_notificacao_pagamento_mudou()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.forma_pagamento is not distinct from old.forma_pagamento then return new; end if;
  update public.notificacoes n
     set corpo = coalesce(public.texto_agendamento(new.id, n.tipo), n.corpo),
         variaveis = coalesce(public.variaveis_agendamento(new.id, n.tipo), n.variaveis)
   where n.agendamento_id = new.id and n.status = 'pendente'
     and n.tipo in ('confirmacao','lembrete','novo');
  update public.notificacoes n
     set corpo = coalesce(public.texto_lembrete_equipe(new.id, n.profissional_id), n.corpo),
         variaveis = coalesce(public.variaveis_lembrete_equipe(new.id, n.profissional_id), n.variaveis)
   where n.agendamento_id = new.id and n.status = 'pendente' and n.tipo = 'lembrete_equipe';
  return new;
end $$;
revoke all on function public.tg_notificacao_pagamento_mudou() from public, anon, authenticated;
drop trigger if exists tg_notif_pagamento on public.agendamentos;
create trigger tg_notif_pagamento
  after update of forma_pagamento on public.agendamentos
  for each row execute function public.tg_notificacao_pagamento_mudou();
alter table public.agendamentos add column if not exists sinal_ate timestamptz;
drop function if exists public.sinal_do_salao(uuid, numeric);
create or replace function public.sinal_do_salao(
  p_salao uuid, p_valor numeric,
  p_servicos uuid[] default null, p_profissional uuid default null,
  p_quando timestamptz default null)
returns numeric language plpgsql stable security definer set search_path = public as $$
declare
  pag     jsonb;
  s       jsonb;
  sv      uuid;
  v_preco numeric;
  v_pct   text;
  v_bruto numeric := 0;
  v_parte numeric := 0;
begin
  if coalesce(p_valor, 0) <= 0 then return 0; end if;
  select sa.cfg->'pagamentos' into pag from public.saloes sa where sa.id = p_salao;
  if pag is null or jsonb_typeof(pag) <> 'object'
     or not coalesce(pag->'formas', '[]'::jsonb) ? 'pix'
     or nullif(btrim(coalesce(pag->>'pix', '')), '') is null then
    return 0;
  end if;
  s := pag->'sinal';
  if s is null or jsonb_typeof(s) <> 'object' then return 0; end if;
  if s->>'tipo' in ('pct', 'fixo') then
    if coalesce(s->>'valor', '') !~ '^[0-9]+([.][0-9]+)?$' then return 0; end if;
    if s->>'tipo' = 'pct' then
      return round(p_valor * least(100, (s->>'valor')::numeric) / 100, 2);
    end if;
    return least(p_valor, round((s->>'valor')::numeric, 2));
  end if;
  if s->>'tipo' = 'servicos' and jsonb_typeof(s->'servicos') = 'object'
     and p_servicos is not null then
    foreach sv in array p_servicos loop
      v_preco := coalesce(public.preco_do_servico(sv, p_profissional, coalesce(p_quando, now())), 0);
      v_bruto := v_bruto + v_preco;
      v_pct := s->'servicos'->>sv::text;
      if coalesce(v_pct, '') ~ '^[0-9]+([.][0-9]+)?$' then
        v_parte := v_parte + v_preco * least(100, v_pct::numeric) / 100;
      end if;
    end loop;
    if v_bruto <= 0 or v_parte <= 0 then return 0; end if;
    return round(v_parte * least(1, p_valor / v_bruto), 2);
  end if;
  return 0;
end $$;
create or replace function public.sinal_prazo(p_salao uuid)
returns interval language sql stable security definer set search_path = public as $$
  select make_interval(mins => coalesce((
    select greatest(10, least(1440, (s.cfg->'pagamentos'->'sinal'->>'prazoMin')::int))
      from public.saloes s
     where s.id = p_salao
       and coalesce(s.cfg->'pagamentos'->'sinal'->>'prazoMin', '') ~ '^[0-9]{1,5}$'), 60))
$$;
create or replace function public.tg_sinal_confirmado()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'confirmado' and old.status = 'pendente'
     and coalesce(new.sinal_exigido, 0) > 0
     and coalesce(new.sinal_pago, 0) < new.sinal_exigido then
    new.sinal_pago := new.sinal_exigido;
  end if;
  return new;
end $$;
revoke all on function public.tg_sinal_confirmado() from public, anon, authenticated;
drop trigger if exists tg_sinal_confirmado on public.agendamentos;
create trigger tg_sinal_confirmado
  before update of status on public.agendamentos
  for each row execute function public.tg_sinal_confirmado();
create or replace function public.liberar_sinais_vencidos()
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  update public.agendamentos a
     set status = 'cancelado', cancelado_motivo = 'sinal não pago no prazo'
   where a.status = 'pendente'
     and coalesce(a.sinal_exigido, 0) > 0
     and coalesce(a.sinal_pago, 0) < a.sinal_exigido
     and a.sinal_ate is not null and a.sinal_ate < now()
     and a.arquivado_em is null;
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.sinal_do_salao(uuid, numeric, uuid[], uuid, timestamptz) from public, anon, authenticated;
revoke all on function public.sinal_prazo(uuid)             from public, anon, authenticated;
revoke all on function public.liberar_sinais_vencidos()     from public, anon, authenticated;
alter table public.clientes
  add column if not exists exige_confirmacao boolean not null default false;
create or replace function public.cliente_exige_confirmacao(
  p_salao uuid, p_cliente uuid, p_tel text)
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  return exists (
    select 1 from public.clientes c
     where c.salao_id = p_salao
       and c.exige_confirmacao
       and (c.id = p_cliente
            or (coalesce(public.so_digitos(p_tel), '') <> ''
                and public.telefone_nacional(c.telefone) = public.telefone_nacional(p_tel))));
end $$;
revoke all on function public.cliente_exige_confirmacao(uuid, uuid, text)
  from public, anon, authenticated;
drop function if exists public.agendar(uuid, timestamptz, uuid[], text, text, text, text);
drop function if exists public.agendar(uuid, timestamptz, uuid[], text, text, text, text,
                                       text, date);
drop function if exists public.agendar(uuid, timestamptz, uuid[], text, text, text, text,
                                       text, date, text);
drop function if exists public.agendar(uuid, timestamptz, uuid[], text, text, text, text,
                                       text, date, text, text);
drop function if exists public.agendar(uuid, timestamptz, uuid[], text, text, text, text,
                                       text, date, text, text, boolean);
create or replace function public.agendar(
  p_profissional  uuid,
  p_inicio        timestamptz,
  p_servicos      uuid[],
  p_nome          text,
  p_telefone      text,
  p_atendido_nome text default null,
  p_obs           text default null,
  p_email         text default null,
  p_nascimento    date default null,
  p_cpf           text default null,
  p_cupom         text default null,
  p_acompanhante  boolean default false,
  p_forma_pagamento text default null)
returns table (id uuid, inicio timestamptz, fim timestamptz, valor numeric,
               token uuid)
language plpgsql security definer set search_path = public as $$
declare
  v_salao    uuid;
  v_fuso     text;
  v_data     date;
  v_motivo   text;
  v_duracao  int;
  v_tel      text;
  v_nome     text;
  v_cliente  uuid;
  v_perfil   uuid;
  v_agend    uuid;
  v_token    uuid;
  v_fim      timestamptz;
  v_valor    numeric(10,2);
  v_abertos  int;
  v_quem     text;
  v_ordem    smallint := 1;
  v_pacote   uuid;
  v_cupom    jsonb;
  v_desconto numeric(10,2) := 0;
  v_forma    text;
  v_aceitas  jsonb;
  v_sinal    numeric(10,2) := 0;
  s          record;
begin
  v_nome := nullif(btrim(coalesce(p_nome, '')), '');
  v_tel  := public.so_digitos(p_telefone);
  if v_nome is null then
    raise exception 'Diga seu nome para a gente saber quem esperar.'
      using errcode = 'check_violation';
  end if;
  if v_tel is null or length(v_tel) < 10 or length(v_tel) > 13 then
    raise exception 'Confira o telefone: precisa do DDD.'
      using errcode = 'check_violation';
  end if;
  select p.salao_id, sa.fuso into v_salao, v_fuso
    from public.profissionais p
    join public.saloes sa on sa.id = p.salao_id
   where p.id = p_profissional;
  if v_salao is null then
    raise exception 'Este profissional não está atendendo pela agenda online.'
      using errcode = 'check_violation';
  end if;
  v_data := (p_inicio at time zone v_fuso)::date;
  v_motivo := public.porque_nao_agenda(p_profissional, v_data, p_servicos);
  if v_motivo is not null then
    raise exception '%', v_motivo using errcode = 'check_violation';
  end if;
  if not exists (
    select 1 from public.horarios_livres(p_profissional, v_data, p_servicos) h
     where h = p_inicio)
  then
    raise exception 'Esse horário não está mais livre. Escolha outro, por favor.'
      using errcode = 'check_violation';
  end if;
  v_duracao := public.duracao_dos_servicos(p_profissional, p_servicos);
  v_valor   := public.preco_dos_servicos(p_profissional, p_servicos, p_inicio);
  v_fim     := p_inicio + make_interval(mins => v_duracao);
  v_perfil := auth.uid();
  v_cliente := public.ficha_do_cliente(v_salao, v_nome, v_tel);
  update public.clientes c
     set email      = coalesce(c.email, nullif(btrim(coalesce(p_email, '')), '')),
         nascimento = coalesce(c.nascimento, p_nascimento),
         cpf        = coalesce(c.cpf,
                        case when public.so_digitos(p_cpf) ~ '^[0-9]{11}$'
                             then public.so_digitos(p_cpf) end)
   where c.id = v_cliente
     and (c.email is null or c.nascimento is null or c.cpf is null);
  if nullif(btrim(coalesce(p_atendido_nome, '')), '') is null then
    select case when not public.mesmo_primeiro_nome(c.nome, v_nome)
                  then v_nome end
      into v_quem
      from public.clientes c where c.id = v_cliente;
  else
    v_quem := btrim(p_atendido_nome);
  end if;
  if v_perfil is not null and not coalesce(p_acompanhante, false)
     and nullif(btrim(coalesce(p_atendido_nome, '')), '') is null and exists (
       select 1 from public.clientes c
        where c.id = v_cliente and c.perfil_id = v_perfil)
  then
    v_pacote := public.pacote_que_cobre(v_cliente, p_servicos, p_inicio);
    if v_pacote is not null then v_valor := 0; end if;
    if v_pacote is null then
      v_motivo := public.pacote_fora_do_dia(v_cliente, p_servicos, p_inicio);
      if v_motivo is not null then
        raise exception '%', v_motivo using errcode = 'check_violation';
      end if;
    end if;
  end if;
  if nullif(btrim(coalesce(p_cupom, '')), '') is not null and v_pacote is null then
    v_cupom := public.cupom_calcular(v_salao, p_cupom, 'agendamento', p_servicos,
                                     p_profissional, p_inicio, null, v_tel, v_cliente, true);
    if v_cupom->>'motivo' is not null then
      raise exception 'Cupom: %', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desconto := least((v_cupom->>'desconto')::numeric, v_valor);
    v_valor    := v_valor - v_desconto;
  end if;
  v_sinal := public.sinal_do_salao(v_salao, v_valor, p_servicos, p_profissional, p_inicio);
  select count(*) into v_abertos from public.agendamentos a
   where a.cliente_id = v_cliente
     and a.origem = 'online'
     and a.status in ('pendente','confirmado')
     and a.arquivado_em is null
     and a.inicio > now();
  if v_abertos >= 3 then
    raise exception 'Você já tem 3 horários marcados aqui. Cancele um antes de marcar outro.'
      using errcode = 'check_violation';
  end if;
  begin
    v_forma := lower(btrim(coalesce(p_forma_pagamento, '')));
    select sa.cfg->'pagamentos'->'formas' into v_aceitas
      from public.saloes sa where sa.id = v_salao;
    if v_forma not in ('pix', 'dinheiro', 'debito', 'credito') or v_valor <= 0
       or (jsonb_typeof(v_aceitas) = 'array' and jsonb_array_length(v_aceitas) > 0
           and not v_aceitas ? v_forma) then
      v_forma := null;
    end if;
    insert into public.agendamentos
      (salao_id, cliente_id, profissional_id, inicio, fim, status, origem,
       valor_previsto, atendido_nome, obs, criado_por, pacote_cliente_id,
       cupom_id, desconto, forma_pagamento, sinal_exigido, sinal_ate)
    values
      (v_salao, v_cliente, p_profissional, p_inicio, v_fim,
       case when v_sinal <= 0 and public.confirma_automatico(v_salao)
             and not public.cliente_exige_confirmacao(v_salao, v_cliente, v_tel)
            then 'confirmado' else 'pendente' end, 'online',
       v_valor, v_quem,
       nullif(btrim(coalesce(p_obs, '')), ''), v_perfil, v_pacote,
       (v_cupom->>'cupom_id')::uuid, v_desconto, v_forma,
       v_sinal,
       case when v_sinal > 0 then least(now() + public.sinal_prazo(v_salao), p_inicio) end)
    returning agendamentos.id, agendamentos.gerenciar_token into v_agend, v_token;
  exception
    when exclusion_violation then
      raise exception 'Alguém acabou de marcar esse horário. Escolha outro, por favor.'
        using errcode = 'check_violation';
  end;
  for s in
    select sv.id, coalesce(sp.duracao_min, sv.duracao_min) + sv.intervalo_min as dur,
           null::numeric as preco,
           coalesce(sv.comissao_pct, pr.comissao_pct, 0) as com
      from unnest(p_servicos) with ordinality as pedido(id, pos)
      join public.servicos sv on sv.id = pedido.id
      join public.profissionais pr on pr.id = p_profissional
      left join public.servicos_profissionais sp
             on sp.servico_id = sv.id and sp.profissional_id = p_profissional
     order by pedido.pos
  loop
    insert into public.agendamento_servicos
      (agendamento_id, servico_id, ordem, duracao_min, preco, comissao_pct)
    values (v_agend, s.id, v_ordem, s.dur, s.preco, s.com);
    v_ordem := v_ordem + 1;
  end loop;
  if v_desconto > 0 then
    insert into public.cupom_usos (cupom_id, salao_id, origem, agendamento_id, telefone, desconto)
         values ((v_cupom->>'cupom_id')::uuid, v_salao, 'agendamento', v_agend,
                 nullif(public.telefone_nacional(v_tel), ''), v_desconto);
  end if;
  return query select v_agend, p_inicio, v_fim, v_valor, v_token;
end $$;
create or replace function public.meus_agendamentos(p_tokens uuid[])
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x->>'inicio'), '[]'::jsonb) from (
    select jsonb_build_object(
      'token',     a.gerenciar_token,
      'inicio',    a.inicio,
      'fim',       a.fim,
      'status',    a.status,
      'remarcado', a.status = 'cancelado' and coalesce(a.cancelado_motivo, '') like 'remarcado%',
      'atendido',  a.atendido_nome,
      'valor',     a.valor_previsto,
      'desconto',  coalesce((to_jsonb(a)->>'desconto')::numeric, 0),
      'forma_pagamento', a.forma_pagamento,
      'sinal', case when coalesce(a.sinal_exigido, 0) > 0 then jsonb_build_object(
          'valor',    a.sinal_exigido,
          'pago',     coalesce(a.sinal_pago, 0) >= a.sinal_exigido,
          'ate',      a.sinal_ate,
          'chave',    sa.cfg->'pagamentos'->>'pix',
          'titular',  nullif(btrim(coalesce(sa.cfg->'pagamentos'->'sinal'->>'titular', '')), ''),
          'regra',    nullif(btrim(coalesce(sa.cfg->'pagamentos'->'sinal'->>'regra', '')), ''),
          'whatsapp', coalesce(nullif(btrim(coalesce(sa.whatsapp, '')), ''), sa.telefone)) end,
      'sinalVencido', a.status = 'cancelado'
                      and coalesce(a.cancelado_motivo, '') = 'sinal não pago no prazo',
      'salao',     sa.nome,
      'slug',      sa.slug,
      'fuso',      sa.fuso,
      'profissional', coalesce(p.apelido, p.nome),
      'servicos', coalesce((
        select jsonb_agg(sv.nome order by asv.ordem)
          from public.agendamento_servicos asv
          join public.servicos sv on sv.id = asv.servico_id
         where asv.agendamento_id = a.id), '[]'::jsonb),
      'profissionalId', a.profissional_id,
      'servicoIds', coalesce((
        select jsonb_agg(asv.servico_id order by asv.ordem)
          from public.agendamento_servicos asv
         where asv.agendamento_id = a.id), '[]'::jsonb),
      'podeMexer', a.status in ('pendente','confirmado')
                   and a.inicio > now() + interval '2 hours'
    ) as x
      from public.agendamentos a
      join public.saloes sa        on sa.id = a.salao_id
      join public.profissionais p  on p.id  = a.profissional_id
     where a.gerenciar_token = any(coalesce(p_tokens, '{}'::uuid[]))
       and a.arquivado_em is null
  ) t
$$;
create or replace function public.cancelar_agendamento(p_token uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  a public.agendamentos%rowtype;
begin
  select * into a from public.agendamentos where gerenciar_token = p_token;
  if a.id is null then
    raise exception 'Não achei esse horário. Confira o link.'
      using errcode = 'check_violation';
  end if;
  if a.status not in ('pendente','confirmado') then
    raise exception 'Este horário já foi %.',
      case a.status when 'cancelado' then 'cancelado'
                    when 'concluido' then 'atendido'
                    else a.status end
      using errcode = 'check_violation';
  end if;
  if a.inicio <= now() + interval '2 hours' then
    raise exception 'Faltam menos de 2 horas. Fale com o restaurante para desmarcar.'
      using errcode = 'check_violation';
  end if;
  update public.agendamentos
     set status = 'cancelado', cancelado_motivo = 'cancelado pelo cliente'
   where id = a.id;
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.entrar_na_fila(
  p_salao      uuid,
  p_servicos   uuid[],
  p_nome       text,
  p_telefone   text,
  p_de         date,
  p_ate        date,
  p_profissional uuid default null,
  p_turno      text default 'qualquer',
  p_obs        text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_tel     text;
  v_nome    text;
  v_cliente uuid;
  v_perfil  uuid := auth.uid();
  v_dur     int;
  v_hoje    date;
  v_token   uuid;
  v_abertas int;
  v_motivo  text;
begin
  v_nome := nullif(btrim(coalesce(p_nome, '')), '');
  v_tel  := public.so_digitos(p_telefone);
  if v_nome is null then
    raise exception 'Diga seu nome para a gente saber quem avisar.'
      using errcode = 'check_violation';
  end if;
  if v_tel is null or length(v_tel) < 10 or length(v_tel) > 13 then
    raise exception 'Confira o telefone: precisa do DDD.'
      using errcode = 'check_violation';
  end if;
  if p_servicos is null or cardinality(p_servicos) = 0 then
    raise exception 'Escolha pelo menos um serviço.'
      using errcode = 'check_violation';
  end if;
  if not exists (select 1 from public.saloes
                  where id = p_salao and status = 'ativo') then
    raise exception 'Este restaurante não está aceitando pedidos agora.'
      using errcode = 'check_violation';
  end if;
  if exists (
    select 1 from unnest(p_servicos) as pedido(id)
     where not exists (
       select 1 from public.servicos s
        where s.id = pedido.id and s.salao_id = p_salao
          and s.ativo and s.aceita_online))
  then
    raise exception 'Um dos serviços escolhidos não está disponível.'
      using errcode = 'check_violation';
  end if;
  v_hoje := public.hoje_no_salao(p_salao);
  if p_de < v_hoje or p_ate < p_de then
    raise exception 'Confira as datas do período.'
      using errcode = 'check_violation';
  end if;
  if p_ate > v_hoje + public.dias_liberados(p_salao) then
    raise exception 'A agenda está liberada até %.',
      to_char(v_hoje + public.dias_liberados(p_salao), 'DD/MM/YYYY')
      using errcode = 'check_violation';
  end if;
  v_motivo := public.servico_fora_do_periodo(p_servicos, p_de, p_ate);
  if v_motivo is not null then
    raise exception '%', v_motivo using errcode = 'check_violation';
  end if;
  v_cliente := public.ficha_do_cliente(p_salao, v_nome, v_tel);
  select count(*) into v_abertas from public.lista_espera
   where cliente_id = v_cliente and status = 'aguardando';
  if v_abertas >= 3 then
    raise exception 'Você já está em 3 listas de espera aqui. Saia de uma antes de entrar noutra.'
      using errcode = 'check_violation';
  end if;
  v_dur := public.duracao_dos_servicos(
             coalesce(p_profissional,
                      (select id from public.profissionais
                        where salao_id = p_salao and ativo limit 1)),
             p_servicos);
  insert into public.lista_espera
    (salao_id, cliente_id, profissional_id, servicos, duracao_min,
     de, ate, turno, obs, status)
  values
    (p_salao, v_cliente, p_profissional, to_jsonb(p_servicos), greatest(v_dur, 1),
     p_de, p_ate, coalesce(nullif(btrim(p_turno), ''), 'qualquer'),
     nullif(btrim(coalesce(p_obs, '')), ''), 'aguardando')
  returning gerenciar_token into v_token;
  return jsonb_build_object('token', v_token);
end $$;
create or replace function public.minha_fila(p_tokens uuid[])
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x->>'de'), '[]'::jsonb) from (
    select jsonb_build_object(
      'token',  e.gerenciar_token,
      'de',     e.de,
      'ate',    e.ate,
      'turno',  e.turno,
      'status', e.status,
      'salao',  sa.nome,
      'slug',   sa.slug
    ) as x
      from public.lista_espera e
      join public.saloes sa on sa.id = e.salao_id
     where e.gerenciar_token = any(coalesce(p_tokens, '{}'::uuid[]))
       and e.status = 'aguardando'
  ) t
$$;
create or replace function public.sair_da_fila(p_token uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  update public.lista_espera
     set status = 'desistiu'
   where gerenciar_token = p_token and status = 'aguardando';
  if not found then
    raise exception 'Não achei esse pedido na lista.'
      using errcode = 'check_violation';
  end if;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.meus_agendamentos(uuid[])   from public;
revoke all on function public.cancelar_agendamento(uuid)  from public;
revoke all on function public.minha_fila(uuid[])          from public;
revoke all on function public.sair_da_fila(uuid)          from public;
revoke all on function public.entrar_na_fila(uuid, uuid[], text, text, date, date,
                                             uuid, text, text) from public;
revoke all on function public.agendar(uuid, timestamptz, uuid[], text, text, text,
                                      text, text, date, text, text, boolean, text) from public;
grant execute on function public.meus_agendamentos(uuid[])   to anon, authenticated;
grant execute on function public.cancelar_agendamento(uuid)  to anon, authenticated;
grant execute on function public.minha_fila(uuid[])          to anon, authenticated;
grant execute on function public.sair_da_fila(uuid)          to anon, authenticated;
grant execute on function public.entrar_na_fila(uuid, uuid[], text, text, date, date,
                                                uuid, text, text) to anon, authenticated;
grant execute on function public.agendar(uuid, timestamptz, uuid[], text, text, text,
                                         text, text, date, text, text, boolean, text) to anon, authenticated;
create or replace function public.telefone_nacional(p_tel text)
returns text language sql immutable set search_path = public as $$
  select case when length(d) >= 12 and left(d, 2) = '55' then substr(d, 3) else d end
    from (select public.so_digitos(p_tel) as d) t
$$;
create or replace function public.ligar_minha_ficha(p_salao uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_perfil  uuid := auth.uid();
  v_nome    text;
  v_tel     text;
  v_email   text;
  v_nasc    date;
  v_cliente uuid;
begin
  if v_perfil is null or p_salao is null then return null; end if;
  select p.nome, p.telefone, p.email, p.nascimento
    into v_nome, v_tel, v_email, v_nasc
    from public.perfis p where p.id = v_perfil;
  select c.id into v_cliente from public.clientes c
   where c.salao_id = p_salao and c.perfil_id = v_perfil;
  if v_cliente is null and v_tel is not null then
    update public.clientes c
       set perfil_id = v_perfil
     where c.salao_id = p_salao
       and public.telefone_nacional(c.telefone) = public.telefone_nacional(v_tel)
       and c.perfil_id is null
       and public.mesmo_primeiro_nome(c.nome, v_nome)
    returning c.id into v_cliente;
  end if;
  return jsonb_build_object(
    'ficha', v_cliente,
    'nome', v_nome, 'telefone', v_tel, 'email', v_email,
    'nascimento', v_nasc);
end $$;
create or replace function public.meus_agendamentos_da_conta()
returns jsonb language sql stable security definer set search_path = public as $$
  select public.meus_agendamentos(coalesce((
    select array_agg(a.gerenciar_token)
      from public.agendamentos a
      join public.clientes c on c.id = a.cliente_id
     where auth.uid() is not null
       and c.perfil_id = auth.uid()
       and a.arquivado_em is null
       and a.gerenciar_token is not null), '{}'::uuid[]))
$$;
revoke all on function public.ligar_minha_ficha(uuid)       from public, anon;
revoke all on function public.meus_agendamentos_da_conta()  from public, anon;
grant execute on function public.ligar_minha_ficha(uuid)      to authenticated;
grant execute on function public.meus_agendamentos_da_conta() to authenticated;
