-- ===========================================================================
-- PediHub — INSTALAÇÃO COMPLETA, PARTE 1 DE 2
--
-- O 00_tudo.sql ficou grande demais para o SQL Editor do Supabase, então ele
-- vai em duas partes. É o mesmo conteúdo, na mesma ordem.
--
--   1. Cole a PARTE 1 inteira no SQL Editor e clique em Run.
--   2. Depois cole a PARTE 2 inteira e clique em Run.
--   3. Por fim, rode o CONFERIR.sql.
--
-- Pode rodar de novo quantas vezes precisar: nada é apagado.
-- ===========================================================================

-- A TRAVA DOS ACENTOS (a mesma do 00_tudo.sql). O aviso e escrito sem acento
-- de proposito: ele precisa sair legivel justamente quando os acentos
-- chegaram trocados.
do $$
begin
  if encode(convert_to('ã', 'UTF8'), 'hex') <> 'c3a3' then
    raise exception 'PAREI SEM GRAVAR NADA: os acentos deste arquivo chegaram trocados (arquivo aberto com a codificacao errada). Abra a parte 1 pelo link do GitHub (raw), copie tudo e cole de novo.';
  end if;
end $$;


-- ###########################################################################
-- ## 01_schema.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 01_schema.sql
-- Tabelas, chaves e travas. Sem RLS aqui: segurança está no 02_rls.sql.
--
-- Rodar à mão no SQL Editor do Supabase, em ordem (01, 02, 03).
-- Mudança de banco merece revisão antes — mesma política do AdminPro.
--
-- A diferença de fundo em relação ao AdminPro: lá um usuário pertence a UM
-- condomínio (coluna `condominio_id` em `usuarios`). Aqui a mesma pessoa pode
-- ser cliente de vários restaurantes e profissional em outro. Por isso a identidade
-- é global (`perfis`) e o pertencimento é uma tabela à parte (`vinculos`).
-- ===========================================================================

create extension if not exists pgcrypto;

-- btree_gist permite misturar "=" (uuid) com "&&" (intervalo) no mesmo
-- EXCLUDE. É o que torna possível a trava anti-choque da agenda lá embaixo.
create extension if not exists btree_gist;

-- ---------------------------------------------------------------------------
-- 1) O INQUILINO
-- ---------------------------------------------------------------------------

create table if not exists public.saloes (
  id        uuid primary key default gen_random_uuid(),
  -- slug é o endereço público: pedihub.app/agendar/salao-da-ana
  slug      text unique not null check (slug ~ '^[a-z0-9][a-z0-9-]{1,48}[a-z0-9]$'),
  nome      text not null,
  -- O tipo não é só rótulo: ele define o VOCABULÁRIO do sistema. Barbearia
  -- diz "barbeiro", esmalteria diz "manicure", clínica diz "paciente". Um
  -- produto só, cinco nichos, sem manter cinco produtos.
  tipo      text not null default 'salao'
            check (tipo in ('salao','barbearia','estetica','manicure',
                            'clinica','tatuagem','pet','outro')),
  -- Imagens do restaurante. Guardam ENDEREÇO, não bytes: em produção apontam para o
  -- Supabase Storage; na demonstração são `data:` URL no próprio navegador.
  -- Coluna text nos dois casos, então a tela não precisa saber a diferença.
  logo      text,
  capa      text,
  telefone  text,
  whatsapp  text,
  endereco  jsonb not null default '{}'::jsonb,
  fuso      text not null default 'America/Sao_Paulo',
  status    text not null default 'ativo'
            check (status in ('ativo','suspenso','cancelado')),
  -- Regras do agendamento online: antecedência mínima e máxima, prazo de
  -- cancelamento, se exige sinal. Cabe em JSON porque é configuração que só o
  -- próprio restaurante lê — não é dado que se cruza em relatório.
  cfg       jsonb not null default '{}'::jsonb,
  criado_em timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- 1b) O QUE O RESTAURANTE PAGA
--
-- O AdminPro não tem isso, e a documentação dele reconhece: "o sistema não
-- sabe quem é o cliente, só qual é o condomínio". Com poucos clientes e Pix
-- na mão aquilo passava. Aqui não passa, porque o preço é por profissional —
-- sem controle, o dono assina o plano de um e cadastra oito.
-- ---------------------------------------------------------------------------

create table if not exists public.planos (
  codigo           text primary key,
  nome             text not null,
  max_profissionais int not null check (max_profissionais > 0),
  preco_mes        numeric(10,2) not null default 0 check (preco_mes >= 0),
  -- Quais módulos o plano libera. Fica em JSON porque é configuração da
  -- plataforma, mexida por nós, não dado que se cruza em relatório.
  recursos         jsonb not null default '{}'::jsonb,
  ativo            boolean not null default true,
  ordem            smallint not null default 0
);

create table if not exists public.assinaturas (
  salao_id     uuid primary key references public.saloes(id) on delete cascade,
  plano        text not null references public.planos(codigo),
  status       text not null default 'trial'
               check (status in ('trial','ativa','inadimplente','cancelada')),
  -- Fim do teste grátis. Passou disso sem virar 'ativa', o restaurante para.
  trial_ate    date,
  vence_em     date,
  -- Por onde o dono chegou até nós. É a única forma de saber qual parceria
  -- ou anúncio trouxe cliente que paga, em vez de cliente que só olhou.
  origem       text,
  indicado_por text,
  criado_em    timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

-- Qual plano vale HOJE para este restaurante.
--
-- Toda regra de cobrança passa por aqui, e existe um motivo: antes, a data de
-- validade estava escrita dentro do `limite_profissionais`, e só a do teste
-- grátis. A consequência era que uma assinatura 'ativa' com `vence_em` há dois
-- meses continuava valendo o plano inteiro — quem parasse de pagar ficava com
-- tudo, para sempre, até alguém marcar 'inadimplente' na mão. E não havia nada
-- que marcasse.
--
-- Quando a assinatura não está em vigor, o restaurante NÃO para: ele cai no plano
-- 'gratuito'. É de propósito. Restaurante que não quer pagar continua usando com um
-- teto; se caísse para nada, o dono voltava para o caderno e a gente perdia o
-- canal por onde ele um dia assina.
create or replace function public.plano_efetivo(p_salao uuid)
returns text language sql stable security definer set search_path = public as $$
  select coalesce(
    (select a.plano
       from public.assinaturas a
      where a.salao_id = p_salao
        and (
          (a.status = 'ativa'
             and (a.vence_em is null or a.vence_em >= current_date))
          or
          (a.status = 'trial'
             and (a.trial_ate is null or a.trial_ate >= current_date))
        )),
    'gratuito')
$$;

-- Quantos profissionais este restaurante pode ter, agora.
create or replace function public.limite_profissionais(p_salao uuid)
returns int language sql stable security definer set search_path = public as $$
  select coalesce(
    (select pl.max_profissionais from public.planos pl
      where pl.codigo = public.plano_efetivo(p_salao)),
    1)                      -- plano sumiu da tabela: trata como o mais apertado
$$;

-- Um recurso do plano, por chave. `recursos` é jsonb porque é configuração
-- nossa, mexida com UPDATE, não dado que entra em relatório.
create or replace function public.recurso_num(p_salao uuid, p_chave text)
returns int language sql stable security definer set search_path = public as $$
  select nullif(pl.recursos ->> p_chave, '')::int
    from public.planos pl where pl.codigo = public.plano_efetivo(p_salao)
$$;

create or replace function public.recurso_bool(p_salao uuid, p_chave text)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((pl.recursos ->> p_chave)::boolean, false)
    from public.planos pl where pl.codigo = public.plano_efetivo(p_salao)
$$;


-- Os planos de partida. Preço é decisão comercial e muda com um UPDATE —
-- por isso está em tabela, não espalhado pelo código.
--
-- `agendamentos_mes` ausente (ou null) = sem teto.
--
-- Por que o grátis tem teto de agendamento, e não de funcionalidade: o teto
-- precisa crescer junto com o restaurante. Cortar a agenda online do plano grátis
-- mataria justamente o que faz o dono adotar o sistema. Já 40 horários por mês
-- é um restaurante que ainda não é negócio; a 120 ele é, e aí R$ 57 sai de um corte.
--
-- O lembrete no WhatsApp fica de fora do grátis por um motivo de caixa, não de
-- marketing: cada mensagem enviada é dinheiro que sai, por restaurante que não paga.
insert into public.planos
  (codigo, nome, max_profissionais, preco_mes, ordem, recursos) values
  ('gratuito',  'Grátis',       1,  0.00, 0,
     '{"agendamentos_mes":40,"lembrete_whatsapp":false,"agenda_online":true}'),
  ('trial',     'Teste grátis', 2,  0.00, 1,
     '{"lembrete_whatsapp":true,"agenda_online":true}'),
  ('individual','Essencial',    1, 97.00, 2,
     '{"lembrete_whatsapp":true,"agenda_online":true}'),
  ('duo',       'Dupla',        2,157.00, 3,
     '{"lembrete_whatsapp":true,"agenda_online":true}'),
  ('time',      'Time',         3,197.00, 4,
     '{"lembrete_whatsapp":true,"agenda_online":true}'),
  ('equipe',    'Equipe',       6,297.00, 5,
     '{"lembrete_whatsapp":true,"agenda_online":true}'),
  ('salao',     'Restaurante',       12,497.00, 6,
     '{"lembrete_whatsapp":true,"agenda_online":true}')
on conflict (codigo) do update
   set nome = excluded.nome,
       max_profissionais = excluded.max_profissionais,
       ordem    = excluded.ordem,
       recursos = excluded.recursos;
       -- preço NÃO entra no update: quem já instalou pode ter mexido no dele,
       -- e rodar o schema de novo não pode remarcar o preço de ninguém.

-- ---------------------------------------------------------------------------
-- 2) QUEM É A PESSOA (global) E ONDE ELA ENTRA (por restaurante)
-- ---------------------------------------------------------------------------

-- Uma linha por telefone no sistema inteiro. É o espelho de auth.users.
create table if not exists public.perfis (
  id         uuid primary key references auth.users(id) on delete cascade,
  nome       text not null check (length(btrim(nome)) >= 2),
  -- E.164, do jeito que o Supabase Auth guarda: +5511999999999
  telefone   text unique not null check (telefone ~ '^\+[1-9][0-9]{7,14}$'),
  email      text,
  nascimento date,
  foto       text,
  -- Dono da plataforma (você). Enxerga todos os restaurantes, para dar suporte.
  super_admin boolean not null default false,
  criado_em  timestamptz not null default now()
);

-- A mesma pessoa pode ter N vínculos: cliente no restaurante A, profissional no B.
create table if not exists public.vinculos (
  perfil_id uuid not null references public.perfis(id) on delete cascade,
  salao_id  uuid not null references public.saloes(id) on delete cascade,
  papel     text not null
            check (papel in ('dono','admin','recepcao','profissional','cliente')),
  -- Cliente entra 'ativo' assim que o OTP valida o telefone.
  -- Equipe entra 'pendente' e o dono libera — ninguém vira profissional sozinho.
  status    text not null default 'ativo'
            check (status in ('ativo','pendente','bloqueado')),
  criado_em timestamptz not null default now(),
  primary key (perfil_id, salao_id, papel)
);

create index if not exists ix_vinculos_salao on public.vinculos(salao_id, papel)
  where status = 'ativo';

-- ---------------------------------------------------------------------------
-- 3) O QUE O RESTAURANTE OFERECE
-- ---------------------------------------------------------------------------

create table if not exists public.profissionais (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  -- Sem perfil = profissional que não usa o app; a recepção lança por ele.
  perfil_id     uuid references public.perfis(id) on delete set null,
  nome          text not null,
  apelido       text,
  foto          text,
  cor           text not null default '#2563EB',  -- cor da coluna na agenda
  comissao_pct  numeric(5,2) not null default 0
                check (comissao_pct between 0 and 100),
  aceita_online boolean not null default true,
  ativo         boolean not null default true,
  criado_em     timestamptz not null default now()
);

create index if not exists ix_prof_salao on public.profissionais(salao_id)
  where ativo;

-- ⚠ A TRAVA DO PLANO MORA AQUI, e não na tela.
--
-- Limite conferido em JavaScript não é limite: o dono abre o console, chama a
-- API REST do Supabase com a chave que está no HTML e cadastra quantos
-- profissionais quiser no plano de um. Receita vazando sem ninguém ver.
--
-- Como gatilho, a recusa vale para a tela, para a API e para o SQL escrito à
-- mão. A mensagem diz o número e o plano, para o dono saber o que fazer em
-- vez de achar que quebrou.
create or replace function public.checar_limite_profissionais()
returns trigger language plpgsql security definer set search_path = public as $$
declare usados int; limite int; nome_plano text;
begin
  -- Só conta quem está ativo: desativar um barbeiro é a forma legítima de
  -- abrir vaga sem apagar o histórico dele.
  if not new.ativo then return new; end if;
  if tg_op = 'UPDATE' and old.ativo and new.salao_id = old.salao_id then
    return new;   -- já contava antes, nada muda
  end if;

  select count(*) into usados
    from public.profissionais
   where salao_id = new.salao_id and ativo
     and (tg_op = 'INSERT' or id <> new.id);

  limite := public.limite_profissionais(new.salao_id);

  if usados >= limite then
    select pl.nome into nome_plano
      from public.assinaturas a join public.planos pl on pl.codigo = a.plano
     where a.salao_id = new.salao_id;
    raise exception
      'O plano % permite % profissional(is) ativo(s), e o restaurante já tem %. '
      'Troque de plano ou desative alguém antes de cadastrar mais.',
      coalesce(nome_plano, 'atual'), limite, usados
      using errcode = 'check_violation';
  end if;
  return new;
end $$;

drop trigger if exists tg_limite_prof on public.profissionais;
create trigger tg_limite_prof
  before insert or update on public.profissionais
  for each row execute function public.checar_limite_profissionais();

create table if not exists public.servicos (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  nome          text not null,
  categoria     text,
  descricao     text,
  -- A duração é o coração da agenda: é ela que decide onde o próximo cabe.
  duracao_min   int not null check (duracao_min > 0 and duracao_min <= 600),
  -- Tempo depois do atendimento (arrumar a estação, lavar pincel). Conta na
  -- agenda mas não aparece pro cliente como parte do serviço.
  intervalo_min int not null default 0 check (intervalo_min between 0 and 120),
  preco         numeric(10,2) not null default 0 check (preco >= 0),
  -- null = herda a comissão do profissional
  comissao_pct  numeric(5,2) check (comissao_pct between 0 and 100),
  cor           text,
  -- A foto do serviço é o que faz o cliente escolher: "corte navalhado" não
  -- diz nada, a imagem diz. É o padrão da categoria inteira.
  foto          text,
  aceita_online boolean not null default true,
  ativo         boolean not null default true,
  criado_em     timestamptz not null default now()
);

create index if not exists ix_serv_salao on public.servicos(salao_id) where ativo;

-- Quem faz o quê. Sem linha aqui, o profissional não aparece como opção.
-- Duração e preço podem ser sobrescritos: a Ana faz mecha em 2h, a Bia em 3h.
create table if not exists public.servicos_profissionais (
  /* ⚠ `id` EXISTE PARA A GRAVAÇÃO DA TELA FUNCIONAR, e não por simetria.

     A chave desta tabela é o PAR, e por muito tempo isso bastou: nenhuma
     tela escrevia aqui. No dia em que uma passou a escrever, o defeito
     apareceu — e apareceu calado, que é o pior jeito.

     O `Dados.subir()` compara o retrato anterior com o atual usando `id`
     como chave. Sem coluna `id`, TODA linha desta tabela vira a chave
     `undefined`: as duas primeiras colapsam numa só, a segunda sobrescreve
     a primeira no Map, e sobe uma.

     Medido antes de escrever a tela: pedi para gravar dois pares, o
     `subir()` não reclamou de nada, e o banco ficou com UM. O dono
     cadastraria a comissão de cinco serviços, não veria erro nenhum, e um
     seria salvo.

     A chave primária continua sendo o par — é ela que garante uma linha por
     dupla. O `id` é só o endereço que a sincronização precisa. */
  id              uuid not null default gen_random_uuid(),
  servico_id      uuid not null references public.servicos(id) on delete cascade,
  profissional_id uuid not null references public.profissionais(id) on delete cascade,
  duracao_min     int check (duracao_min > 0 and duracao_min <= 600),
  preco           numeric(10,2) check (preco >= 0),
  primary key (servico_id, profissional_id)
);

create unique index if not exists ux_sp_id on public.servicos_profissionais(id);

-- ---------------------------------------------------------------------------
-- 4) QUANDO O PROFISSIONAL ATENDE
-- ---------------------------------------------------------------------------

-- Jornada semanal. Duas linhas no mesmo dia = intervalo de almoço no meio:
--   seg 09:00-12:00  e  seg 13:00-19:00
create table if not exists public.jornadas (
  id              uuid primary key default gen_random_uuid(),
  profissional_id uuid not null references public.profissionais(id) on delete cascade,
  dia_semana      smallint not null check (dia_semana between 0 and 6), -- 0 = domingo
  inicio          time not null,
  fim             time not null,
  check (fim > inicio)
);

create index if not exists ix_jornada_prof on public.jornadas(profissional_id, dia_semana);

-- Exceção pontual: férias, médico, feriado, ou o restaurante fechado inteiro.
-- profissional_id nulo = vale para o restaurante todo.
create table if not exists public.bloqueios (
  id              uuid primary key default gen_random_uuid(),
  salao_id        uuid not null references public.saloes(id) on delete cascade,
  profissional_id uuid references public.profissionais(id) on delete cascade,
  inicio          timestamptz not null,
  fim             timestamptz not null,
  motivo          text,
  criado_em       timestamptz not null default now(),
  check (fim > inicio)
);

create index if not exists ix_bloq_salao on public.bloqueios(salao_id, inicio);

-- ---------------------------------------------------------------------------
-- 5) O CLIENTE DO RESTAURANTE
-- ---------------------------------------------------------------------------

-- Ficha do cliente DENTRO de um restaurante. A mesma pessoa (mesmo `perfil_id`) tem
-- uma ficha em cada restaurante que frequenta, com histórico e observações próprias
-- — e um restaurante não enxerga a ficha do outro.
--
-- perfil_id nulo = cliente que a recepção cadastrou e nunca instalou o app.
-- Quando essa pessoa se cadastrar com o mesmo telefone, os dois se juntam.
create table if not exists public.clientes (
  id         uuid primary key default gen_random_uuid(),
  salao_id   uuid not null references public.saloes(id) on delete cascade,
  perfil_id  uuid references public.perfis(id) on delete set null,
  nome       text not null,
  telefone   text,
  email      text,
  nascimento date,
  obs        text,
  alergias   text,
  -- fórmula de coloração, preferências, alertas. Texto livre por natureza.
  ficha      jsonb not null default '{}'::jsonb,
  criado_em  timestamptz not null default now()
);

-- A mesma pessoa não pode ter duas fichas no mesmo restaurante.
create unique index if not exists ux_cli_perfil
  on public.clientes(salao_id, perfil_id) where perfil_id is not null;
create unique index if not exists ux_cli_tel
  on public.clientes(salao_id, telefone) where telefone is not null;

-- ---------------------------------------------------------------------------
-- 6) A AGENDA — e a trava que impede horário duplicado
-- ---------------------------------------------------------------------------

create table if not exists public.agendamentos (
  id              uuid primary key default gen_random_uuid(),
  salao_id        uuid not null references public.saloes(id) on delete cascade,
  cliente_id      uuid not null references public.clientes(id) on delete restrict,
  profissional_id uuid not null references public.profissionais(id) on delete restrict,
  inicio          timestamptz not null,
  fim             timestamptz not null,
  status          text not null default 'confirmado'
                  check (status in ('pendente','confirmado','em_atendimento',
                                    'concluido','cancelado','faltou')),
  origem          text not null default 'recepcao'
                  check (origem in ('online','recepcao','whatsapp','profissional')),
  valor_previsto  numeric(10,2) not null default 0,
  obs             text,
  cancelado_motivo text,
  -- Campos do sinal. Ficam aqui desde já, vazios, porque adicionar coluna em
  -- tabela grande depois é bem mais caro que criar junto.
  sinal_exigido   numeric(10,2) not null default 0,
  sinal_pago      numeric(10,2) not null default 0,
  sinal_ref       text,

  -- Quem senta na cadeira, quando não é o titular da ficha. Barbearia vive
  -- disso: o pai marca e leva o filho. O nome do menor fica aqui, como texto,
  -- vinculado ao responsável — de propósito.
  --
  -- Cadastrar criança seria criar um titular de dados menor de idade, com
  -- tudo o que a LGPD exige junto (consentimento do responsável, tratamento
  -- específico). Guardar só o primeiro nome dentro do agendamento do pai
  -- resolve a operação sem abrir esse capítulo. O telefone continua sendo o
  -- do responsável, e é para ele que o lembrete vai.
  atendido_nome   text,

  criado_por      uuid references public.perfis(id) on delete set null,
  criado_em       timestamptz not null default now(),

  -- Tirado da vista sem ser apagado. O porquê está logo abaixo da tabela,
  -- junto da migração para quem já tem o banco instalado.
  arquivado_em    timestamptz,

  check (fim > inicio),

  -- ── A TRAVA ──────────────────────────────────────────────────────────────
  -- Aqui está a diferença mais importante em relação ao AdminPro. Lá o
  -- conflito de horário é conferido no JavaScript (`hrConflita`), então duas
  -- recepcionistas clicando ao mesmo tempo conseguem marcar o mesmo horário
  -- com o mesmo profissional — o navegador de uma não sabe da outra.
  --
  -- Aqui quem recusa é o banco. Não tem como furar: nem por corrida entre
  -- duas telas, nem chamando a API direto, nem com o JavaScript desligado.
  -- '[)' = fim exclusivo, então 09:00-10:00 e 10:00-11:00 NÃO se chocam.
  --
  -- Cancelado e faltou saem da regra: o horário volta a ficar livre.
  -- Arquivado também sai: ver `arquivado_em` logo abaixo.
  constraint agenda_sem_choque exclude using gist (
    profissional_id with =,
    tstzrange(inicio, fim, '[)') with &&
  ) where (status in ('pendente','confirmado','em_atendimento','concluido')
           and arquivado_em is null)
);

create index if not exists ix_agend_dia     on public.agendamentos(salao_id, inicio);
create index if not exists ix_agend_prof    on public.agendamentos(profissional_id, inicio);
create index if not exists ix_agend_cliente on public.agendamentos(cliente_id, inicio desc);

-- ── ARQUIVAR EM VEZ DE APAGAR ───────────────────────────────────────────────
-- "Excluir" apagava a linha. Sumia o atendimento, sumiam os serviços dele (o
-- banco apaga em cascata) e sumia a comanda — sem lixeira, sem desfazer.
-- Um clique errado custava o histórico, e o histórico é o que diz quanto o
-- restaurante faturou.
--
-- Arquivar guarda a linha e a tira da vista. O horário volta a ficar livre na
-- hora (é por isso que `arquivado_em` entra na trava anti-choque acima e em
-- toda conta de ocupação), mas o registro fica — dá para desfazer, e a
-- contabilidade do mês não muda de valor porque alguém errou o clique.
alter table public.agendamentos
  add column if not exists arquivado_em timestamptz;

-- A trava nasceu sem esta coluna nas instalações que já existem. Sem refazer,
-- arquivar não liberaria o horário: o dono apagaria o lançamento errado e
-- continuaria sem conseguir marcar em cima.
do $trava_choque$
begin
  if exists (select 1 from pg_constraint
              where conname = 'agenda_sem_choque'
                and conrelid = 'public.agendamentos'::regclass
                and pg_get_constraintdef(oid) not like '%arquivado_em%') then
    alter table public.agendamentos drop constraint agenda_sem_choque;
  end if;
  if not exists (select 1 from pg_constraint
                  where conname = 'agenda_sem_choque'
                    and conrelid = 'public.agendamentos'::regclass) then
    alter table public.agendamentos add constraint agenda_sem_choque
      exclude using gist (
        profissional_id with =,
        tstzrange(inicio, fim, '[)') with &&
      ) where (status in ('pendente','confirmado','em_atendimento','concluido')
               and arquivado_em is null);
  end if;
end $trava_choque$;

-- ── A SEGUNDA TRAVA: bloqueio e atendimento não convivem ────────────────────
-- A trava `agenda_sem_choque` só olha agendamento contra agendamento. Almoço,
-- médico e feriado moram noutra tabela, então nada impedia marcar mecha das
-- 9h às 12h15 por cima do almoço das 12h — foi exatamente o que aconteceu nos
-- dados de demonstração, e ninguém percebeu até a tela desenhar um bloco em
-- cima do outro.
--
-- `EXCLUDE` não atravessa duas tabelas, então a regra vira gatilho. Ele roda
-- dos dois lados: ao marcar (contra os bloqueios que já existem) e ao
-- bloquear (contra os atendimentos que já existem), senão dava para furar
-- invertendo a ordem. `profissional_id is null` num bloqueio quer dizer restaurante
-- inteiro fechado — vale para todo mundo da casa.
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
    return new;                    -- cancelado, faltou e arquivado liberam
  end if;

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

drop trigger if exists tg_agend_vs_bloqueio on public.agendamentos;
create trigger tg_agend_vs_bloqueio
  before insert or update of inicio, fim, profissional_id, status
  on public.agendamentos
  for each row execute function public.checar_bloqueio_agendamento();

drop trigger if exists tg_bloqueio_vs_agend on public.bloqueios;
create trigger tg_bloqueio_vs_agend
  before insert or update of inicio, fim, profissional_id
  on public.bloqueios
  for each row execute function public.checar_agendamento_bloqueio();

-- ── O TETO DO PLANO GRÁTIS ──────────────────────────────────────────────────
-- Nem todo restaurante vai assinar, e tudo bem: o grátis é plano de verdade, não
-- castigo. Mas ele precisa de um limite que cresça junto com o restaurante, senão o
-- plano Individual não vende para ninguém — um profissional com tudo liberado
-- é exatamente o que o grátis já dá.
--
-- O teto é por MÊS DO ATENDIMENTO, não por data de cadastro: é assim que o
-- dono lê ("quantos horários eu tenho em outubro"). Cancelado e faltou não
-- contam — cancelar devolve a vaga, que é o justo.
--
-- Roda só quando o plano tem teto. Nos planos pagos, `recurso_num` devolve
-- null e a função sai na primeira linha, sem contar nada.
create or replace function public.checar_limite_agendamentos()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  teto   int;
  usados int;
  v_fuso text;
  v_ini  timestamptz;
  v_fim  timestamptz;
  -- Nomes com prefixo por obrigação, não por gosto: `fim` colide com
  -- `agendamentos.fim` e o Postgres derruba o INSERT inteiro com "column
  -- reference is ambiguous". Aconteceu aqui, e travou toda marcação no plano
  -- grátis até o teste pegar.
begin
  if new.status not in ('pendente','confirmado','em_atendimento','concluido') then
    return new;
  end if;

  teto := public.recurso_num(new.salao_id, 'agendamentos_mes');
  if teto is null then return new; end if;                    -- plano sem teto

  -- O mês é o do restaurante, não o do servidor. Sem isto, um atendimento das 22h
  -- do dia 31 em São Paulo cairia no mês seguinte, porque o PostgREST fala
  -- UTC — é o mesmo erro que já apareceu na lista de espera.
  select coalesce(sl.fuso, 'America/Sao_Paulo') into v_fuso
    from public.saloes sl where sl.id = new.salao_id;

  v_ini := (date_trunc('month', new.inicio at time zone v_fuso)) at time zone v_fuso;
  v_fim := (v_ini at time zone v_fuso + interval '1 month') at time zone v_fuso;

  select count(*) into usados
    from public.agendamentos a
   where a.salao_id = new.salao_id
     and a.status in ('pendente','confirmado','em_atendimento','concluido')
     and a.arquivado_em is null
     and a.inicio >= v_ini and a.inicio < v_fim
     and (tg_op = 'INSERT' or a.id <> new.id);

  if usados >= teto then
    raise exception
      'O plano Grátis permite % horários por mês, e este mês já tem %. '
      'Assine um plano para continuar marcando.', teto, usados
      using errcode = 'check_violation';
  end if;
  return new;
end $$;

drop trigger if exists tg_limite_agendamentos on public.agendamentos;
create trigger tg_limite_agendamentos
  before insert or update of inicio, status, salao_id
  on public.agendamentos
  for each row execute function public.checar_limite_agendamentos();

-- ── A VAGA DO PLANO, COBRADA NA HORA DE USAR ────────────────────────────────
-- Primeira tentativa aqui foi prender a TROCA de plano: recusar o rebaixamento
-- enquanto sobrasse gente ativa. Estava errado por dois motivos, e os dois
-- apareceram no teste.
--
-- 1) Quem troca de plano é a plataforma — a policy não deixa o dono escrever
--    em `assinaturas`. Ou seja, a trava só atrapalhava quem precisava rebaixar
--    de verdade: cancelamento, falta de pagamento, fim de contrato.
-- 2) E não pegava o caso mais comum de todos. Teste grátis vence sozinho: a
--    data passa, `plano_efetivo` muda, e não existe UPDATE nenhum para
--    interceptar. O restaurante ficava com os 3 profissionais atendendo num plano
--    de 1, para sempre.
--
-- A regra certa é sobre USAR a vaga, não sobre contratá-la: um profissional
-- fora da cota do plano não recebe agendamento. Isso cobre expiração,
-- rebaixamento e chamada direta na API com uma regra só, e a plataforma nunca
-- fica presa.
--
-- Quem está dentro da cota: os N mais antigos entre os ativos. É estável (não
-- muda de um dia para o outro) e na prática guarda a vaga de quem começou —
-- que quase sempre é o próprio dono, cadastrado pelo `criar_salao`.
create or replace function public.profissional_na_cota(p_prof uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((
    select posicao <= public.limite_profissionais(salao_id)
      from (
        select p.id, p.salao_id,
               row_number() over (partition by p.salao_id
                                  order by p.criado_em, p.id) as posicao
          from public.profissionais p
         where p.ativo
           and p.salao_id = (select salao_id from public.profissionais where id = p_prof)
      ) r
     where r.id = p_prof
  ), false)
$$;

create or replace function public.checar_cota_profissional()
returns trigger language plpgsql security definer set search_path = public as $$
declare nome_prof text; nome_plano text; limite int;
begin
  if new.status not in ('pendente','confirmado','em_atendimento','concluido') then
    return new;
  end if;
  if public.profissional_na_cota(new.profissional_id) then return new; end if;

  select p.nome into nome_prof
    from public.profissionais p where p.id = new.profissional_id;
  limite := public.limite_profissionais(new.salao_id);
  select pl.nome into nome_plano
    from public.planos pl where pl.codigo = public.plano_efetivo(new.salao_id);

  raise exception
    '% está fora do seu plano. O % cobre % profissional(is) na agenda. '
    'Assine um plano maior, ou desative outra pessoa para abrir a vaga.',
    coalesce(nome_prof, 'Este profissional'),
    coalesce(nome_plano, 'plano atual'), limite
    using errcode = 'check_violation';
end $$;

drop trigger if exists tg_cota_profissional on public.agendamentos;
create trigger tg_cota_profissional
  before insert or update of profissional_id, status
  on public.agendamentos
  for each row execute function public.checar_cota_profissional();

-- O gatilho antigo sai de cena. `drop if exists` para quem já instalou a
-- versão anterior não ficar com os dois.
drop trigger if exists tg_rebaixamento on public.assinaturas;
drop function if exists public.checar_rebaixamento();

-- Um atendimento pode ter vários serviços: corte + barba + sobrancelha.
-- A soma das durações é o que define o `fim` do agendamento.
--
-- Nesta fase, o agendamento inteiro é de UM profissional (a trava acima é por
-- profissional). Serviço com profissional diferente no mesmo horário — a
-- manicure enquanto a tinta age — fica para a fase 2 e vai exigir mover a
-- trava para cá.
create table if not exists public.agendamento_servicos (
  id             uuid primary key default gen_random_uuid(),
  agendamento_id uuid not null references public.agendamentos(id) on delete cascade,
  servico_id     uuid not null references public.servicos(id) on delete restrict,
  ordem          smallint not null default 1,
  -- Copiados no momento da marcação: se o preço da tabela mudar amanhã, o que
  -- foi combinado com o cliente continua valendo.
  duracao_min    int not null check (duracao_min > 0),
  preco          numeric(10,2) not null default 0,
  comissao_pct   numeric(5,2) not null default 0
);

create index if not exists ix_ags_agend on public.agendamento_servicos(agendamento_id);

-- ---------------------------------------------------------------------------
-- 6b) LISTA DE ESPERA
--
-- Dia cheio é o momento em que a maioria dos sistemas perde o cliente: mostra
-- "sem horário" e o cara fecha a página. Aqui ele deixa o nome, e quando
-- alguém cancela o restaurante já sabe para quem oferecer.
--
-- Vale dos dois lados: o cliente não some, e a cadeira vaga não fica vazia —
-- que é o buraco de faturamento que ninguém enxerga, porque cancelamento não
-- aparece em relatório nenhum.
-- ---------------------------------------------------------------------------

create table if not exists public.lista_espera (
  id              uuid primary key default gen_random_uuid(),
  salao_id        uuid not null references public.saloes(id) on delete cascade,
  cliente_id      uuid not null references public.clientes(id) on delete cascade,
  -- Nulo = aceita qualquer profissional. Quem aceita qualquer um entra na
  -- frente na hora de oferecer, porque a vaga que surgir serve para ele.
  profissional_id uuid references public.profissionais(id) on delete cascade,
  -- O que a pessoa queria fazer, para o restaurante saber se a vaga cabe.
  servicos        jsonb not null default '[]'::jsonb,
  duracao_min     int not null default 30 check (duracao_min > 0),
  -- Faixa de interesse. Mesma data nos dois campos = "só esse dia".
  de              date not null,
  ate             date not null,
  -- Turno preferido: 'manha', 'tarde', 'noite' ou 'qualquer'.
  turno           text not null default 'qualquer'
                  check (turno in ('manha','tarde','noite','qualquer')),
  obs             text,
  status          text not null default 'aguardando'
                  check (status in ('aguardando','avisado','atendido','desistiu','expirou')),
  avisado_em      timestamptz,
  criado_em       timestamptz not null default now(),
  check (ate >= de)
);

-- A ordem de atendimento é a ordem de chegada. Índice parcial porque só
-- interessa quem ainda está esperando.
create index if not exists ix_espera_fila
  on public.lista_espera(salao_id, de, criado_em)
  where status = 'aguardando';

create index if not exists ix_espera_cliente on public.lista_espera(cliente_id);

-- Quem está esperando por uma vaga que acabou de abrir. O restaurante chama esta
-- função depois de um cancelamento; ela devolve a fila em ordem de chegada,
-- já filtrada por quem serve para aquele buraco.
-- ⚠ TUDO AQUI ACONTECE NO FUSO DO RESTAURANTE, e isso não é detalhe.
--
-- `inicio` é timestamptz, guardado em UTC. `extract(hour from ...)` e o cast
-- `::date` usam o fuso da SESSÃO, não o do restaurante — e a sessão do PostgREST
-- roda em UTC. Escrito do jeito ingênuo, um horário das 9h de São Paulo vira
-- 12h para o Postgres, e quem pediu "manhã" nunca é chamado.
--
-- Foi assim que este bug apareceu: o teste "vaga de manhã chama quem pediu
-- manhã" falhou na primeira execução. Na produção ele não falharia alto —
-- só chamaria as pessoas erradas, calado, para sempre.
--
-- Por isso a conversão explícita com `at time zone`, que transforma o
-- timestamptz no horário de parede daquele restaurante.
create or replace function public.espera_para_vaga(
  p_salao uuid, p_profissional uuid, p_inicio timestamptz, p_fim timestamptz)
returns setof public.lista_espera
language sql stable as $$
  with tz as (
    select coalesce(nullif(fuso, ''), 'America/Sao_Paulo') as nome
      from public.saloes where id = p_salao
  ),
  parede as (   -- o horário como quem está no restaurante o lê no relógio
    select (p_inicio at time zone (select nome from tz)) as quando
  )
  select e.*
    from public.lista_espera e
   where e.salao_id = p_salao
     and e.status = 'aguardando'
     and (e.profissional_id is null or e.profissional_id = p_profissional)
     and (select quando from parede)::date between e.de and e.ate
     -- O serviço precisa caber no buraco que abriu.
     and e.duracao_min <= extract(epoch from (p_fim - p_inicio)) / 60
     and (e.turno = 'qualquer'
          or (e.turno = 'manha'
              and extract(hour from (select quando from parede)) < 12)
          or (e.turno = 'tarde'
              and extract(hour from (select quando from parede)) between 12 and 17)
          or (e.turno = 'noite'
              and extract(hour from (select quando from parede)) >= 18))
   order by
     -- Quem aceita qualquer profissional primeiro: a vaga serve para ele com
     -- certeza, e chamar quem só quer a Ana quando vagou o Zé é perder tempo.
     (e.profissional_id is null) desc,
     e.criado_em
$$;

-- ---------------------------------------------------------------------------
-- 7) COMANDA, PAGAMENTO E COMISSÃO
-- ---------------------------------------------------------------------------

create table if not exists public.produtos (
  id           uuid primary key default gen_random_uuid(),
  salao_id     uuid not null references public.saloes(id) on delete cascade,
  nome         text not null,
  marca        text,
  preco        numeric(10,2) not null default 0 check (preco >= 0),
  custo        numeric(10,2) not null default 0 check (custo >= 0),
  estoque      numeric(10,2) not null default 0,
  comissao_pct numeric(5,2) not null default 0
               check (comissao_pct between 0 and 100),
  ativo        boolean not null default true
);

-- Numeração por restaurante (comanda 1, 2, 3... em cada restaurante, não global).
-- Contador com UPDATE atômico: dois caixas fechando junto não tiram o mesmo
-- número, que é o que aconteceria com "select max(numero)+1".
create table if not exists public.contadores (
  salao_id uuid not null references public.saloes(id) on delete cascade,
  nome     text not null,
  valor    bigint not null default 0,
  primary key (salao_id, nome)
);

create or replace function public.proximo_numero(p_salao uuid, p_nome text)
returns bigint language plpgsql security definer set search_path = public as $$
declare v bigint;
begin
  insert into public.contadores (salao_id, nome, valor)
       values (p_salao, p_nome, 1)
  on conflict (salao_id, nome)
    do update set valor = contadores.valor + 1
  returning valor into v;
  return v;
end $$;

/* ⚠ Ninguém chama esta função direto: quem chama é o gatilho que numera a
   comanda, e gatilho roda como dono.

   Sem este `revoke` ela ficava aberta ao `anon` — e ela ESCREVE. Medido: três
   chamadas anônimas com o id de um restaurante (que a vitrine pública entrega)
   levaram o contador dele de 1 para 3. Num laço, a comanda seguinte do restaurante
   sairia numerada #847.302 em vez de #48, e esse número é o que a cliente vê
   no papel. */
revoke all on function public.proximo_numero(uuid, text)
  from public, anon, authenticated;

create table if not exists public.comandas (
  id             uuid primary key default gen_random_uuid(),
  salao_id       uuid not null references public.saloes(id) on delete cascade,
  agendamento_id uuid references public.agendamentos(id) on delete set null,
  cliente_id     uuid not null references public.clientes(id) on delete restrict,
  numero         bigint not null,
  status         text not null default 'aberta'
                 check (status in ('aberta','fechada','cancelada')),
  desconto       numeric(10,2) not null default 0 check (desconto >= 0),
  desconto_motivo text,
  aberta_em      timestamptz not null default now(),
  fechada_em     timestamptz,
  aberta_por     uuid references public.perfis(id) on delete set null,
  unique (salao_id, numero)
);

create index if not exists ix_comanda_salao on public.comandas(salao_id, aberta_em desc);

/* ⚠ `security definer` aqui não é enfeite, e a falta dele já custou caro.

   Este era o ÚNICO gatilho do projeto sem definer. Rodando como quem fez a
   operação, ele exige que a própria dona do restaurante tenha permissão de executar
   `proximo_numero` — e foi o que aconteceu quando revoguei essa função de
   `authenticated` achando que "gatilho roda como dono": abrir comanda passou a
   dar `permission denied`, em produção, e eu só descobri porque cinco suítes
   reprovaram.

   Com o definer, o gatilho roda como dono de verdade, e aí a `proximo_numero`
   pode ficar fechada para todo mundo — que é o certo, porque ela ESCREVE e não
   confere nada.

   Não abre brecha: o `salao_id` que chega aqui ainda passa pelo `with check`
   da policy de `comandas` logo depois. Uma tentativa de numerar comanda de
   outro restaurante incrementa o contador e em seguida é recusada — e o incremento
   volta atrás junto, na mesma transação. */
create or replace function public.comanda_numera()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.numero is null then
    new.numero := public.proximo_numero(new.salao_id, 'comanda');
  end if;
  return new;
end $$;

drop trigger if exists tg_comanda_numera on public.comandas;
create trigger tg_comanda_numera before insert on public.comandas
  for each row execute function public.comanda_numera();

create table if not exists public.comanda_itens (
  id              uuid primary key default gen_random_uuid(),
  comanda_id      uuid not null references public.comandas(id) on delete cascade,
  tipo            text not null check (tipo in ('servico','produto')),
  servico_id      uuid references public.servicos(id) on delete set null,
  produto_id      uuid references public.produtos(id) on delete set null,
  descricao       text not null,
  qtd             numeric(10,2) not null default 1 check (qtd > 0),
  preco_unit      numeric(10,2) not null default 0 check (preco_unit >= 0),
  -- Quem executou. É por item, não por comanda: o corte é do João, a
  -- escova é da Ana, e a comissão de cada um sai certa no fim do mês.
  profissional_id uuid references public.profissionais(id) on delete set null,
  comissao_pct    numeric(5,2) not null default 0
                  check (comissao_pct between 0 and 100),
  -- Calculados pelo banco: ninguém soma errado, e não dá pra divergir da tela.
  total           numeric(10,2)
                  generated always as (round(qtd * preco_unit, 2)) stored,
  comissao_valor  numeric(10,2)
                  generated always as (round(qtd * preco_unit * comissao_pct / 100, 2)) stored,
  -- Item tem que apontar para o cadastro certo do seu tipo.
  check ((tipo = 'servico' and produto_id is null)
      or (tipo = 'produto' and servico_id is null))
);

create index if not exists ix_item_comanda on public.comanda_itens(comanda_id);
create index if not exists ix_item_prof on public.comanda_itens(profissional_id);

create table if not exists public.pagamentos (
  id          uuid primary key default gen_random_uuid(),
  comanda_id  uuid not null references public.comandas(id) on delete cascade,
  forma       text not null
              check (forma in ('dinheiro','pix','debito','credito',
                               'transferencia','cortesia','pacote')),
  valor       numeric(10,2) not null check (valor > 0),
  parcelas    smallint not null default 1 check (parcelas >= 1),
  -- Taxa da maquininha: o restaurante recebe menos do que o cliente pagou.
  taxa        numeric(10,2) not null default 0 check (taxa >= 0),
  recebido_em timestamptz not null default now()
);

create index if not exists ix_pgto_comanda on public.pagamentos(comanda_id);

-- Total da comanda: soma dos itens menos desconto. Vista, não coluna — assim
-- não existe o caso de o total guardado discordar dos itens guardados.
--
-- security_invoker = true é OBRIGATÓRIO aqui. Sem isso a vista roda com os
-- poderes de quem a criou (postgres) e passa por cima do RLS das tabelas de
-- baixo — qualquer pessoa logada leria o faturamento de todos os restaurantes.
-- É o furo mais silencioso que existe no Supabase: a tabela está protegida,
-- a vista sobre ela não está.
-- ⚠ `drop` + `create`, e NÃO `create or replace`.
--
-- `create or replace view` não deixa TIRAR coluna — e é isso que ele tenta
-- fazer na segunda colagem, depois que o 15_comanda.sql acrescentou
-- `acrescimo`, `pago`, `falta` e `situacao` a esta mesma vista. O arquivo
-- inteiro morria em "cannot drop columns from view", numa linha que não tem
-- nada de errado, avisando de um problema que está trezentas linhas adiante.
--
-- Derrubando e recriando, a ordem converge sozinha: aqui nasce a versão
-- curta, lá adiante ela é substituída pela completa, e colar de novo dá no
-- mesmo. Quem cola este arquivo cola inteiro, sempre.
drop view if exists public.comandas_totais;

create view public.comandas_totais
with (security_invoker = true) as
  select c.id,
         c.salao_id,
         c.numero,
         c.status,
         coalesce(sum(i.total), 0)                 as subtotal,
         c.desconto,
         coalesce(sum(i.total), 0) - c.desconto    as total,
         -- ⚠ Calculado aqui, e NÃO lido de `i.comissao_valor`.
         --
         -- Aquela coluna gerada nasce neste arquivo e é REMOVIDA pelo
         -- 16_comissao.sql, que refaz esta vista sobre a escada completa
         -- (par, catálogo, pessoa) e sobre a regra de bruto/líquido —
         -- coisas que uma coluna gerada não alcança, porque ela só enxerga
         -- a própria linha.
         --
         -- Se esta linha continuasse lendo a coluna, a SEGUNDA colagem do
         -- 00_tudo.sql morreria bem aqui: o 01 roda antes do 16, a coluna
         -- já não existe, e o arquivo inteiro para numa linha que não tem
         -- defeito nenhum. É o mesmo tropeço do `create or replace view`
         -- que não deixa tirar coluna, noutro lugar.
         coalesce(sum(round(i.qtd * i.preco_unit * i.comissao_pct / 100, 2)), 0)
                                                   as comissao_total
    from public.comandas c
    left join public.comanda_itens i on i.comanda_id = c.id
   group by c.id;

-- ###########################################################################
-- ## 02_rls.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 02_rls.sql
-- A segurança de verdade. Rodar DEPOIS do 01_schema.sql.
--
-- Mesma filosofia do AdminPro: quem protege o dado não é o JavaScript da
-- página, é a regra dentro do banco. O Supabase expõe uma API REST pública
-- sobre estas tabelas — qualquer pessoa com a chave anônima (que está no HTML,
-- e tudo bem) pode chamar direto do navegador, sem passar pela nossa tela.
-- Se o RLS deixar, o dado sai.
--
-- A mudança em relação ao AdminPro: lá a pergunta era "qual é o seu
-- condomínio?", uma coluna só. Aqui é "você tem vínculo com ESTE restaurante, e em
-- que papel?" — porque a mesma pessoa pode ser cliente em um e profissional
-- em outro.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) AS PERGUNTAS QUE AS POLICIES FAZEM
--
-- Todas são `security definer` porque precisam ler `vinculos` — e `vinculos`
-- também tem RLS. Sem definer, a função cairia na própria regra que ela existe
-- para responder (recursão infinita, erro na primeira consulta).
-- `set search_path = public` fecha a porta de sequestro de nome de tabela.
-- ---------------------------------------------------------------------------

create or replace function public.is_super() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select super_admin from public.perfis where id = auth.uid()), false)
$$;

-- Papel mais alto que a pessoa tem neste restaurante. Null = nenhum vínculo ativo.
create or replace function public.papel_no_salao(p_salao uuid) returns text
language sql stable security definer set search_path = public as $$
  select papel
    from public.vinculos
   where perfil_id = auth.uid()
     and salao_id  = p_salao
     and status    = 'ativo'
   order by array_position(
     array['dono','admin','recepcao','profissional','cliente'], papel)
   limit 1
$$;

/* ⚠ TODO AUXILIAR AQUI DEVOLVE true OU false — NUNCA NULL.

   `papel_no_salao()` é NULL para quem não tem vínculo, e `NULL in (...)` é
   NULL, não false. Nas policies isso passa despercebido: policy só deixa
   passar o que é TRUE, então NULL barra igual.

   Fora delas, não. Numa função `security definer` que confere permissão com

       if not e_gestor(salao) then raise ...

   um NULL vira `not NULL` = NULL, o `if` NÃO dispara, e a função segue como
   se a permissão existisse. Foi assim, exatamente, que `placar_campanha()`
   devolveu o placar da campanha de outro restaurante para quem só tinha o uuid na
   mão — achado pelo tests/campanhas.test.sql antes de ir para o ar.

   O `coalesce` fecha a classe inteira, para o auxiliar de hoje e para o
   chamador de amanhã. */
create or replace function public.tem_acesso(p_salao uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(is_super() or papel_no_salao(p_salao) is not null, false)
$$;

-- Equipe = trabalha no restaurante. Cliente NÃO é equipe.
create or replace function public.e_equipe(p_salao uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(is_super()
      or papel_no_salao(p_salao) in ('dono','admin','recepcao','profissional'), false)
$$;

-- Quem manda: mexe em serviço, preço, profissional e comissão.
create or replace function public.e_gestor(p_salao uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(is_super() or papel_no_salao(p_salao) in ('dono','admin'), false)
$$;

-- Recepção e gestão veem a agenda inteira; profissional vê a dele.
create or replace function public.ve_agenda_toda(p_salao uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(is_super() or papel_no_salao(p_salao) in ('dono','admin','recepcao'), false)
$$;

-- A ficha DESTA pessoa NESTE restaurante. É o que amarra o cliente logado aos
-- próprios agendamentos, sem deixá-lo perto dos agendamentos dos outros.
create or replace function public.meu_cliente_id(p_salao uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.clientes
   where salao_id = p_salao and perfil_id = auth.uid()
   limit 1
$$;

-- O profissional logado, dentro deste restaurante.
create or replace function public.meu_profissional_id(p_salao uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.profissionais
   where salao_id = p_salao and perfil_id = auth.uid() and ativo
   limit 1
$$;

-- ── Três atalhos para a comanda, e o motivo de existirem ──────────────────
--
-- A policy de `comandas` precisa saber se o profissional tem item nela; a de
-- `comanda_itens` precisa saber de que restaurante é a comanda. Escritas como
-- subconsulta comum, uma dispara a policy da outra e o Postgres para com
-- "infinite recursion detected in policy" — foi o que aconteceu aqui.
--
-- Sendo `security definer`, estas funções não passam pelo RLS, e o ciclo se
-- rompe. São de leitura e devolvem um dado só, então não abrem porta nenhuma.
create or replace function public.salao_da_comanda(p_comanda uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select salao_id from public.comandas where id = p_comanda
$$;

create or replace function public.cliente_da_comanda(p_comanda uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select cliente_id from public.comandas where id = p_comanda
$$;

create or replace function public.tenho_item_na_comanda(p_comanda uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1
      from public.comanda_itens i
      join public.comandas c on c.id = i.comanda_id
     where i.comanda_id = p_comanda
       and i.profissional_id = meu_profissional_id(c.salao_id))
$$;

-- ---------------------------------------------------------------------------
-- 2) LIGAR O RLS EM TUDO
--
-- Tabela sem RLS no Supabase é tabela aberta na internet. A lista abaixo tem
-- que cobrir TODA tabela do 01_schema.sql — se criar tabela nova, volte aqui.
-- ---------------------------------------------------------------------------

alter table public.saloes                 enable row level security;
alter table public.perfis                 enable row level security;
alter table public.vinculos               enable row level security;
alter table public.profissionais          enable row level security;
alter table public.servicos               enable row level security;
alter table public.servicos_profissionais enable row level security;
alter table public.jornadas               enable row level security;
alter table public.bloqueios              enable row level security;
alter table public.clientes               enable row level security;
alter table public.agendamentos           enable row level security;
alter table public.agendamento_servicos   enable row level security;
alter table public.lista_espera           enable row level security;
alter table public.produtos               enable row level security;
alter table public.comandas               enable row level security;
alter table public.comanda_itens          enable row level security;
alter table public.pagamentos             enable row level security;
alter table public.contadores             enable row level security;
alter table public.planos                 enable row level security;
alter table public.assinaturas            enable row level security;

-- ---------------------------------------------------------------------------
-- 3) RESTAURANTE
-- ---------------------------------------------------------------------------

drop policy if exists salao_ler on public.saloes;
create policy salao_ler on public.saloes for select to authenticated
  using ( tem_acesso(id) );

drop policy if exists salao_gerir on public.saloes;
create policy salao_gerir on public.saloes for update to authenticated
  using ( e_gestor(id) ) with check ( e_gestor(id) );

-- Criar e apagar restaurante é ato da plataforma, não do restaurante.
drop policy if exists salao_criar on public.saloes;
create policy salao_criar on public.saloes for insert to authenticated
  with check ( is_super() );

-- ---------------------------------------------------------------------------
-- 3b) PLANO E ASSINATURA
--
-- A tabela de planos é vitrine: todo mundo logado pode ler, porque é o que a
-- tela de "trocar de plano" mostra. Quem MEXE é só a plataforma.
--
-- A assinatura o dono lê — precisa saber até quando vai o teste e quanto
-- paga — mas não escreve. Deixar o dono editar a própria assinatura é o
-- mesmo que deixar o cliente digitar o preço: ele se põe no plano de 20
-- profissionais em dois cliques.
-- ---------------------------------------------------------------------------

-- Preço é público. A página de cadastro mostra os planos ANTES de existir
-- login — se `anon` não lê esta tabela, o visitante vê a tela de preços
-- vazia e vai embora. Foi assim que este furo apareceu: a bancada de teste
-- respondeu "permission denied for table planos" ao carregar a página.
drop policy if exists plano_ler on public.planos;
create policy plano_ler on public.planos for select to anon, authenticated
  using ( ativo or is_super() );

drop policy if exists plano_gerir on public.planos;
create policy plano_gerir on public.planos for all to authenticated
  using ( is_super() ) with check ( is_super() );

drop policy if exists assin_ler on public.assinaturas;
create policy assin_ler on public.assinaturas for select to authenticated
  using ( e_gestor(salao_id) );

drop policy if exists assin_gerir on public.assinaturas;
create policy assin_gerir on public.assinaturas for all to authenticated
  using ( is_super() ) with check ( is_super() );

-- ---------------------------------------------------------------------------
-- 4) PERFIL — a identidade global
--
-- Ninguém lê o perfil de ninguém. Nem a recepção: para ela existe a ficha do
-- cliente (`clientes`), que é a cópia daquele restaurante. Assim o telefone que a
-- pessoa deu na barbearia não aparece no restaurante do outro lado da rua.
-- ---------------------------------------------------------------------------

drop policy if exists perfil_meu on public.perfis;
create policy perfil_meu on public.perfis for select to authenticated
  using ( id = auth.uid() or is_super() );

drop policy if exists perfil_editar on public.perfis;
create policy perfil_editar on public.perfis for update to authenticated
  using ( id = auth.uid() )
  -- Ninguém se promove a dono da plataforma editando o próprio perfil.
  with check ( id = auth.uid()
               and super_admin = (select p.super_admin from public.perfis p
                                   where p.id = auth.uid()) );

-- O cadastro em si é feito pelo gatilho do 03 (a partir do auth.users),
-- não por INSERT vindo do navegador. Por isso não existe policy de insert.

-- ---------------------------------------------------------------------------
-- 5) VÍNCULOS — quem entra em qual restaurante
-- ---------------------------------------------------------------------------

drop policy if exists vinc_meus on public.vinculos;
create policy vinc_meus on public.vinculos for select to authenticated
  using ( perfil_id = auth.uid() or e_equipe(salao_id) );

-- Virar CLIENTE de um restaurante é livre: é o que acontece quando a pessoa abre o
-- link e agenda pela primeira vez. Virar equipe, não — o dono precisa liberar.
drop policy if exists vinc_virar_cliente on public.vinculos;
create policy vinc_virar_cliente on public.vinculos for insert to authenticated
  with check ( perfil_id = auth.uid() and papel = 'cliente' and status = 'ativo' );

drop policy if exists vinc_gerir on public.vinculos;
create policy vinc_gerir on public.vinculos for all to authenticated
  using ( e_gestor(salao_id) ) with check ( e_gestor(salao_id) );

-- ---------------------------------------------------------------------------
-- 6) CATÁLOGO — profissionais, serviços, jornada
--
-- A EQUIPE lê, só a gestão ESCREVE.
--
-- ⚠ ERA `tem_acesso()`, que inclui o papel "cliente" — e virar cliente de um
-- restaurante é livre (`vinc_virar_cliente`, logo acima). Qualquer conta criava um
-- vínculo de cliente com o id que a vitrine pública mostra e passava a ler a
-- tabela inteira: o TELEFONE pessoal de cada profissional, a comissão de cada
-- um e de cada serviço, os serviços desligados, a jornada. Achado pelo
-- caça-bug, reproduzido pela API.
--
-- A cliente não precisa das tabelas: o cardápio dela é a `vitrine()` e as
-- vistas públicas, que mostram só o que a página mostra.
-- ---------------------------------------------------------------------------

drop policy if exists prof_ler on public.profissionais;
create policy prof_ler on public.profissionais for select to authenticated
  using ( e_equipe(salao_id) );
drop policy if exists prof_gerir on public.profissionais;
create policy prof_gerir on public.profissionais for all to authenticated
  using ( e_gestor(salao_id) ) with check ( e_gestor(salao_id) );

drop policy if exists serv_ler on public.servicos;
create policy serv_ler on public.servicos for select to authenticated
  using ( e_equipe(salao_id) );
drop policy if exists serv_gerir on public.servicos;
create policy serv_gerir on public.servicos for all to authenticated
  using ( e_gestor(salao_id) ) with check ( e_gestor(salao_id) );

drop policy if exists sp_ler on public.servicos_profissionais;
create policy sp_ler on public.servicos_profissionais for select to authenticated
  using ( exists (select 1 from public.servicos s
                   where s.id = servico_id and e_equipe(s.salao_id)) );
drop policy if exists sp_gerir on public.servicos_profissionais;
create policy sp_gerir on public.servicos_profissionais for all to authenticated
  using ( exists (select 1 from public.servicos s
                   where s.id = servico_id and e_gestor(s.salao_id)) )
  with check ( exists (select 1 from public.servicos s
                        where s.id = servico_id and e_gestor(s.salao_id)) );

drop policy if exists jor_ler on public.jornadas;
create policy jor_ler on public.jornadas for select to authenticated
  using ( exists (select 1 from public.profissionais p
                   where p.id = profissional_id and e_equipe(p.salao_id)) );
drop policy if exists jor_gerir on public.jornadas;
create policy jor_gerir on public.jornadas for all to authenticated
  using ( exists (select 1 from public.profissionais p
                   where p.id = profissional_id
                     and (e_gestor(p.salao_id) or p.perfil_id = auth.uid())) )
  with check ( exists (select 1 from public.profissionais p
                        where p.id = profissional_id
                          and (e_gestor(p.salao_id) or p.perfil_id = auth.uid())) );

-- Bloqueio é só da equipe: o motivo ("consulta médica") é assunto interno.
-- O cliente descobre que o horário sumiu pela função de horários livres, sem
-- saber por quê — que é exatamente o certo.
drop policy if exists bloq_equipe on public.bloqueios;
create policy bloq_equipe on public.bloqueios for select to authenticated
  using ( e_equipe(salao_id) );
drop policy if exists bloq_gerir on public.bloqueios;
create policy bloq_gerir on public.bloqueios for all to authenticated
  using ( e_gestor(salao_id)
          or profissional_id = meu_profissional_id(salao_id) )
  with check ( e_gestor(salao_id)
               or profissional_id = meu_profissional_id(salao_id) );

-- ---------------------------------------------------------------------------
-- 7) CLIENTE — a ficha
-- ---------------------------------------------------------------------------

drop policy if exists cli_equipe on public.clientes;
create policy cli_equipe on public.clientes for all to authenticated
  using ( e_equipe(salao_id) ) with check ( e_equipe(salao_id) );

-- O cliente vê e edita a PRÓPRIA ficha — e só os campos dele. Note que
-- `obs`, `alergias` e `ficha` ficam visíveis para ele: é dado dele, LGPD
-- manda deixar ver. Se um dia a equipe quiser anotação interna que o cliente
-- não lê, isso vira outra tabela — não um campo escondido nesta.
drop policy if exists cli_eu on public.clientes;
create policy cli_eu on public.clientes for select to authenticated
  using ( perfil_id = auth.uid() );

-- Virar cliente de um restaurante é ato da própria pessoa: é o que acontece na
-- primeira vez que ela marca pelo link. Sem esta policy o autoatendimento
-- simplesmente não funciona — e era o caso: o furo só apareceu no teste
-- ponta a ponta contra um Postgres de verdade, porque no modo demonstração
-- não existe RLS para barrar.
--
-- É seguro: o `with check` amarra a ficha ao próprio perfil, então ninguém
-- cria ficha em nome de outra pessoa. E o índice único impede duplicar.
--
-- ⚠ E POR ISSO ELA NÃO ESCREVE NA TABELA. As duas policies que deixavam
-- (criar e editar a própria ficha) saíram: a ficha nasce e se completa pelo
-- `agendar()`, que é `security definer` e decide campo a campo o que
-- aproveitar. Com o UPDATE aberto, a cliente marcada pelo dono como "precisa
-- de confirmação" tirava a marca sozinha (`exige_confirmacao = false`), e
-- reescrevia a anotação do restaurante e o próprio telefone — reproduzido pela API.
-- Com o INSERT aberto, uma conta criava antes uma ficha com o telefone de
-- outra pessoa, e as marcações dessa pessoa pelo link caíam na ficha dela.
drop policy if exists cli_eu_criar on public.clientes;
drop policy if exists cli_eu_editar on public.clientes;

-- ---------------------------------------------------------------------------
-- 8) AGENDA — a policy mais importante do sistema
--
-- Aqui é onde um erro custa caro. Uma policy generosa do tipo
--   using ( tem_acesso(salao_id) )
-- pareceria certa na tela (o app só mostra o que é do cliente), e vazaria
-- nome, telefone e histórico de TODA a clientela para qualquer pessoa
-- cadastrada — bastaria chamar a API REST direto do navegador.
--
-- Por isso o cliente enxerga exatamente os agendamentos cujo `cliente_id`
-- é a ficha dele, e nada mais. Horário livre ele obtém pela função do
-- 03_funcoes_agenda.sql, que devolve horários — não devolve linhas.
-- ---------------------------------------------------------------------------

drop policy if exists agenda_ler on public.agendamentos;
create policy agenda_ler on public.agendamentos for select to authenticated
  using (
       ve_agenda_toda(salao_id)                          -- dono, admin, recepção
    or profissional_id = meu_profissional_id(salao_id)   -- o profissional, a dele
    or cliente_id      = meu_cliente_id(salao_id)        -- o cliente, os dele
  );

-- ⚠ NUNCA use `for all` numa tabela onde a leitura é restrita.
--
-- `for all` vale também para SELECT, e o Postgres soma as policies permissivas
-- com OU. Uma policy de escrita `for all using (e_equipe(salao_id))` colocada
-- ao lado da `agenda_ler` acima ANULA a restrição de leitura: a profissional,
-- que é equipe, volta a enxergar a agenda das colegas.
--
-- Foi exatamente isso que aconteceu na primeira versão deste arquivo, e quem
-- pegou foi o caso 'a profissional vê a própria agenda' do 02_rls.test.sql.
-- Por isso escrita vai separada, verbo por verbo.
--
-- Cliente não escreve aqui: ele passa pela função `agendar()`, que confere
-- jornada, bloqueio e antecedência. Sem isso marcaria 3h da manhã de domingo,
-- com o preço que ele mesmo escolhesse.
drop policy if exists agenda_equipe on public.agendamentos;
drop policy if exists agenda_criar on public.agendamentos;
create policy agenda_criar on public.agendamentos for insert to authenticated
  with check ( e_equipe(salao_id) );

-- Remarcar o atendimento de outra pessoa é coisa da recepção. O profissional
-- mexe no que é dele.
drop policy if exists agenda_editar on public.agendamentos;
create policy agenda_editar on public.agendamentos for update to authenticated
  using ( ve_agenda_toda(salao_id)
          or profissional_id = meu_profissional_id(salao_id) )
  with check ( ve_agenda_toda(salao_id)
               or profissional_id = meu_profissional_id(salao_id) );

drop policy if exists agenda_apagar on public.agendamentos;
create policy agenda_apagar on public.agendamentos for delete to authenticated
  using ( ve_agenda_toda(salao_id) );

drop policy if exists ags_ler on public.agendamento_servicos;
create policy ags_ler on public.agendamento_servicos for select to authenticated
  using ( exists (select 1 from public.agendamentos a
                   where a.id = agendamento_id
                     and ( ve_agenda_toda(a.salao_id)
                        or a.profissional_id = meu_profissional_id(a.salao_id)
                        or a.cliente_id      = meu_cliente_id(a.salao_id) )) );

-- Mesma armadilha da tabela de cima: escrita separada, para não reabrir a
-- leitura restrita da `ags_ler`.
drop policy if exists ags_equipe on public.agendamento_servicos;
drop policy if exists ags_criar on public.agendamento_servicos;
create policy ags_criar on public.agendamento_servicos for insert to authenticated
  with check ( exists (select 1 from public.agendamentos a
                        where a.id = agendamento_id and e_equipe(a.salao_id)) );

drop policy if exists ags_editar on public.agendamento_servicos;
create policy ags_editar on public.agendamento_servicos for update to authenticated
  using ( exists (select 1 from public.agendamentos a
                   where a.id = agendamento_id and e_equipe(a.salao_id)) )
  with check ( exists (select 1 from public.agendamentos a
                        where a.id = agendamento_id and e_equipe(a.salao_id)) );

drop policy if exists ags_apagar on public.agendamento_servicos;
create policy ags_apagar on public.agendamento_servicos for delete to authenticated
  using ( exists (select 1 from public.agendamentos a
                   where a.id = agendamento_id and e_equipe(a.salao_id)) );

-- ---------------------------------------------------------------------------
-- 8b) LISTA DE ESPERA
--
-- Mesma regra da agenda: a equipe vê a fila inteira, o cliente vê só o lugar
-- dele. Uma fila aberta diria a todo mundo quem mais quer horário naquele
-- restaurante — e com nome e ficha junto, porque `cliente_id` leva a `clientes`.
-- ---------------------------------------------------------------------------

drop policy if exists espera_ler on public.lista_espera;
create policy espera_ler on public.lista_espera for select to authenticated
  using ( e_equipe(salao_id) or cliente_id = meu_cliente_id(salao_id) );

-- Entrar na fila é ato do próprio cliente, ou da recepção por telefone.
drop policy if exists espera_entrar on public.lista_espera;
create policy espera_entrar on public.lista_espera for insert to authenticated
  with check ( e_equipe(salao_id) or cliente_id = meu_cliente_id(salao_id) );

-- O cliente desiste; a equipe move o status conforme chama e atende.
drop policy if exists espera_mexer on public.lista_espera;
create policy espera_mexer on public.lista_espera for update to authenticated
  using ( e_equipe(salao_id) or cliente_id = meu_cliente_id(salao_id) )
  with check ( e_equipe(salao_id) or cliente_id = meu_cliente_id(salao_id) );

drop policy if exists espera_apagar on public.lista_espera;
create policy espera_apagar on public.lista_espera for delete to authenticated
  using ( e_equipe(salao_id) or cliente_id = meu_cliente_id(salao_id) );

-- ---------------------------------------------------------------------------
-- 9) DINHEIRO — comanda, itens, pagamento, produto
--
-- Profissional vê o que é dele (a comissão dele). Faturamento do restaurante é da
-- gestão. Cliente vê a própria conta, que é o recibo dele.
-- ---------------------------------------------------------------------------

drop policy if exists prod_ler on public.produtos;
create policy prod_ler on public.produtos for select to authenticated
  using ( e_equipe(salao_id) );
drop policy if exists prod_gerir on public.produtos;
create policy prod_gerir on public.produtos for all to authenticated
  using ( e_gestor(salao_id) ) with check ( e_gestor(salao_id) );

drop policy if exists com_ler on public.comandas;
create policy com_ler on public.comandas for select to authenticated
  using ( ve_agenda_toda(salao_id)
          or cliente_id = meu_cliente_id(salao_id)
          or tenho_item_na_comanda(id) );

drop policy if exists com_caixa on public.comandas;
create policy com_caixa on public.comandas for all to authenticated
  using ( ve_agenda_toda(salao_id) ) with check ( ve_agenda_toda(salao_id) );

drop policy if exists item_ler on public.comanda_itens;
create policy item_ler on public.comanda_itens for select to authenticated
  using ( ve_agenda_toda(salao_da_comanda(comanda_id))
          or cliente_da_comanda(comanda_id)
               = meu_cliente_id(salao_da_comanda(comanda_id))
          or profissional_id
               = meu_profissional_id(salao_da_comanda(comanda_id)) );

-- Terceira ocorrência da mesma armadilha, e a de consequência mais
-- constrangedora: com `for all` aqui, um profissional leria a comissão de
-- todos os colegas — o item guarda `comissao_pct` e `comissao_valor`.
drop policy if exists item_caixa on public.comanda_itens;
drop policy if exists item_criar on public.comanda_itens;
create policy item_criar on public.comanda_itens for insert to authenticated
  with check ( e_equipe(salao_da_comanda(comanda_id)) );

drop policy if exists item_editar on public.comanda_itens;
create policy item_editar on public.comanda_itens for update to authenticated
  using ( ve_agenda_toda(salao_da_comanda(comanda_id)) )
  with check ( ve_agenda_toda(salao_da_comanda(comanda_id)) );

drop policy if exists item_apagar on public.comanda_itens;
create policy item_apagar on public.comanda_itens for delete to authenticated
  using ( ve_agenda_toda(salao_da_comanda(comanda_id)) );

drop policy if exists pgto_ler on public.pagamentos;
create policy pgto_ler on public.pagamentos for select to authenticated
  using ( ve_agenda_toda(salao_da_comanda(comanda_id))
          or cliente_da_comanda(comanda_id)
               = meu_cliente_id(salao_da_comanda(comanda_id)) );

drop policy if exists pgto_caixa on public.pagamentos;
create policy pgto_caixa on public.pagamentos for all to authenticated
  using ( ve_agenda_toda(salao_da_comanda(comanda_id)) )
  with check ( ve_agenda_toda(salao_da_comanda(comanda_id)) );

-- `contadores` fica com RLS ligado e SEM nenhuma policy: ninguém alcança pelo
-- navegador. Só a função `proximo_numero`, que é security definer, escreve
-- ali. Se alguém pudesse editar, daria para repetir número de comanda.

-- ---------------------------------------------------------------------------
-- 10) A VITRINE PÚBLICA (sem login)
--
-- A página de agendamento precisa mostrar o restaurante, os serviços e quem atende
-- ANTES de a pessoa se cadastrar. Isso sai por vistas de colunas escolhidas a
-- dedo — nunca liberando a tabela para `anon`.
--
-- Repare no que NÃO está aqui: preço de custo, comissão, telefone de cliente,
-- e nada de agendamento. O que é público é o cardápio, não a casa inteira.
-- ---------------------------------------------------------------------------

create or replace view public.saloes_publicos as
  select id, slug, nome, tipo, logo, whatsapp, endereco, fuso
    from public.saloes where status = 'ativo';

create or replace view public.servicos_publicos as
  select s.id, s.salao_id, s.nome, s.categoria, s.descricao,
         s.duracao_min, s.preco
    from public.servicos s
    join public.saloes sa on sa.id = s.salao_id
   where s.ativo and s.aceita_online and sa.status = 'ativo';

create or replace view public.profissionais_publicos as
  select p.id, p.salao_id, coalesce(p.apelido, p.nome) as nome, p.foto,
         array(select sp.servico_id from public.servicos_profissionais sp
                where sp.profissional_id = p.id) as servicos
    from public.profissionais p
    join public.saloes sa on sa.id = p.salao_id
   where p.ativo and p.aceita_online and sa.status = 'ativo';

-- ── A LIMPEZA VEM ANTES DE QUALQUER GRANT ─────────────────────────────────
-- Precisa estar AQUI, e não lá embaixo junto do resto das permissões: um
-- `revoke all on all tables` alcança as vistas também, e colocado depois ele
-- apagaria os três grants logo abaixo. Zerar primeiro, distribuir depois.
--
-- O que se zera: o Supabase liga por padrão a opção "Automatically expose new
-- tables", que dá ALL — select, insert, update, delete, truncate — para
-- `anon` e `authenticated` em toda tabela nova do schema `public`. Quer dizer
-- que no momento em que o 01_schema.sql cria as tabelas, elas já nascem com o
-- balcão aberto, antes deste arquivo dizer qualquer coisa.
--
-- Conferido num projeto de verdade: as 20 tabelas apareceram liberadas para
-- `anon`. Ninguém leu nada — o RLS segurou, e escrever levou "new row
-- violates row-level security policy". A dona do restaurante também não conseguiu
-- se promover de plano: `update 0`.
--
-- Mas depender só do RLS é usar uma camada quando dá para ter duas. Com o
-- grant no lugar, UMA policy escrita com pressa — um `using (true)` num
-- sábado à noite — vira vazamento público na hora. Sem o grant, a mesma
-- policy descuidada continua inalcançável: quem não fez login nem chega na
-- tabela para a policy ser consultada.
--
-- E fazer isso em SQL, e não na caixinha da interface, é o que mantém o banco
-- certo mesmo que a opção esteja ligada, mesmo que alguém religue depois, e
-- mesmo num projeto criado por outra pessoa.
-- ---------------------------------------------------------------------------

-- ⚠ ESTA LINHA TEM ALCANCE MAIOR QUE ESTE ARQUIVO ⚠
--
-- `all tables` inclui as VISTAS, e algumas delas são liberadas mais adiante,
-- por OUTROS arquivos: o 03 dá `select` em `minha_assinatura` para quem fez
-- login, e o 06 decide o que acontece com as três vistas públicas. Na
-- instalação completa a ordem resolve — 02 zera, 03 e 06 devolvem o que deve
-- ser devolvido.
--
-- O que NÃO funciona é reaplicar só este arquivo depois, que é a coisa mais
-- natural do mundo quando se quer reforçar a segurança. Ele zera e ninguém
-- devolve nada: todo dono de restaurante logado perde `minha_assinatura` e o painel
-- do plano passa a responder "permission denied for view minha_assinatura".
-- Aconteceu numa bancada aqui, e o erro não fala em permissão revogada — fala
-- como se a tela estivesse errada.
--
-- Então a regra é: para reaplicar segurança, cole o 00_tudo.sql inteiro. Ele
-- é idempotente de ponta a ponta e existe exatamente para isso. Se precisar
-- conferir se um banco ficou meio aplicado, tests/conferir_instalacao.sql tem
-- um item só para isso.
revoke all on all tables in schema public from anon, authenticated;

-- E as tabelas que ainda não existem. `alter default privileges` sem `for
-- role` vale para o papel que está rodando isto — o `postgres`, que é o que o
-- SQL Editor usa e o mesmo para quem o Supabase definiu o padrão permissivo.
-- Sem esta linha, a próxima tabela nasceria aberta de novo.
alter default privileges in schema public
  revoke all on tables from anon, authenticated;

-- ---------------------------------------------------------------------------
-- AS VISTAS PÚBLICAS NÃO RECEBEM NADA AQUI
--
-- Até pouco tempo estas três linhas existiam:
--
--   grant select on public.saloes_publicos        to anon, authenticated;
--   grant select on public.servicos_publicos      to anon, authenticated;
--   grant select on public.profissionais_publicos to anon, authenticated;
--
-- O 06_vitrine.sql desfaz as três, porque um `GET /rest/v1/saloes_publicos`
-- devolvia a plataforma inteira — nome, endereço e WhatsApp de todo restaurante
-- cliente. Como o 06 roda depois, na instalação completa o resultado ficava
-- certo, e por isso a contradição passava despercebida.
--
-- Só que "certo porque roda na ordem" não sobrevive ao dia em que alguém abre
-- o SQL Editor e reaplica ESTE arquivo sozinho — que é a coisa mais natural
-- do mundo quando se quer reforçar a segurança. Medido: `anon` volta a ter
-- select em `saloes_publicos`, e o catálogo reabre em silêncio.
--
-- Dois arquivos mandando no mesmo grant é um bug esperando a ordem mudar.
-- Quem manda nas vistas públicas é o 06, sozinho.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- 11) PERMISSÕES DE TABELA
--
-- O RLS filtra LINHA; o grant decide se a pessoa chega na TABELA. Precisa dos
-- dois. `anon` quase não recebe nada: quem não fez login enxerga a lista de
-- planos (a página de preços precisa dela) e chega no restaurante pela função
-- `vitrine()` do 06, que pede o apelido. Nada além disso.
-- ---------------------------------------------------------------------------

grant usage on schema public to anon, authenticated;

grant select, insert, update, delete on
  public.saloes, public.perfis, public.vinculos, public.profissionais,
  public.servicos, public.servicos_profissionais, public.jornadas,
  public.bloqueios, public.clientes, public.agendamentos,
  public.agendamento_servicos, public.lista_espera, public.produtos,
  public.comandas, public.comanda_itens, public.pagamentos
  to authenticated;

grant select on public.comandas_totais to authenticated;
grant select on public.planos to anon, authenticated;
grant select on public.assinaturas to authenticated;

revoke all on public.contadores from anon, authenticated;

-- ###########################################################################
-- ## 03_onboarding.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 03_onboarding.sql
-- O dono se cadastra sozinho. Rodar DEPOIS do 01 e do 02.
--
-- O problema que este arquivo resolve: a policy `salao_criar` só deixa
-- `is_super()` inserir restaurante, e isso está certo — criar inquilino é ato da
-- plataforma. Mas se só a plataforma cria, alguém precisa atender o telefone
-- toda vez que um barbeiro quiser testar às 23h de domingo.
--
-- A saída é uma função `security definer`: ela passa por cima do RLS, mas
-- faz exatamente uma coisa, com as regras todas dentro. O dono não ganha
-- permissão de escrever em `saloes`; ele ganha permissão de chamar ESTA
-- função, que escreve por ele do jeito certo.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O APELIDO DO RESTAURANTE NO ENDEREÇO
-- ---------------------------------------------------------------------------

-- "Barbearia Os Meninos dá Vila" -> "barbearia-os-meninos-da-vila"
-- `unaccent` resolveria isso, mas é extensão a mais para instalar; a
-- tradução literal cobre o português e não deixa dependência pendurada.
create or replace function public.virar_slug(p_texto text)
returns text language sql immutable as $$
  select trim(both '-' from
    regexp_replace(
      regexp_replace(
        lower(translate(coalesce(p_texto,''),
          'áàâãäéèêëíìîïóòôõöúùûüçñÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇÑ',
          'aaaaaeeeeiiiiooooouuuucnaaaaaeeeeiiiiooooouuuucn')),
        '[^a-z0-9]+', '-', 'g'),
      '-{2,}', '-', 'g'))
$$;

-- O apelido está livre? A tela pergunta enquanto a pessoa digita, então
-- precisa ser alcançável por quem ainda não fez login.
create or replace function public.slug_disponivel(p_slug text)
returns boolean language sql stable security definer set search_path = public as $$
  select p_slug ~ '^[a-z0-9][a-z0-9-]{1,48}[a-z0-9]$'
     and not exists (select 1 from public.saloes where slug = p_slug)
$$;

-- Sugere um apelido livre a partir do nome. Se "barbearia-do-ze" já existe,
-- tenta "barbearia-do-ze-2", e assim por diante — em vez de devolver erro e
-- deixar a pessoa adivinhando.
create or replace function public.sugerir_slug(p_nome text)
returns text language plpgsql stable security definer set search_path = public as $$
declare base text; tentativa text; i int := 1;
begin
  base := left(public.virar_slug(p_nome), 40);
  if length(base) < 3 then base := 'salao'; end if;
  tentativa := base;
  while exists (select 1 from public.saloes where slug = tentativa) loop
    i := i + 1;
    tentativa := base || '-' || i;
    if i > 200 then                       -- rede, para não girar à toa
      tentativa := base || '-' || substr(md5(random()::text), 1, 6);
      exit;
    end if;
  end loop;
  return tentativa;
end $$;

-- Documento fiscal fica separado, com RLS próprio: é o dado mais sensível
-- do cadastro do dono e não tem por que morar perto do resto.
create table if not exists public.documentos_cobranca (
  salao_id  uuid primary key references public.saloes(id) on delete cascade,
  documento text not null check (documento ~ '^[0-9]{11}$|^[0-9]{14}$'),
  criado_em timestamptz not null default now()
);

alter table public.documentos_cobranca enable row level security;

drop policy if exists doc_ler on public.documentos_cobranca;
create policy doc_ler on public.documentos_cobranca for select to authenticated
  using ( e_gestor(salao_id) );

-- Só a plataforma escreve. O dono manda o documento pela função de cadastro;
-- depois disso, mudar CPF de contrato é assunto de suporte, não de tela.
drop policy if exists doc_gerir on public.documentos_cobranca;
create policy doc_gerir on public.documentos_cobranca for all to authenticated
  using ( is_super() ) with check ( is_super() );

grant select on public.documentos_cobranca to authenticated;

-- ---------------------------------------------------------------------------
-- 2) CRIAR O RESTAURANTE
--
-- Uma chamada faz tudo o que precisa acontecer junto: o restaurante, a assinatura
-- em teste, o vínculo de dono e o primeiro profissional. Se qualquer parte
-- falhar, nada fica pela metade — é uma função, logo uma transação.
--
-- Meia criação seria o pior resultado possível: um restaurante sem dono é um
-- registro que ninguém alcança nem para apagar, porque o RLS pede vínculo.
-- ---------------------------------------------------------------------------

create or replace function public.criar_salao(
  p_nome_salao   text,
  p_tipo         text default 'salao',
  p_slug         text default null,
  p_telefone     text default null,
  p_documento    text default null,      -- CPF ou CNPJ, para a cobrança
  p_origem       text default null,      -- por onde a pessoa nos achou
  p_indicado_por text default null
)
returns table (salao_id uuid, slug text)
language plpgsql security definer set search_path = public as $$
declare
  v_perfil uuid := auth.uid();
  v_slug   text;
  v_salao  uuid;
  v_dias   int := 30;                     -- duração do teste grátis (61_teste_30_dias)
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

  -- Uma pessoa dona de muitos restaurantes é possível (rede de barbearias), mas
  -- dezenas viram fábrica de teste grátis. O limite é folgado de propósito.
  if (select count(*) from public.vinculos
       where perfil_id = v_perfil and papel = 'dono') >= 10 then
    raise exception 'Você já tem 10 estabelecimentos. Fale com a gente para abrir mais.'
      using errcode = 'check_violation';
  end if;

  v_slug := coalesce(nullif(btrim(p_slug), ''), public.sugerir_slug(p_nome_salao));
  v_slug := public.virar_slug(v_slug);

  if not public.slug_disponivel(v_slug) then
    -- Não devolve erro seco: escolhe o próximo livre e avisa qual ficou.
    v_slug := public.sugerir_slug(v_slug);
  end if;

  insert into public.saloes (slug, nome, tipo, telefone, whatsapp, status)
  values (v_slug, btrim(p_nome_salao),
          coalesce(nullif(p_tipo,''), 'salao'),
          p_telefone, p_telefone, 'ativo')
  returning id into v_salao;

  insert into public.assinaturas
    (salao_id, plano, status, trial_ate, origem, indicado_por)
  /* O "hoje" do teste é o do RESTAURANTE, e não o do servidor (UTC). Depois das
     21h em Brasília o servidor já está no dia seguinte, e o teste nascia
     com um dia a mais do que a tela prometia. */
  values (v_salao, 'trial', 'trial',
          (now() at time zone coalesce((select s.fuso from public.saloes s where s.id = v_salao),
                                       'America/Sao_Paulo'))::date + v_dias,
          p_origem, p_indicado_por);

  insert into public.vinculos (perfil_id, salao_id, papel, status)
  values (v_perfil, v_salao, 'dono', 'ativo');

  -- O dono também atende, na esmagadora maioria dos casos. Já entra como o
  -- primeiro profissional — e é justamente o 1 que o teste grátis permite.
  insert into public.profissionais (salao_id, perfil_id, nome, comissao_pct)
  select v_salao, v_perfil, p.nome, 100 from public.perfis p where p.id = v_perfil;

  -- O documento é da COBRANÇA, não do restaurante: guardar CPF junto do cadastro
  -- público seria expor documento em tabela que o cliente final lê.
  --
  -- ⚠ Repare no `documentos_cobranca.salao_id` escrito por extenso. Esta
  -- função declara `returns table (salao_id …)`, e isso cria uma variável de
  -- saída com o MESMO NOME da coluna. Um `where salao_id = …` solto aqui
  -- dentro para o Postgres com "column reference is ambiguous" — foi
  -- exatamente o que aconteceu na primeira versão. Dentro de plpgsql com
  -- OUT params, qualifique sempre.
  -- Insert simples, sem `on conflict`: o restaurante nasceu duas linhas acima,
  -- então não existe documento para conflitar. E o alvo do `on conflict` é
  -- um dos poucos lugares do SQL que NÃO aceita qualificação por tabela,
  -- então ali a ambiguidade não teria conserto.
  if p_documento is not null and btrim(p_documento) <> '' then
    insert into public.documentos_cobranca (salao_id, documento)
    values (v_salao, regexp_replace(p_documento, '\D', '', 'g'));
  end if;

  return query select v_salao, v_slug;
end $$;

-- ---------------------------------------------------------------------------
-- 3) QUEM PODE CHAMAR O QUÊ
--
-- `criar_salao` é a única porta pela qual alguém de fora cria inquilino, e
-- é por isso que ela é curta e fechada. Já a consulta de apelido precisa
-- abrir para quem ainda não entrou: a tela de cadastro pergunta enquanto a
-- pessoa digita, antes de existir login.
-- ---------------------------------------------------------------------------

revoke all on function public.criar_salao(text,text,text,text,text,text,text) from public;
grant execute on function public.criar_salao(text,text,text,text,text,text,text)
  to authenticated;

grant execute on function public.slug_disponivel(text) to anon, authenticated;
grant execute on function public.sugerir_slug(text)    to anon, authenticated;
grant execute on function public.virar_slug(text)      to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4) O QUE O DONO VÊ DA PRÓPRIA CONTA
--
-- Uma vista só, para a tela de assinatura não precisar de quatro consultas.
-- `security_invoker` é obrigatório: sem isso a vista roda com os poderes de
-- quem a criou e um dono leria a conta do outro.
-- ---------------------------------------------------------------------------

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
              then greatest(a.trial_ate - current_date, 0) end as dias_de_teste
    from public.assinaturas a
    join public.saloes s  on s.id = a.salao_id
    join public.planos pl on pl.codigo = a.plano;

grant select on public.minha_assinatura to authenticated;

-- ###########################################################################
-- ## 04_imagens.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — imagens do restaurante (Supabase Storage)
-- ---------------------------------------------------------------------------
-- Logo, foto da fachada/equipe e foto por serviço. São três imagens com o
-- mesmo destino e a mesma regra, então um balde só resolve.
--
-- O balde é PÚBLICO para leitura, e isso é escolha, não descuido: essas fotos
-- existem para aparecer na vitrine, que abre antes de qualquer login. Uma
-- imagem atrás de autenticação numa página pública é imagem que não carrega.
--
-- O que NÃO é público é a escrita. Só quem é dono ou gerente do restaurante escreve,
-- e só dentro da pasta do próprio restaurante.
--
-- Convenção de caminho — é ela que a policy usa para saber de quem é o arquivo:
--
--     <salao_id>/logo.jpg
--     <salao_id>/capa.jpg
--     <salao_id>/servico-<servico_id>.jpg
--
-- A primeira pasta é sempre o uuid do restaurante. Sem isso, qualquer dono logado
-- sobrescreveria a logo do restaurante do vizinho.
--
-- Rode DEPOIS do 01, 02 e 03.
-- ===========================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('salao', 'salao', true, 3145728,
        array['image/jpeg','image/png','image/webp'])
on conflict (id) do update
   set public             = excluded.public,
       file_size_limit    = excluded.file_size_limit,
       allowed_mime_types = excluded.allowed_mime_types;

-- O limite de 3 MB é a última linha de defesa. O navegador já reduz a imagem
-- antes de enviar (imagens.js), mas quem chama a API direto não passa por lá —
-- e um balde sem limite é conta de armazenamento crescendo sozinha.

-- ---------------------------------------------------------------------------
-- De qual restaurante é este arquivo
-- ---------------------------------------------------------------------------
-- `storage.foldername(name)` devolve as pastas do caminho. A primeira é o uuid
-- do restaurante. O regexp antes do cast não é preciosismo: um arquivo solto na raiz
-- do balde, ou numa pasta com nome qualquer, faria o `::uuid` levantar exceção
-- dentro da policy — e policy que levanta exceção derruba a consulta inteira,
-- em vez de simplesmente negar.
create or replace function public.salao_do_arquivo(p_nome text)
returns uuid language sql immutable set search_path = public, storage as $$
  select case
    when (storage.foldername(p_nome))[1] ~*
         '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    then (storage.foldername(p_nome))[1]::uuid
  end
$$;

-- ---------------------------------------------------------------------------
-- Policies do balde
-- ---------------------------------------------------------------------------
drop policy if exists img_ler      on storage.objects;
drop policy if exists img_enviar   on storage.objects;
drop policy if exists img_trocar   on storage.objects;
drop policy if exists img_apagar   on storage.objects;

-- Ler: qualquer um, inclusive quem nunca fez login. É a vitrine.
create policy img_ler on storage.objects for select to anon, authenticated
  using ( bucket_id = 'salao' );

-- Escrever: só gestor, só na pasta do próprio restaurante.
create policy img_enviar on storage.objects for insert to authenticated
  with check (
    bucket_id = 'salao'
    and public.e_gestor(public.salao_do_arquivo(name))
  );

create policy img_trocar on storage.objects for update to authenticated
  using      ( bucket_id = 'salao' and public.e_gestor(public.salao_do_arquivo(name)) )
  with check ( bucket_id = 'salao' and public.e_gestor(public.salao_do_arquivo(name)) );

create policy img_apagar on storage.objects for delete to authenticated
  using ( bucket_id = 'salao' and public.e_gestor(public.salao_do_arquivo(name)) );

grant execute on function public.salao_do_arquivo(text) to anon, authenticated;

-- ###########################################################################
-- ## 05_agenda.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 05: a agenda pública
--
-- Este arquivo existe por um motivo só: hoje quem calcula horário livre é o
-- JavaScript de `cardapio.html`, contra o localStorage. Isso funciona para
-- conhecer o sistema e não funciona para nada além disso — o link que o dono
-- copia no fim do cadastro abre vazio no celular da cliente, porque o dado
-- mora no navegador dele.
--
-- Aqui a conta passa a ser do banco. Duas funções:
--
--   horarios_livres()  — que horas cabem, para este profissional, neste dia
--   agendar()          — marca, ou explica por que não deu
--
-- ── POR QUE `security definer` ─────────────────────────────────────────────
-- Quem abre o link é `anon`: não fez login, e o RLS não deixa ele chegar em
-- `agendamentos`, `jornadas` nem `bloqueios` — e está certo, porque a lista de
-- clientes do restaurante não é pública. Mas o horário vago é. Estas funções rodam
-- com o dono delas, olham o que precisam, e devolvem SÓ o horário.
--
-- Toda função aqui leva `set search_path = public`. Sem isso, quem consegue
-- criar uma tabela num schema que venha antes no caminho consegue fazer a
-- função `security definer` ler a tabela dele em vez da nossa.
--
-- ── A REGRA QUE NÃO SE NEGOCIA ─────────────────────────────────────────────
-- A duração e o preço NUNCA vêm do navegador. `agendar()` recebe a LISTA DE
-- SERVIÇOS e soma a duração aqui dentro. Se recebesse `duracao_min`, qualquer
-- pessoa com o console aberto marcaria uma escova de 3 horas ocupando 15
-- minutos da agenda — e a cadeira estaria vendida em dobro no dia seguinte.
-- Mesma coisa com o preço: chega do banco, não do formulário.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) Peças pequenas
-- ---------------------------------------------------------------------------

-- Telefone só serve para achar a mesma pessoa de novo se for guardado sempre
-- do mesmo jeito. Existe um índice único em (salao_id, telefone): sem
-- normalizar, "(51) 99887-6655" e "51998876655" viram duas fichas da mesma
-- cliente, e o histórico dela racha no meio.
create or replace function public.so_digitos(p_texto text)
returns text language sql immutable set search_path = public as $$
  select nullif(regexp_replace(coalesce(p_texto, ''), '[^0-9]', '', 'g'), '')
$$;

/* MESMA PESSOA? — pelo primeiro nome, e sem fingir certeza.

   Serve a UMA decisão: uma ficha achada pelo TELEFONE pode ser amarrada à
   conta de quem está marcando? Sem verificação por SMS não existe prova de
   que o número seja de quem digitou, então a resposta tem que ser um palpite
   — e um palpite conservador.

   Igualdade exata não serve, e isso foi medido: a mesma mulher marcou sem
   login como "Juliana Ferreira" e depois, com conta, como "Ju Barbosa".
   Recusar ali deixaria a pessoa desamarrada da própria ficha para sempre.

   Então compara só o PRIMEIRO nome, e por prefixo nos dois sentidos: "ju"
   casa com "juliana", "maria" não casa com "ana". Dois caracteres é o mínimo
   — abaixo disso qualquer inicial casaria com meio restaurante.

   Isto erra nos dois sentidos e não tem como não errar: duas Marias
   diferentes no mesmo número passam, e "Bia"/"Beatriz" não passa. É o preço
   de não ter SMS, e está escrito aqui para ninguém confundir com garantia. */
create or replace function public.mesmo_primeiro_nome(a text, b text)
returns boolean language sql immutable set search_path = public as $$
  select case when a is null or b is null then false else (
    select p <> '' and q <> ''
       and length(p) >= 2 and length(q) >= 2
       and left(p, least(length(p), length(q)))
         = left(q, least(length(p), length(q)))
      from (select lower(split_part(btrim(a), ' ', 1)) as p,
                   lower(split_part(btrim(b), ' ', 1)) as q) n
  ) end
$$;

-- Até quando o restaurante aceita marcação. Serve para dois problemas reais: quem
-- marca para daqui a seis meses quase sempre falta, e agenda aberta até o
-- infinito tira do dono a liberdade de mudar jornada, preço ou equipe.
create or replace function public.dias_liberados(p_salao uuid)
returns int language sql stable set search_path = public as $$
  select greatest(1, least(365,
    coalesce((select (cfg->>'diasLiberados')::int from public.saloes
               where id = p_salao and cfg->>'diasLiberados' ~ '^[0-9]+$'), 30)))
$$;

-- Hoje NO FUSO DO RESTAURANTE, que não é o fuso de quem está olhando. Uma cliente
-- em Portugal abrindo o link de um restaurante de Porto Alegre às 3h da manhã dela
-- tem que ver o dia que é lá, não o dela.
create or replace function public.hoje_no_salao(p_salao uuid)
returns date language sql stable set search_path = public as $$
  select (now() at time zone coalesce(
           (select fuso from public.saloes where id = p_salao),
           'America/Sao_Paulo'))::date
$$;

-- ---------------------------------------------------------------------------
-- 2) Quanto tempo leva, quanto custa
--
-- A duração é a soma de `duracao_min + intervalo_min` de cada serviço. O
-- intervalo (arrumar a estação, lavar pincel) conta na agenda mas não aparece
-- para o cliente como parte do serviço — se não contasse, o profissional
-- chegaria atrasado no próximo por construção.
--
-- `servicos_profissionais` pode sobrescrever duração e preço: a Ana faz mecha
-- em 2h, a Bia em 3h. Quando há linha para aquele par, ela manda.
-- ---------------------------------------------------------------------------
create or replace function public.duracao_dos_servicos(
  p_profissional uuid, p_servicos uuid[])
returns int language sql stable set search_path = public as $$
  select coalesce(sum(
           coalesce(sp.duracao_min, s.duracao_min) + s.intervalo_min), 0)::int
    from public.servicos s
    left join public.servicos_profissionais sp
           on sp.servico_id = s.id and sp.profissional_id = p_profissional
   where s.id = any(p_servicos)
$$;

create or replace function public.preco_dos_servicos(
  p_profissional uuid, p_servicos uuid[])
returns numeric language sql stable set search_path = public as $$
  select coalesce(sum(coalesce(sp.preco, s.preco)), 0)::numeric(10,2)
    from public.servicos s
    left join public.servicos_profissionais sp
           on sp.servico_id = s.id and sp.profissional_id = p_profissional
   where s.id = any(p_servicos)
$$;

-- Este profissional faz TODOS estes serviços?
--
-- Sem nenhuma linha em `servicos_profissionais`, considera-se que ele faz
-- tudo. É como um restaurante pequeno começa — um profissional, cinco serviços,
-- nenhum cruzamento cadastrado — e exigir o cadastro antes de usar é o tipo
-- de exigência que faz o dono desistir na primeira tarde.
create or replace function public.profissional_faz(
  p_profissional uuid, p_servicos uuid[])
returns boolean language sql stable set search_path = public as $$
  select case
    when not exists (select 1 from public.servicos_profissionais
                      where profissional_id = p_profissional) then true
    else not exists (
      select 1 from unnest(p_servicos) as pedido(id)
       where not exists (
         select 1 from public.servicos_profissionais sp
          where sp.profissional_id = p_profissional and sp.servico_id = pedido.id))
  end
$$;

-- ---------------------------------------------------------------------------
-- 3) O restaurante aceita marcação online agora?
--
-- Uma função só, porque as duas pontas precisam da MESMA resposta.
-- `horarios_livres()` usa para não oferecer, e `agendar()` usa para não
-- aceitar. Se cada uma tivesse a sua cópia da regra, um dia elas discordariam
-- — e o jeito de descobrir seria uma cliente vendo "13:00 disponível" e
-- levando "esse horário não está mais livre" ao clicar.
--
-- Devolve null quando está tudo certo, ou o motivo em português.
-- ---------------------------------------------------------------------------
create or replace function public.porque_nao_agenda(
  p_profissional uuid, p_data date, p_servicos uuid[])
returns text language plpgsql stable security definer set search_path = public as $$
declare
  v_salao uuid;
  v_hoje  date;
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

  -- O profissional existe e está ativo, mas o restaurante caiu para um plano que
  -- não comporta a equipe inteira. O gatilho de cota recusaria a marcação lá
  -- na frente; melhor não oferecer o horário do que oferecer e voltar atrás.
  if not public.profissional_na_cota(p_profissional) then
    return 'Este profissional não está atendendo pela agenda online.';
  end if;

  if not public.recurso_bool(v_salao, 'agenda_online') then
    return 'Este restaurante não está aceitando marcação pela internet.';
  end if;

  -- Todo serviço pedido tem que ser deste restaurante, estar ativo e aceitar
  -- online. Sem esta conferência, dá para marcar um serviço de OUTRO restaurante
  -- colando o id na chamada — e o preço que entraria na comanda seria o de lá.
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

  return null;
end $$;

-- ---------------------------------------------------------------------------
-- 4) horarios_livres()
--
-- Devolve os inícios possíveis, em timestamptz. A tela formata no fuso do
-- restaurante (que vem em `saloes_publicos.fuso`), não no fuso do aparelho.
--
-- O passo é de 15 minutos e a última vaga é a que ainda TERMINA dentro da
-- jornada: com jornada até 19:00 e serviço de 40 minutos, 18:20 é oferecido e
-- 18:30 não. Duas linhas de jornada no mesmo dia significam almoço no meio, e
-- o laço trata cada uma por vez — por isso o horário do almoço simplesmente
-- não existe na lista, em vez de aparecer e ser recusado depois.
-- ---------------------------------------------------------------------------
create or replace function public.horarios_livres(
  p_profissional uuid, p_data date, p_servicos uuid[])
returns setof timestamptz
language plpgsql stable security definer set search_path = public as $$
declare
  v_salao   uuid;
  v_fuso    text;
  v_duracao int;
  v_passo   constant interval := '15 minutes';
  -- Ninguém quer receber "disponível: daqui a 4 minutos". Meia hora é o
  -- mínimo para a pessoa conseguir sair de casa.
  v_cedo_demais constant interval := '30 minutes';
  j         record;
  v_ini     timestamptz;
  v_fim     timestamptz;
  v_ate     timestamptz;
begin
  if public.porque_nao_agenda(p_profissional, p_data, p_servicos) is not null then
    return;
  end if;

  select p.salao_id, sa.fuso into v_salao, v_fuso
    from public.profissionais p
    join public.saloes sa on sa.id = p.salao_id
   where p.id = p_profissional;

  v_duracao := public.duracao_dos_servicos(p_profissional, p_servicos);
  if v_duracao <= 0 then return; end if;

  /* ⚠ AS FAIXAS SÃO COSTURADAS ANTES DE VIRAREM HORÁRIO

     Uma jornada pode estar cadastrada em duas faixas que se cruzam — 08:00
     às 13:00 e 12:00 às 18:00 é erro de digitação comum, e o painel aceita.
     Percorrendo as faixas cruas, o trecho comum saía DUAS VEZES, e a lista
     ainda voltava no tempo: ...12:15, 12:30, 12:00, 12:15... A cliente via
     o mesmo horário repetido e o relógio andando para trás no meio da tela.

     `costurar` funde o que encosta ou se sobrepõe, em ordem. Faixas
     separadas de verdade — manhã e tarde com almoço no meio — continuam
     separadas, que é o certo. */
  for j in
    with cruas as (
      select inicio, fim from public.jornadas
       where profissional_id = p_profissional
         and dia_semana = extract(dow from p_data)::smallint
    ),
    marcadas as (
      select inicio, fim,
             case when inicio <= max(fim) over (
                    order by inicio, fim
                    rows between unbounded preceding and 1 preceding)
                  then 0 else 1 end as nova
        from cruas
    ),
    grupos as (
      select inicio, fim,
             sum(nova) over (order by inicio, fim
                             rows between unbounded preceding and current row) as g
        from marcadas
    )
    select min(inicio) as inicio, max(fim) as fim
      from grupos group by g order by 1
  loop
    -- A hora da jornada é hora de parede ("09:00 de segunda"). Vira instante
    -- no fuso do restaurante — e é isso que faz a agenda continuar certa na semana
    -- em que o horário de verão muda, porque o restaurante abre às 9 dos dois lados
    -- da virada, não "9 menos uma hora".
    v_ini := ((p_data + j.inicio) at time zone v_fuso);
    v_ate := ((p_data + j.fim)    at time zone v_fuso);

    while v_ini + make_interval(mins => v_duracao) <= v_ate loop
      v_fim := v_ini + make_interval(mins => v_duracao);

      if v_ini >= now() + v_cedo_demais
         and not exists (
           select 1 from public.agendamentos a
            where a.profissional_id = p_profissional
              and a.status in ('pendente','confirmado','em_atendimento','concluido')
              and a.arquivado_em is null
              and tstzrange(a.inicio, a.fim, '[)') && tstzrange(v_ini, v_fim, '[)'))
         and not exists (
           select 1 from public.bloqueios b
            where b.salao_id = v_salao
              and (b.profissional_id = p_profissional or b.profissional_id is null)
              and tstzrange(b.inicio, b.fim, '[)') && tstzrange(v_ini, v_fim, '[)'))
      then
        return next v_ini;
      end if;

      v_ini := v_ini + v_passo;
    end loop;
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- 4.4) O TELEFONE DA FICHA, SÓ EM DÍGITOS
--
-- O painel gravava o telefone do jeito que era digitado — "(11) 98888-7777"
-- — e o caminho da cliente grava por `so_digitos()`. Duas escritas, dois
-- formatos, e dois estragos medidos:
--
--   · A MESMA PESSOA VIRAVA DUAS FICHAS. A ficha é reencontrada pelo
--     telefone, e "(11) 98888-7777" nunca é igual a "11988887777". O
--     histórico da cliente ficava partido em duas.
--
--   · O SEGUNDO CLIENTE SEM TELEFONE NÃO GRAVAVA. Campo vazio virava string
--     vazia, que não é nula, e a trava `ux_cli_tel` é `where telefone is not
--     null`. A recepção recebia "duplicate key value violates unique
--     constraint ux_cli_tel", em inglês, ao cadastrar a segunda pessoa que
--     passou sem deixar número.
--
-- A tela já foi corrigida. Isto arruma o que ficou gravado antes, e a regra
-- passa a valer no banco — que é onde ela não depende de ninguém lembrar.
-- ---------------------------------------------------------------------------

-- String vazia nunca deveria ter entrado: some.
update public.clientes
   set telefone = null
 where telefone is not null
   and public.so_digitos(telefone) is null;

-- A máscara vira dígitos, mas só onde isso não cria choque.
--
-- Dois casos de choque, e os dois são a mesma pessoa em fichas separadas:
-- uma ficha que já tem os dígitos, ou duas mascaradas que limpam para o mesmo
-- número. Juntar fichas é mover agendamento, comanda e histórico de uma para
-- outra, e isso NAO se faz por migração automática — some dinheiro ou some
-- atendimento, e ninguém fica sabendo qual. As que colidem ficam como estão,
-- à espera de o restaurante decidir qual é qual.
with alvo as (
  select c.id,
         public.so_digitos(c.telefone) as limpo,
         row_number() over (partition by c.salao_id, public.so_digitos(c.telefone)
                            order by c.criado_em, c.id) as ordem
    from public.clientes c
   where c.telefone is not null
     and public.so_digitos(c.telefone) is not null
     and c.telefone <> public.so_digitos(c.telefone)
)
update public.clientes c
   set telefone = a.limpo
  from alvo a
 where c.id = a.id
   and a.ordem = 1
   and not exists (select 1 from public.clientes o
                    where o.salao_id = c.salao_id
                      and o.id <> c.id
                      and o.telefone = a.limpo);

-- E a regra passa a ser do banco.
--
-- `not valid` de propósito: as fichas que colidiram acima continuam com
-- máscara, e validá-las agora derrubaria a instalação inteira por causa de um
-- cadastro antigo. `not valid` recusa toda escrita NOVA fora do formato, que
-- é o que impede o defeito de voltar, e deixa o passado em paz.
do $trava$
begin
  if not exists (select 1 from pg_constraint
                  where conname = 'cli_tel_so_digitos'
                    and conrelid = 'public.clientes'::regclass) then
    alter table public.clientes
      add constraint cli_tel_so_digitos
      check (telefone is null or telefone ~ '^[0-9]+$') not valid;
  end if;
end $trava$;

/* ---------------------------------------------------------------------------
   4.5) ficha_do_cliente() — acha a ficha, ou cria

   ⚠ ESTA FUNÇÃO EXISTE PORQUE A MESMA BUSCA ESTAVA ESCRITA TRÊS VEZES

   `agendar()` aqui, `agendar()` de novo no 09_cliente.sql (que substitui
   esta) e `entrar_na_fila()`. Três cópias, e a regra estava errada nas três
   do mesmo jeito — procurava-se a ficha SÓ pelo telefone.

   O estrago: quem já tinha ficha no restaurante e marcava digitando um número
   diferente do que estava lá (trocou de chip, digitou o do marido, corrigiu
   o DDD) não era encontrado, caía no insert, e o insert batia na trava
   `ux_cli_perfil` — que existe justamente para a mesma pessoa não ter duas
   fichas no mesmo restaurante. O que a cliente via, no fim de um agendamento
   inteiro preenchido:

       Não consegui marcar.
       duplicate key value violates unique constraint "ux_cli_perfil"

   Erro de banco em inglês na cara de quem só queria marcar horário, e sem
   saída nenhuma: tentar de novo dava o mesmo. O restaurante perde a marcação e nem
   fica sabendo que perdeu.

   Agora quem está logado é procurado PELO PERFIL primeiro — é a identidade
   que a trava protege. O telefone é o segundo caminho, para quem não tem
   conta. E, corrigido num lugar só, fica corrigido nos três.
   --------------------------------------------------------------------------- */
create or replace function public.ficha_do_cliente(
  p_salao uuid, p_nome text, p_tel text
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_perfil  uuid := auth.uid();
  v_cliente uuid;
begin
  /* ⚠ O TELEFONE SEM O 55 NA FRENTE. Comparado ao pé da letra,
     "(51) 99999-8888" e "+55 51 99999-8888" eram duas pessoas: nascia uma
     segunda ficha, com o limite de horários dela, o histórico partido em
     dois e a marca "precisa de confirmação" ficando para trás. O celular
     preenche o campo sozinho no formato internacional, então não é caso raro.
     (A conta é a mesma do `telefone_nacional()` do 09, escrita aqui porque
     este arquivo vem antes.) */
  p_tel := nullif(public.so_digitos(p_tel), '');
  if length(p_tel) >= 12 and left(p_tel, 2) = '55' then p_tel := substr(p_tel, 3); end if;

  if v_perfil is not null then
    select c.id into v_cliente from public.clientes c
     where c.salao_id = p_salao and c.perfil_id = v_perfil;
  end if;

  if v_cliente is null and p_tel is not null then
    select c.id into v_cliente from public.clientes c
     where c.salao_id = p_salao and c.telefone = p_tel;
    -- Ficha gravada antes desta regra, com o 55: acha do mesmo jeito.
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

  /* Reencontrou a ficha. Só preenche o que falta: sobrescrever o nome
     apagaria a correção que a recepção fez na ficha.

     O telefone novo entra apenas se ninguém mais o tiver neste restaurante — a
     outra trava, `ux_cli_tel`, derrubaria a marcação inteira, e a pessoa
     está aqui para marcar horário, não para arrumar cadastro. Na dúvida fica
     o que já estava, e o restaurante conserta pelo painel. */
  update public.clientes c
     set perfil_id = case
           when c.perfil_id is not null then c.perfil_id
           when v_perfil is null then null
           /* A ficha foi achada pelo TELEFONE, não pelo login. Sem SMS não
              existe prova de que o número é de quem digitou: pode ser o do
              marido, o da mãe, ou um dígito trocado. Amarrar a conta à ficha
              nesse caso adotaria o histórico de outra pessoa PARA SEMPRE —
              dali em diante toda marcação cairia lá.

              Com o nome batendo, é a mesma pessoa criando conta depois de já
              ter sido cadastrada no balcão — o caso comum, e esse continua
              amarrando. */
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

-- ---------------------------------------------------------------------------
-- 5) agendar()
--
-- Marca de verdade. Recebe a lista de serviços, nunca a duração nem o preço.
--
-- Quem chama é `anon` (cliente sem login) ou `authenticated` (cliente com
-- conta). Nos dois casos a ficha do cliente sai de `ficha_do_cliente()`, que
-- procura pelo perfil de quem está logado antes de procurar pelo telefone.
-- ---------------------------------------------------------------------------
/* ⚠ O DROP É O QUE FAZ ESTE ARQUIVO PODER RODAR DUAS VEZES

   O 09_cliente.sql substitui esta função por uma que devolve o `token` de
   gerenciamento — uma coluna a mais no retorno. E `create or replace` NÃO
   muda tipo de retorno: ele recusa com

       cannot change return type of existing function

   Então, num banco que já foi instalado, a SEGUNDA passada do 00_tudo.sql
   morria aqui — no 05, tentando rebaixar a função de volta à versão sem
   token. O arquivo que promete "pode rodar quantas vezes quiser" quebrava na
   segunda, e a mensagem falava de tipo de retorno, que não diz nada para
   quem só colou o arquivo de novo.

   Com o drop, a segunda passada derruba a versão do 09, recria esta, e o 09
   logo em seguida põe a dele de volta. Ordem preservada, resultado idêntico. */
drop function if exists public.agendar(uuid, timestamptz, uuid[], text, text, text, text);
create or replace function public.agendar(
  p_profissional  uuid,
  p_inicio        timestamptz,
  p_servicos      uuid[],
  p_nome          text,
  p_telefone      text,
  p_atendido_nome text default null,
  p_obs           text default null)
returns table (id uuid, inicio timestamptz, fim timestamptz, valor numeric)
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
  v_fim      timestamptz;
  v_valor    numeric(10,2);
  v_abertos  int;
  v_quem     text;
  v_ordem    smallint := 1;
  s          record;
begin
  v_nome := nullif(btrim(coalesce(p_nome, '')), '');
  v_tel  := public.so_digitos(p_telefone);

  if v_nome is null then
    raise exception 'Diga seu nome para a gente saber quem esperar.'
      using errcode = 'check_violation';
  end if;

  -- 10 dígitos = fixo com DDD, 11 = celular. Abaixo disso é engano de
  -- digitação, e telefone errado é agendamento que vira falta: ninguém
  -- consegue avisar a pessoa de nada.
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

  -- A MESMA função que decidiu o que mostrar decide o que aceitar. Ninguém
  -- passa por aqui só porque montou a chamada na mão.
  v_motivo := public.porque_nao_agenda(p_profissional, v_data, p_servicos);
  if v_motivo is not null then
    raise exception '%', v_motivo using errcode = 'check_violation';
  end if;

  -- E o horário pedido tem que ser um dos que a função oferece. Isto fecha de
  -- uma vez o encaixe fora da jornada, o horário no meio do almoço, o que já
  -- está ocupado, o que cai em bloqueio e o "daqui a 4 minutos" — sem repetir
  -- nenhuma dessas regras aqui, que é como elas acabariam divergindo.
  if not exists (
    select 1 from public.horarios_livres(p_profissional, v_data, p_servicos) h
     where h = p_inicio)
  then
    raise exception 'Esse horário não está mais livre. Escolha outro, por favor.'
      using errcode = 'check_violation';
  end if;

  v_duracao := public.duracao_dos_servicos(p_profissional, p_servicos);
  v_valor   := public.preco_dos_servicos(p_profissional, p_servicos);
  v_fim     := p_inicio + make_interval(mins => v_duracao);

  -- A ficha do cliente. A regra inteira mora em `ficha_do_cliente()` — as
  -- três funções que precisam dela chamam a mesma, e é por isso que ela
  -- existe (ver o comentário lá em cima).
  v_cliente := public.ficha_do_cliente(v_salao, v_nome, v_tel);

  /* QUEM DE FATO VEM, quando o nome informado não é o da ficha.

     A ficha é reencontrada pelo telefone, e sem SMS não há prova de que o
     número seja de quem digitou. Se alguém marca com o número da mãe, o
     horário cai na ficha da mãe — e o restaurante liga para a mãe perguntando de
     um horário que ela não marcou.

     Não dá para impedir sem verificar o número de verdade. Dá para o restaurante
     saber: o nome informado fica registrado em `atendido_nome`, que o painel
     mostra como "Quem vem". Melhor um nome a mais na tela do que um telefone
     errado em silêncio. */
  if nullif(btrim(coalesce(p_atendido_nome, '')), '') is null then
    select case when not public.mesmo_primeiro_nome(c.nome, v_nome)
                  then v_nome end
      into v_quem
      from public.clientes c where c.id = v_cliente;
  else
    v_quem := btrim(p_atendido_nome);
  end if;

  -- ── Freio de spam ────────────────────────────────────────────────────────
  -- Marcação online sem senha é um formulário aberto na internet. Sem limite,
  -- um número só entope a agenda inteira de um restaurante em dois minutos — e o
  -- prejuízo é do dono, que passa o dia ligando para horários fantasma.
  --
  -- Três marcações futuras em aberto atende a cliente de verdade (o corte
  -- desta semana, a escova do casamento, a manutenção do mês) e trava quem
  -- está brincando. Cancelou ou foi atendida, libera vaga na conta.
  -- Só o que ela marcou pelo link: o que o restaurante marcou não é spam (ver o 09).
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

  -- ── A marcação ───────────────────────────────────────────────────────────
  begin
    insert into public.agendamentos
      (salao_id, cliente_id, profissional_id, inicio, fim, status, origem,
       valor_previsto, atendido_nome, obs, criado_por)
    values
      (v_salao, v_cliente, p_profissional, p_inicio, v_fim, 'confirmado', 'online',
       v_valor, v_quem,
       nullif(btrim(coalesce(p_obs, '')), ''), v_perfil)
    returning agendamentos.id into v_agend;
  exception
    -- Duas pessoas clicando no mesmo horário no mesmo segundo. A função de
    -- horários livres viu vago para as duas; quem separa é a trava do banco,
    -- e a segunda chega aqui. O erro cru do Postgres fala em "conflicting key
    -- value violates exclusion constraint" — a cliente merece outra frase.
    when exclusion_violation then
      raise exception 'Alguém acabou de marcar esse horário. Escolha outro, por favor.'
        using errcode = 'check_violation';
  end;

  -- Duração, preço e comissão são COPIADOS agora. Se o restaurante reajustar a
  -- tabela amanhã, o que foi combinado com a cliente hoje continua valendo —
  -- e a comissão do profissional é calculada sobre o combinado, não sobre o
  -- preço novo.
  for s in
    select sv.id, coalesce(sp.duracao_min, sv.duracao_min) + sv.intervalo_min as dur,
           coalesce(sp.preco, sv.preco) as preco,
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

  return query select v_agend, p_inicio, v_fim, v_valor;
end $$;

-- ---------------------------------------------------------------------------
-- 5b) horarios_livres_periodo() — a mesma resposta, para a tela inteira
--
-- ── POR QUE UMA SEGUNDA FUNÇÃO EM VEZ DE CHAMAR A PRIMEIRA VÁRIAS VEZES ────
-- A tela da cliente não mostra um dia: mostra a faixa de dias com "12 vagas",
-- "3 vagas", "cheio" embaixo de cada um, e ainda o cartão "próximo horário
-- disponível". Para desenhar isso ela precisa saber de TODOS os dias da
-- janela, para TODOS os profissionais que fazem os serviços escolhidos.
--
-- Rodando na memória do navegador, como era antes, isso é um laço bobo. Vindo
-- do banco, cada volta desse laço é uma viagem até o servidor: 28 dias × 3
-- profissionais = 84 requisições para pintar uma tela. No 3G da cliente, com
-- 300 ms cada, são 25 segundos olhando para uma tela cinza — e ela fecha
-- antes, que é o único desfecho que interessa medir.
--
-- Então o banco responde a pergunta inteira de uma vez. Por dentro é a mesma
-- `horarios_livres()`, chamada em laço aqui, onde o laço custa microssegundos:
-- uma única fonte da verdade sobre o que é um horário livre. Se um dia a regra
-- mudar — passo de 20 minutos, antecedência de uma hora — muda num lugar só, e
-- as duas mudam juntas. Duplicar a lógica aqui seria pedir para as duas
-- discordarem justamente no dia em que alguém marcasse em cima de outro.
--
-- A duração continua saindo dos SERVIÇOS, nunca do navegador: quem chama
-- manda a lista de ids, e a soma acontece lá dentro.
-- ---------------------------------------------------------------------------
create or replace function public.horarios_livres_periodo(
  p_profissionais uuid[], p_de date, p_ate date, p_servicos uuid[])
returns table (profissional_id uuid, inicio timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare
  v_dia   date;
  v_prof  uuid;
  -- Teto de segurança. A janela que a tela pede é de 28 dias; 62 dá folga
  -- para relatório e para o dia em que alguém aumentar a janela do restaurante,
  -- sem deixar uma chamada de fora pedir dois anos de agenda de uma vez.
  v_ate   date := least(p_ate, p_de + 62);
begin
  if p_de is null or p_ate is null or v_ate < p_de then return; end if;

  foreach v_prof in array coalesce(p_profissionais, '{}'::uuid[]) loop
    v_dia := p_de;
    while v_dia <= v_ate loop
      return query
        select v_prof, h
          from public.horarios_livres(v_prof, v_dia, p_servicos) h;
      v_dia := v_dia + 1;
    end loop;
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- 6) Quem pode chamar
--
-- `anon` precisa das duas: a cliente que abre o link não fez login, e obrigar
-- cadastro antes de marcar é o jeito mais rápido de perder a marcação.
--
-- Note que `anon` continua SEM chegar em `agendamentos`, `clientes`,
-- `jornadas` e `bloqueios` — o grant é da função, não das tabelas. Ele
-- consegue marcar e consegue ver horário vago; não consegue ler a agenda do
-- restaurante nem a lista de clientes.
-- ---------------------------------------------------------------------------
/* ⚠ `ficha_do_cliente()` NÃO é para ser chamada de fora. Ela é `security
   definer` e escreve em `clientes`: solta, deixaria qualquer visitante criar
   e alterar ficha em QUALQUER restaurante, inclusive tomar um telefone de outra
   pessoa. Postgres dá execute ao público em toda função nova, então tirar é
   obrigatório — ela existe só para `agendar()` e `entrar_na_fila()`, que já
   conferem tudo antes de chegar nela. */
revoke all on function public.ficha_do_cliente(uuid, text, text) from public;

revoke all on function public.horarios_livres(uuid, date, uuid[]) from public;
revoke all on function public.agendar(uuid, timestamptz, uuid[], text, text, text, text)
  from public;
revoke all on function public.porque_nao_agenda(uuid, date, uuid[]) from public;

revoke all on function public.horarios_livres_periodo(uuid[], date, date, uuid[])
  from public;

grant execute on function public.horarios_livres(uuid, date, uuid[])
  to anon, authenticated;
grant execute on function public.horarios_livres_periodo(uuid[], date, date, uuid[])
  to anon, authenticated;
grant execute on function public.agendar(uuid, timestamptz, uuid[], text, text, text, text)
  to anon, authenticated;
grant execute on function public.porque_nao_agenda(uuid, date, uuid[])
  to anon, authenticated;
grant execute on function public.dias_liberados(uuid)   to anon, authenticated;
grant execute on function public.hoje_no_salao(uuid)    to anon, authenticated;
grant execute on function public.so_digitos(text)       to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 7) Conserto na vitrine pública
--
-- `profissionais_publicos` mostrava todo profissional ativo que aceita
-- online, sem olhar a cota do plano. O restaurante que caiu do plano de 5 para o
-- gratuito continuava com os 5 na tela: a cliente escolhia a Bia, e o gatilho
-- de cota recusava na hora de marcar. Erro do lado errado do funil.
-- ---------------------------------------------------------------------------
create or replace view public.profissionais_publicos as
  select p.id, p.salao_id, coalesce(p.apelido, p.nome) as nome, p.foto,
         array(select sp.servico_id from public.servicos_profissionais sp
                where sp.profissional_id = p.id) as servicos
    from public.profissionais p
    join public.saloes sa on sa.id = p.salao_id
   where p.ativo and p.aceita_online and sa.status = 'ativo'
     and public.profissional_na_cota(p.id);

-- ---------------------------------------------------------------------------
-- E ESTA VISTA NÃO RECEBE PERMISSÃO AQUI
--
-- Havia, nesta linha, um `grant select on public.profissionais_publicos to
-- anon, authenticated`. O 06_vitrine.sql revoga a mesma coisa, então na
-- instalação completa o resultado saía certo — 06 roda depois de 05 — e a
-- contradição passava despercebida.
--
-- Só que "certo porque roda na ordem" não sobrevive a reaplicar só este
-- arquivo, que é o que se faz ao mexer numa função da agenda. Medido: `anon`
-- volta a ler a vista, e uma requisição sem filtro devolve TODOS os
-- profissionais de TODOS os restaurantes, com o salao_id de cada um. É a mesma
-- enumeração da carteira de clientes que o 06 existe para fechar, entrando
-- por outra porta.
--
-- É o gêmeo do defeito que o 02_rls.sql tinha. Quem manda nas três vistas
-- públicas é o 06, sozinho — inclusive nesta.
-- ---------------------------------------------------------------------------

-- ###########################################################################
-- ## 06_vitrine.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 06: a vitrine de UM restaurante
--
-- ── O PROBLEMA QUE ESTE ARQUIVO FECHA ──────────────────────────────────────
-- As vistas `saloes_publicos`, `servicos_publicos` e `profissionais_publicos`
-- estavam liberadas para `anon` sem nenhum filtro. Funcionava, e o isolamento
-- entre donos continuava intacto: nenhum restaurante lia agendamento, cliente ou
-- faturamento de outro — isso o RLS garante e os testes provam.
--
-- Mas havia outra coisa vazando, e não é dado de cliente: é a SUA LISTA DE
-- CLIENTES. Qualquer pessoa com a chave publicável — que fica à vista no
-- código da página, de propósito — pedia
--
--     GET /rest/v1/saloes_publicos
--
-- e recebia TODOS os restaurantes da plataforma, com nome, endereço e WhatsApp. Um
-- concorrente monta com isso uma lista de prospecção pronta: exatamente quem
-- usa o PediHub, onde fica e por onde falar. Você levou meses para reunir
-- essa lista; ela sai numa requisição.
--
-- ── O QUE MUDA ─────────────────────────────────────────────────────────────
-- A cliente chega por um link com o apelido do restaurante. Ela NUNCA precisa de um
-- catálogo — precisa de um restaurante, o dela. Então o catálogo deixa de existir
-- para quem não fez login, e no lugar entra esta função, que só responde
-- quando alguém já sabe o apelido.
--
-- Isso não torna o apelido secreto: quem tem o link tem o restaurante, e é assim
-- que deve ser. O que muda é que ninguém mais ENUMERA. Descobrir um restaurante
-- passa a exigir já conhecê-lo.
--
-- Vem tudo de uma vez — restaurante, serviços e profissionais — em vez de três
-- idas ao servidor. No 3G da cliente, isso é a diferença entre a tela abrir
-- e a tela demorar.
-- ===========================================================================

create or replace function public.vitrine(p_slug text)
returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'salao', jsonb_build_object(
      'id', s.id, 'slug', s.slug, 'nome', s.nome, 'tipo', s.tipo,
      'logo', s.logo, 'capa', s.capa,
      'telefone', s.telefone, 'whatsapp', s.whatsapp,
      'endereco', s.endereco, 'fuso', s.fuso,
      -- A tela precisa saber até quando desenhar o calendário. Sai daqui
      -- pronto, já com o limite aplicado, para a tela não ter que repetir a
      -- regra — e não ter como discordar dela.
      'diasLiberados', public.dias_liberados(s.id),

      /* ── A APARÊNCIA QUE O RESTAURANTE ESCOLHEU ──────────────────────────────
         Só as três chaves visuais, nomeadas uma a uma — nunca o `cfg`
         inteiro. `cfg` é jsonb e vai crescer; devolvê-lo por atacado
         significa publicar para qualquer visitante toda configuração que
         alguém puser lá no futuro, sem ninguém decidir isso. Chave nova só
         aparece aqui se for escrita aqui, de propósito.

         Nulo quer dizer "não escolheu", e a tela usa o padrão dela — assim
         restaurante antigo, criado antes disto existir, continua bonito sem
         precisar de migração. */
      'cor',  s.cfg->>'cor',
      'tema', s.cfg->>'tema',
      /* ── ⚠ AS QUATRO PENEIRAS, E POR QUE NENHUMA USA `::` DIRETO ──────
         `'abacaxi'::boolean` e `'abacaxi'::int` LEVANTAM no Postgres — não
         devolvem nulo. Dentro da `vitrine()` isso não é "o ajuste não pega":
         é a função inteira caindo, e ela é a ÚNICA porta da página da
         cliente. A casa sai do ar por um caractere, com o link que o restaurante
         mandou no WhatsApp.

         Medido, uma chave por vez, num banco de verdade: as quatro derrubavam
         a `vitrine()`. Eram as últimas — o `loja` e o `usaServicos` já tinham
         sido peneirados; estas ficaram para trás porque eu consertei a que
         estava mexendo e não varri o resto.

         ⚠ E O LADO SEGURO NÃO É O MESMO NOS QUATRO.

         `brilho` nasce LIGADO: lixo deixa ligado, que é o visual de hoje.
         `precoNaCapa` nasce DESLIGADO, e a peneira é invertida — só publica
         preço quem escreveu exatamente que quer. Lixo aqui não pode revelar
         valor que o dono não mandou mostrar; é o único dos quatro em que o
         erro custa dinheiro.
         `capaFoco` e `veu` são números sem padrão: lixo vira nulo, e a página
         usa o que ela já usava quando a chave não existia. */
      'precoNaCapa', lower(btrim(coalesce(s.cfg->>'precoNaCapa', 'false')))
                       in ('true', 't', '1', 'yes', 'sim'),
      -- A imagem de fundo da página, que o dono anexa em Identidade visual.
      -- Mora no `cfg` e não numa coluna própria de propósito: `cfg` é jsonb
      -- e já existe, então nenhum restaurante precisa de migração de tabela.
      'fundo', s.cfg->>'fundo',
      -- O brilho do botão principal. Ausente quer dizer LIGADO: é o padrão, e
      -- assim restaurante criado antes disto existir já nasce com ele.
      'brilho', lower(btrim(coalesce(s.cfg->>'brilho', 'true')))
                  not in ('false', 'f', '0', 'no', 'nao', 'não'),
      -- A letra do nome na capa. Nulo = a tela decide pelo tipo do negócio.
      'letra', s.cfg->>'letra',
      /* De onde sai o slide da capa: 'servicos' (as fotos dos serviços) ou
         'galeria' (as mídias que o dono subiu). E a galeria em si — uma
         lista de {url, tipo, legenda}. Vem nomeada, como todo o resto: o
         `cfg` inteiro nunca é devolvido. */
      'slideDe', s.cfg->>'slideDe',
      'galeria', coalesce(s.cfg->'galeria', '[]'::jsonb),
      -- Enquadramento da foto de capa (0 = topo à vista, 100 = pé) e quanto
      -- da imagem de fundo aparece por baixo do véu. Nulo = o padrão da tela.
      'capaFoco', case when s.cfg->>'capaFoco' ~ '^[0-9]+$'
                       then (s.cfg->>'capaFoco')::int end,
      'veu', case when s.cfg->>'veu' ~ '^[0-9]+$'
                  then (s.cfg->>'veu')::int end,
      /* Quanto os cartões fecham sobre a foto de fundo: 'auto', 'vidro' ou
         'fechado'. Nulo = 'auto', que é o que a tela faz sozinha — então
         restaurante criado antes disto não precisa de migração nenhuma.

         ⚠ Precisa ESTAR AQUI para existir. O `cfg` inteiro nunca é
         devolvido, cada chave é nomeada uma a uma, e ajuste que não aparece
         nesta lista fica preso no painel: o dono escolhe, o painel grava, a
         prévia obedece, e a página da cliente nunca fica sabendo. */
      'cartoes', s.cfg->>'cartoes',
      -- 85: o destaque do endereço embaixo do nome (auto, brilho, faixa, nenhum).
      'enderecoEstilo', s.cfg->>'enderecoEstilo',

      /* A FORMA do cartão de serviço: `reta` (o de sempre) ou
         `elegante`. Ausente vale `reta`, então restaurante criado antes
         disto existir não muda de aparência e não há migração.

         ⚠ É outro eixo, e não um valor de `cartoes`. Aquele decide o
         quanto o cartão FECHA sobre a foto de capa; este decide a
         forma. Juntar os dois tornaria impossível pedir moldura
         elegante com fundo de vidro. */
      'moldura', coalesce(s.cfg->>'moldura', 'reta'),

      /* ── A CAMADA DE PERSONALIZAÇÃO POR ESTABELECIMENTO ────────────────
         Cinco chaves, e as cinco AUSENTES no restaurante que nunca mexeu — que é
         o estado de todo restaurante que já existe. Ausente aqui não é "vazio": é
         "faça como sempre fez", e a página da cliente trata assim.

         ⚠ `cores` É UM OBJETO COM BURACOS, DE PROPÓSITO. Cada cor que o dono
         NÃO escolheu fica de fora, e a tela a calcula a partir da principal,
         como faz desde sempre — medindo contraste para decidir a letra. Se
         gravássemos as nove sempre, a conta de hoje congelaria dentro do
         restaurante, e melhorar o cálculo depois não chegaria em ninguém.

         `modo` ausente vale `atual`: o visual de hoje, sem nada novo ligado.
         É o que garante que ninguém acorde com a página diferente. */
      'cores',     coalesce(s.cfg->'cores', '{}'::jsonb),
      'modo',      coalesce(s.cfg->>'modo', 'atual'),
      'logoForma', coalesce(s.cfg->>'logoForma', 'circular'),
      'logoBorda', coalesce(s.cfg->>'logoBorda', 'media'),
      -- A forma da caixa do carrossel. `panoramico` é o 16/8 de antes.
      'slideForma', coalesce(s.cfg->>'slideForma', 'panoramico'),
      /* ── A FITA DO CARRINHO, EM METAL ─────────────────────────────────
         Cinco chaves, e as cinco AUSENTES no restaurante que nunca mexeu. Ausente
         não quer dizer "desligado": quer dizer "o metal de fábrica", que é o
         mesmo do botão de agendar.

         ⚠ `fitaBrilho` SAI COMO BOOLEANO, com a peneira de letra. Não é
         capricho: é a mesma armadilha do `loja` logo acima, e aqui ela morde
         mais fácil porque esta chave é gravada por um botão de dois estados
         — se alguém um dia gravar a string "nao" em vez de `false`, um
         `::boolean` derruba a `vitrine()` inteira. */
      'fitaMetal',  coalesce(s.cfg->>'fitaMetal', 'media'),
      'fitaBrilho', lower(btrim(coalesce(s.cfg->>'fitaBrilho', 'true')))
                      not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'fitaTempo',  coalesce(s.cfg->>'fitaTempo', 'media'),
      /* Sem coalesce: nulo é "não escolhi", e a página herda a cor do botão.
         Um padrão aqui seria uma cor cravada no banco. */
      'fitaCor',    s.cfg->>'fitaCor',
      'fitaBorda',  coalesce(s.cfg->>'fitaBorda', 'reta'),
      'fundoTipo', coalesce(s.cfg->>'fundoTipo', 'cor'),
      'gradiente', s.cfg->>'gradiente',
      -- A divisão da foto de capa: só `reta` sai; nulo é o arco de sempre.
      'capaForma', case when s.cfg->>'capaForma' = 'reta' then 'reta' end,
      -- O estilo dos atalhos da capa. Só objeto passa; os números são
      -- peneirados na página (aplicarAtalhos). Nulo é o cartão com borda.
      'atalhos', case when jsonb_typeof(s.cfg->'atalhos') = 'object'
                      then s.cfg->'atalhos' end,
      -- O acabamento do botão de baixo (metal e faixa de luz): só objeto
      -- passa; a página peneira. Nulo é o liso de sempre.
      'rodape', case when jsonb_typeof(s.cfg->'rodape') = 'object'
                     then s.cfg->'rodape' end,
      -- O botão "Ver produtos": só 'metal' sai; nulo é o discreto de sempre.
      'botaoProdutos', case when s.cfg->>'botaoProdutos' = 'metal' then 'metal' end,
      -- Com uma pessoa só no serviço, pular o "Com quem?". Nasce DESLIGADO
      -- (a tela aparece, com ela marcada) e a peneira é de texto: lixo
      -- mostra a tela, que é o de sempre.
      'pularComQuem', lower(btrim(coalesce(s.cfg->>'pularComQuem', 'false')))
                        in ('true', 't', '1', 'yes', 'sim'),
      -- A abertura com o logo. Só objeto passa; os valores são peneirados na
      -- página (lerIntro). Nulo é "sem abertura", o de sempre.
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
               -- Lista vazia = faz tudo. É como um restaurante pequeno começa, e a
               -- tela já trata assim.
               'servicos', (select coalesce(jsonb_agg(sp.servico_id), '[]'::jsonb)
                              from public.servicos_profissionais sp
                             where sp.profissional_id = p.id))
             order by p.criado_em, p.id)
        from public.profissionais p
       where p.salao_id = s.id and p.ativo and p.aceita_online
         -- A cota do plano vale aqui também: profissional fora da cota não
         -- pode aparecer como opção, senão a cliente escolhe e leva um erro
         -- do gatilho na cara ao confirmar.
         and public.profissional_na_cota(p.id)), '[]'::jsonb)
  )
  from public.saloes s
  where s.slug = p_slug and s.status = 'ativo'
$$;

-- ---------------------------------------------------------------------------
-- Fechar o catálogo
--
-- As vistas continuam existindo — o painel do dono e relatórios futuros usam
-- —, mas param de ser alcançáveis por quem não fez login. E também por quem
-- fez: criar conta leva dois minutos, então deixar aberto para
-- `authenticated` seria a mesma porta com um degrau na frente.
-- ---------------------------------------------------------------------------
revoke all on public.saloes_publicos        from anon, authenticated;
revoke all on public.servicos_publicos      from anon, authenticated;
revoke all on public.profissionais_publicos from anon, authenticated;

revoke all on function public.vitrine(text) from public;
grant execute on function public.vitrine(text) to anon, authenticated;

-- ###########################################################################
-- ## 07_plataforma.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 07: o painel de quem é dono da plataforma
--
-- O `super_admin` já existia no schema e já destrancava tudo: `tem_acesso()`
-- devolve verdadeiro para ele em qualquer restaurante, e as policies de `planos` e
-- `assinaturas` só deixam ELE escrever. O que faltava era o outro lado — um
-- lugar de onde olhar o negócio inteiro, e um jeito de mudar o plano de um
-- restaurante sem digitar UPDATE na mão às onze da noite.
--
-- ── COMO ALGUÉM VIRA SUPER_ADMIN ───────────────────────────────────────────
-- Só por SQL, rodado no painel do Supabase. Não existe tela, não existe botão,
-- não existe chamada de API que promova ninguém — e o teste
-- 02_rls.test.sql prova que nem editando o próprio perfil dá:
--
--     ✓ não consegue se tornar dona da plataforma
--
-- É de propósito. Uma conta super_admin lê a clientela e o faturamento de
-- TODOS os restaurantes. Se houvesse caminho pela aplicação, esse caminho seria o
-- alvo — e um dia alguém acharia a ponta solta. Sem caminho, a única porta é
-- o painel do Supabase, que já exige a senha do projeto.
--
-- O comando está em tests/promover_admin.sql, com as instruções.
--
-- ── DUAS COISAS QUE VALEM A DISCIPLINA ─────────────────────────────────────
-- 1. Use uma conta SEPARADA da que você usa como dono de restaurante. Se um dia
--    você emprestar a tela para alguém ver, ou deixar a sessão aberta num
--    computador, o estrago é do tamanho da conta que estava logada.
-- 2. Ligue a verificação em dois passos nessa conta, no painel do Supabase.
--    É a única credencial do sistema cuja perda não tem conserto parcial.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O retrato do negócio
--
-- Uma chamada, um JSON. Poderia ser meia dúzia de consultas da tela, mas aí a
-- regra de "o que conta como receita" estaria escrita no JavaScript — e
-- receita conferida no navegador é receita que a primeira mudança de tela
-- desalinha.
-- ---------------------------------------------------------------------------
create or replace function public.painel_plataforma()
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_hoje date := current_date;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma abre este painel.'
      using errcode = 'insufficient_privilege';
  end if;

  return jsonb_build_object(

    -- ── Os números do topo ────────────────────────────────────────────────
    'resumo', (
      select jsonb_build_object(
        'saloes',        count(*) filter (where s.status = 'ativo'),
        'suspensos',     count(*) filter (where s.status <> 'ativo'),
        -- Pagante é quem está num plano com preço, em vigor. Trial não é
        -- receita: é esperança. Contar os dois juntos é como um dono de restaurante
        -- somar orçamento com caixa.
        'pagantes',      count(*) filter (
                           where s.status = 'ativo'
                             and coalesce(pl.preco_mes, 0) > 0),
        'em_teste',      count(*) filter (
                           where s.status = 'ativo' and a.status = 'trial'
                             and (a.trial_ate is null or a.trial_ate >= v_hoje)),
        -- Pelo plano que VALE (o `pl`), e não pelo status da assinatura: teste
        -- vencido continua com status 'trial', e por isso não entrava em
        -- conta nenhuma — nem "em teste", nem "no gratuito".
        'no_gratuito',   count(*) filter (
                           where s.status = 'ativo'
                             and coalesce(pl.preco_mes, 0) = 0
                             and coalesce(pl.codigo, 'gratuito') <> 'trial'),
        'inadimplentes', count(*) filter (where a.status = 'inadimplente'),
        -- Receita recorrente do mês: a soma do que os restaurantes ativos pagam
        -- HOJE, pelo plano que vale hoje.
        'mrr',           coalesce(sum(pl.preco_mes) filter (
                           where s.status = 'ativo'), 0)
      )
      from public.saloes s
      left join public.assinaturas a on a.salao_id = s.id
      left join public.planos pl on pl.codigo = public.plano_efetivo(s.id)
    ),

    -- ── Quem precisa de um telefonema esta semana ─────────────────────────
    -- O teste que vence é o momento em que o restaurante decide ficar ou sumir, e é
    -- a única hora em que uma ligação muda o resultado. Depois de vencido, já
    -- virou "aquele sistema que eu testei uma vez".
    'vencendo', coalesce((
      select jsonb_agg(x order by x->>'trialAte')
      from (
        select jsonb_build_object(
          'id', s.id, 'nome', s.nome, 'slug', s.slug,
          'whatsapp', coalesce(s.whatsapp, s.telefone),
          'trialAte', a.trial_ate,
          'faltam', a.trial_ate - v_hoje,
          -- Quem usou o sistema tem chance de virar cliente; quem cadastrou e
          -- nunca voltou, não. O número diz para quem ligar primeiro.
          'agendamentos', (select count(*) from public.agendamentos ag
                            where ag.salao_id = s.id)
        ) as x
        from public.saloes s
        join public.assinaturas a on a.salao_id = s.id
        where s.status = 'ativo' and a.status = 'trial'
          and a.trial_ate between v_hoje and v_hoje + 7
      ) t), '[]'::jsonb),

    -- ── A lista, com o que decide conversa ────────────────────────────────
    'saloes', coalesce((
      select jsonb_agg(x order by x->>'nome')
      from (
        select jsonb_build_object(
          'id', s.id, 'nome', s.nome, 'slug', s.slug, 'tipo', s.tipo,
          'status', s.status,
          'criadoEm', s.criado_em,
          'whatsapp', coalesce(s.whatsapp, s.telefone),
          'plano', public.plano_efetivo(s.id),
          'planoNome', (select nome from public.planos
                         where codigo = public.plano_efetivo(s.id)),
          'preco', (select preco_mes from public.planos
                     where codigo = public.plano_efetivo(s.id)),
          'assinatura', a.status,
          'trialAte', a.trial_ate,
          'venceEm', a.vence_em,
          'origem', a.origem,
          'profissionais', (select count(*) from public.profissionais p
                             where p.salao_id = s.id and p.ativo),
          'limite', public.limite_profissionais(s.id),
          -- Uso do mês corrente, no fuso do restaurante. É o número que diz se o
          -- restaurante está VIVO — plano pago com zero agendamento é cancelamento
          -- esperando acontecer.
          'agendamentosMes', (
            select count(*) from public.agendamentos ag
             where ag.salao_id = s.id
               and ag.status in ('pendente','confirmado','em_atendimento','concluido')
               and ag.arquivado_em is null
               and (ag.inicio at time zone s.fuso)::date
                   >= date_trunc('month', (now() at time zone s.fuso))::date),
          'ultimoAgendamento', (
            select max(ag.criado_em) from public.agendamentos ag
             where ag.salao_id = s.id)
        ) as x
        from public.saloes s
        left join public.assinaturas a on a.salao_id = s.id
      ) t), '[]'::jsonb),

    'planos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'codigo', codigo, 'nome', nome, 'preco', preco_mes,
               'maxProfissionais', max_profissionais, 'ativo', ativo)
             order by ordem, preco_mes)
        from public.planos), '[]'::jsonb)
  );
end $$;

-- ---------------------------------------------------------------------------
-- 2) Mudar o plano de um restaurante
--
-- A policy já deixa o super_admin escrever direto em `assinaturas`. Esta
-- função existe mesmo assim por dois motivos:
--
--   · UPDATE na mão erra. Trocar o plano sem mexer no `status`, ou marcar
--     'ativa' esquecendo o `vence_em`, deixa o restaurante num estado que só
--     aparece semanas depois — no dia em que ele para de funcionar sem
--     motivo, ou continua funcionando sem pagar.
--   · `atualizado_em` passa a ser sempre verdade. Sem isso a coluna mente, e
--     uma coluna que mente é pior que coluna que não existe.
-- ---------------------------------------------------------------------------
create or replace function public.definir_plano(
  p_salao   uuid,
  p_plano   text,
  p_status  text default 'ativa',
  p_vence_em date default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_linha public.assinaturas;
begin
  if not public.is_super() then
    raise exception 'Só a plataforma muda plano.'
      using errcode = 'insufficient_privilege';
  end if;

  if not exists (select 1 from public.planos where codigo = p_plano) then
    raise exception 'Plano % não existe.', p_plano using errcode = 'check_violation';
  end if;

  if p_status not in ('trial','ativa','inadimplente','cancelada') then
    raise exception 'Status % não existe.', p_status using errcode = 'check_violation';
  end if;

  -- Assinatura 'ativa' sem data de vencimento é a que nunca vence: o restaurante
  -- fica com o plano cheio para sempre, de graça, e ninguém percebe porque
  -- nada quebra. Trinta dias é o padrão de quem acabou de pagar o mês.
  insert into public.assinaturas (salao_id, plano, status, vence_em, atualizado_em)
       values (p_salao, p_plano, p_status,
               case when p_status = 'ativa'
                    then coalesce(p_vence_em, current_date + 30)
                    else p_vence_em end,
               now())
  on conflict (salao_id) do update
     set plano = excluded.plano,
         status = excluded.status,
         vence_em = excluded.vence_em,
         atualizado_em = now()
  returning * into v_linha;

  return jsonb_build_object(
    'salaoId', v_linha.salao_id,
    'plano', v_linha.plano,
    'status', v_linha.status,
    'venceEm', v_linha.vence_em,
    -- O que o restaurante passa a ter de verdade, já pela regra do banco. Serve de
    -- conferência imediata: se você marcou 'ativa' com data vencida, o efetivo
    -- volta 'gratuito' e você vê o engano na hora, não no mês que vem.
    'planoEfetivo', public.plano_efetivo(v_linha.salao_id));
end $$;

-- ---------------------------------------------------------------------------
-- 3) Suspender e religar um restaurante
--
-- Suspenso, ele some da vitrine e para de aceitar marcação — o link que a
-- cliente salvou deixa de funcionar na hora. É o que se usa para quem parou
-- de pagar de vez, ou pediu para sair.
--
-- Não apaga nada: o dono volta amanhã e encontra a agenda inteira. Apagar
-- restaurante é outra conversa, e não deve caber num clique.
-- ---------------------------------------------------------------------------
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

  update public.saloes set status = p_status where id = p_salao;

  return jsonb_build_object('salaoId', p_salao, 'de', v_antes, 'para', p_status);
end $$;

-- ---------------------------------------------------------------------------
-- 4) Quem pode chamar
--
-- `authenticated` e não `anon`: as três funções conferem `is_super()` na
-- primeira linha, mas conceder para quem nem fez login seria deixar a porta
-- destrancada confiando no cachorro. Duas camadas custam uma linha.
-- ---------------------------------------------------------------------------
revoke all on function public.painel_plataforma() from public;
revoke all on function public.definir_plano(uuid, text, text, date) from public;
revoke all on function public.definir_status_salao(uuid, text) from public;

grant execute on function public.painel_plataforma() to authenticated;
grant execute on function public.definir_plano(uuid, text, text, date) to authenticated;
grant execute on function public.definir_status_salao(uuid, text) to authenticated;

-- ###########################################################################
-- ## 08_conta.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 08: a conta vira perfil
--
-- ── O DEFEITO QUE ISTO CONSERTA ────────────────────────────────────────────
-- O cadastro chamava `/auth/v1/signup`, que cria a linha em `auth.users`, e
-- em seguida `criar_salao()`. Só que `criar_salao()` começa assim:
--
--     if not exists (select 1 from public.perfis where id = v_perfil) then
--       raise exception 'Complete seu cadastro antes de criar o restaurante.';
--
-- E nada, em lugar nenhum, criava essa linha. Quem se cadastrasse no Supabase
-- de verdade levaria essa frase na cara, com a conta metade criada: existe em
-- `auth.users`, não existe em `perfis`, e não dá para tentar de novo porque o
-- e-mail já está tomado.
--
-- A suíte não pegou porque a bancada de teste inseria em `perfis` no próprio
-- signup, imitando um gatilho que não existia. Terceira vez que a bancada foi
-- mais generosa que a realidade e aprovou código quebrado. Ela também foi
-- corrigida: agora depende deste gatilho, como a produção.
--
-- ── POR QUE UM GATILHO, E NÃO UM INSERT NA TELA ────────────────────────────
-- Porque o navegador não é confiável para completar uma sequência. Entre
-- criar a conta e criar o perfil cabe uma queda de rede, uma aba fechada, um
-- 3G que morre no elevador. O que sobra é o pior estado possível: conta que
-- existe e não serve para nada, com o e-mail preso.
--
-- Aqui as duas coisas nascem na MESMA transação do Supabase. Ou as duas
-- existem, ou nenhuma existe.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) Telefone no formato que o banco guarda
--
-- A tela manda o que a pessoa digitou. `(51) 99887-6655`, `51998876655` e
-- `+55 51 99887-6655` são a mesma pessoa, e precisam virar a mesma linha —
-- senão o reencontro pelo telefone, que é como a recepção acha a ficha antiga
-- de alguém, simplesmente não acontece.
-- ---------------------------------------------------------------------------
create or replace function public.para_e164(p_tel text)
returns text language plpgsql immutable set search_path = public as $$
declare v_so text;
begin
  v_so := regexp_replace(coalesce(p_tel, ''), '[^0-9]', '', 'g');
  if v_so = '' then return null; end if;

  -- 10 dígitos = fixo com DDD, 11 = celular. Brasileiro digita sem o país, e
  -- exigir que ele lembre do +55 é exigir que ele erre.
  if length(v_so) in (10, 11) then v_so := '55' || v_so; end if;

  -- Fora disso, ou já veio com país ou está errado. O `check` da coluna dá a
  -- palavra final; aqui só se recusa o que nem chega perto.
  if length(v_so) < 8 or length(v_so) > 15 then return null; end if;
  if left(v_so, 1) = '0' then return null; end if;

  return '+' || v_so;
end $$;

-- ---------------------------------------------------------------------------
-- 2) O gatilho
--
-- Roda depois de a conta nascer, dentro da transação do Supabase Auth.
-- ---------------------------------------------------------------------------
create or replace function public.perfil_ao_criar_conta()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_meta jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_nome text;
  v_tel  text;
  v_nasc date;
begin
  -- Nome: vem do cadastro. Conta criada pelo painel do Supabase não tem
  -- metadado nenhum, e aí o começo do e-mail serve — é melhor que barrar a
  -- criação por causa de um rótulo.
  v_nome := nullif(btrim(coalesce(v_meta->>'nome', v_meta->>'full_name', '')), '');
  if v_nome is null or length(v_nome) < 2 then
    v_nome := split_part(coalesce(new.email, 'pessoa'), '@', 1);
  end if;
  if length(v_nome) < 2 then v_nome := 'Pessoa'; end if;

  v_tel := public.para_e164(coalesce(v_meta->>'telefone', v_meta->>'phone', new.phone));

  -- Telefone já usado por outra pessoa? Fica nulo, e a conta nasce mesmo
  -- assim. Perder o telefone é um aborrecimento — dá para completar depois
  -- em Meu restaurante. Barrar o cadastro por causa dele é perder o cliente na
  -- porta, e por um motivo que ele não entenderia.
  if v_tel is not null
     and exists (select 1 from public.perfis where telefone = v_tel) then
    v_tel := null;
  end if;

  /* O aniversário, quando veio no cadastro (o "Criar conta" do link pede).
     Data torta ou impossível vira nula: este gatilho não pode ser o motivo
     de um cadastro falhar. */
  begin
    if coalesce(v_meta->>'nascimento', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      v_nasc := (v_meta->>'nascimento')::date;
      if v_nasc > current_date or v_nasc < date '1900-01-01' then v_nasc := null; end if;
    end if;
  exception when others then v_nasc := null;
  end;

  insert into public.perfis (id, nome, telefone, email, nascimento)
       values (new.id, v_nome, v_tel, new.email, v_nasc)
  -- `do nothing` porque este gatilho não pode ser o motivo de um cadastro
  -- falhar. Se a linha já existe, ela já existe.
  on conflict (id) do nothing;

  return new;
end $$;

drop trigger if exists tg_perfil_ao_criar_conta on auth.users;
create trigger tg_perfil_ao_criar_conta
  after insert on auth.users
  for each row execute function public.perfil_ao_criar_conta();

-- ---------------------------------------------------------------------------
-- 3) `telefone` deixa de ser obrigatório
--
-- Era `not null`, e isso partia de uma premissa que só vale num caminho: o de
-- quem se cadastra pela tela, que pede o WhatsApp. Não vale para conta criada
-- no painel do Supabase, não vale para login com Google no dia em que existir,
-- e não vale para quem apenas ainda não informou.
--
-- O índice único continua: dois perfis não podem dividir o mesmo número. No
-- Postgres, nulos não colidem entre si — então "sem telefone" pode acontecer
-- muitas vezes, e "com este telefone" só uma.
-- ---------------------------------------------------------------------------
alter table public.perfis alter column telefone drop not null;

-- ---------------------------------------------------------------------------
-- 4) As contas que já existem sem perfil
--
-- Quem se cadastrou antes deste arquivo ficou com a conta metade criada. Isto
-- conserta essas, e é seguro rodar quantas vezes quiser.
-- ---------------------------------------------------------------------------
insert into public.perfis (id, nome, telefone, email)
select u.id,
       coalesce(
         nullif(btrim(coalesce(u.raw_user_meta_data->>'nome',
                               u.raw_user_meta_data->>'full_name', '')), ''),
         split_part(coalesce(u.email, 'pessoa'), '@', 1)),
       -- Mesmo cuidado do gatilho: telefone repetido vira nulo em vez de
       -- derrubar o conserto inteiro por causa de uma linha.
       (select public.para_e164(u.raw_user_meta_data->>'telefone')
         where not exists (
           select 1 from public.perfis p2
            where p2.telefone = public.para_e164(u.raw_user_meta_data->>'telefone'))),
       u.email
  from auth.users u
 where not exists (select 1 from public.perfis p where p.id = u.id)
on conflict (id) do nothing;

grant execute on function public.para_e164(text) to anon, authenticated;

-- ###########################################################################
-- ## 09_cliente.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 09: a cliente mexe no que é dela
--
-- ── O PROBLEMA ─────────────────────────────────────────────────────────────
-- Marcar não pede identificação, e está certo: atrito na primeira vez custa
-- cliente, e o estrago de uma marcação falsa é pequeno. Mas VER, CANCELAR e
-- REMARCAR mexem em dado de alguém. Sem prova de identidade, bastaria saber o
-- telefone da vizinha para cancelar o corte dela.
--
-- A prova óbvia seria um código por SMS. Ela custa um provedor de SMS, uma
-- Edge Function e um contrato — e sem nada disso a tela ficava mostrando um
-- código simulado, que é pior que não ter: parece verificação e não é.
--
-- ── A PROVA QUE NÃO PRECISA DE SMS ─────────────────────────────────────────
-- Quando alguém marca, o banco devolve um SEGREDO daquela marcação. Quem tem
-- o segredo é quem marcou — ninguém mais o viu passar. O navegador guarda, e
-- é com ele que a pessoa vê, cancela ou remarca.
--
-- É o mesmo desenho do "gerenciar sua reserva" de companhia aérea e hotel, e
-- ele tem três propriedades que importam aqui:
--
--   · não dá para adivinhar: uuid v4 tem 122 bits de acaso;
--   · não dá para enumerar: saber o telefone, o nome ou o id do restaurante não
--     ajuda em nada;
--   · funciona no WhatsApp: o mesmo link vai na mensagem de confirmação, e
--     aí a pessoa gerencia do celular dela mesmo depois de limpar o
--     navegador.
--
-- O que ele NÃO faz: não junta as marcações de vários aparelhos. Quem marcou
-- no computador do trabalho e quer cancelar do celular precisa do link. É uma
-- limitação honesta — e o dia em que houver SMS, ela cai.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O segredo
--
-- Coluna nova nas duas tabelas em que a cliente mexe. `default` cobre as
-- linhas que já existem e as que entrarem por outro caminho — inclusive as
-- que a recepção criar pelo painel, que assim também podem ser gerenciadas
-- pela cliente se o restaurante mandar o link.
-- ---------------------------------------------------------------------------
alter table public.agendamentos
  add column if not exists gerenciar_token uuid not null default gen_random_uuid();

alter table public.lista_espera
  add column if not exists gerenciar_token uuid not null default gen_random_uuid();

-- Sem índice, cancelar vira varredura na tabela inteira de agendamentos da
-- plataforma. Único porque o segredo é a chave: dois iguais seriam duas
-- pessoas mexendo na mesma marcação.
create unique index if not exists ix_agend_token on public.agendamentos (gerenciar_token);
create unique index if not exists ix_espera_token on public.lista_espera (gerenciar_token);

-- ---------------------------------------------------------------------------
-- 1b) O CPF da cliente
--
-- `clientes` já tinha nome, telefone, e-mail e nascimento. O CPF entra ao lado
-- deles, como coluna de verdade e não dentro do `ficha` jsonb: ele identifica
-- pessoa, e o `ficha` é para o que é livre por natureza — fórmula de cor,
-- preferência, alerta.
--
-- ⚠ SEM `check`, E SEM ÍNDICE ÚNICO. Os dois seriam defensáveis no papel e
-- caros aqui:
--
--   · um `check` de onze dígitos derruba a gravação INTEIRA da tela quando
--     um CPF malformado escapa por qualquer caminho — e este projeto já
--     pagou esse preço uma vez, com um campo opcional em branco derrubando o
--     cadastro todo. Quem garante o formato é a normalização nos dois pontos
--     de escrita: aqui no `agendar()` e no painel;
--
--   · um índice único por restaurante recusaria a marcação quando duas fichas
--     acabassem com o mesmo CPF — e a recusa cairia sobre a CLIENTE, no
--     meio de marcar, por causa de uma duplicidade de cadastro que é do
--     restaurante resolver. Ficha repetida é problema de cadastro, não motivo para
--     alguém não conseguir marcar um corte.
-- ---------------------------------------------------------------------------
alter table public.clientes add column if not exists cpf text;

-- ---------------------------------------------------------------------------
-- 1d) Como a cliente vai pagar
--
-- Ela escolhe no link, na hora de confirmar — Pix, dinheiro, débito ou
-- crédito —, e o restaurante vê na agenda antes de ela chegar. É a INTENÇÃO, e
-- não o pagamento: quem registra o dinheiro continua sendo a comanda
-- (`pagamentos`), que já nasce com esta forma escolhida no painel.
--
-- Os mesmos quatro nomes de `Funcionamento.PAGAMENTOS` (funcionamento.js),
-- que é a lista que o restaurante marca em "Formas de pagamento". O `check` vale
-- para o painel também; o `agendar()` normaliza antes, e forma estranha vira
-- nula em vez de derrubar a marcação.
-- ---------------------------------------------------------------------------
alter table public.agendamentos add column if not exists forma_pagamento text;
alter table public.agendamentos drop constraint if exists agend_forma_pagamento;
alter table public.agendamentos add constraint agend_forma_pagamento
  check (forma_pagamento is null or forma_pagamento in ('pix', 'dinheiro', 'debito', 'credito'));

/* ── A FORMA MUDOU: AS MENSAGENS QUE NÃO SAÍRAM ACOMPANHAM ─────────────────
   A recepção anota "vai pagar no Pix" depois de marcado: o lembrete que ainda
   não saiu tem de dizer Pix (com os modelos de pagamento ligados — ver
   `mensagens_com_pagamento()` no 21). Mora AQUI, junto da coluna, e não no
   21: no pacote de atualização (98_modulos) este arquivo vem por último, e um
   gatilho "on update of forma_pagamento" criado antes dele não acharia a
   coluna. As funções de mensagem que ele chama são do 21 e só são procuradas
   quando ele dispara. Desligados os modelos de pagamento, refazer não muda
   nada — o texto e as variáveis são os mesmos. */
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

-- ---------------------------------------------------------------------------
-- 1e) O sinal por Pix, para garantir o horário
--
-- "Como fazer para colocar sinal?" — o caminho do Pix com a confirmação do
-- restaurante: quem marca pelo link paga uma parte para a chave Pix do próprio
-- restaurante, manda o comprovante pelo WhatsApp, e o dono confirma. O dinheiro vai
-- direto para o restaurante; o PediHub não toca nele.
--
-- Mora em `cfg.pagamentos.sinal`, junto da chave Pix (funcionamento.js):
--     { tipo: 'pct' | 'fixo', valor: 10, prazoMin: 60, titular, regra }
--     { tipo: 'servicos', servicos: { "<id do serviço>": 30, ... }, prazoMin, ... }
--
-- As colunas `sinal_exigido` e `sinal_pago` existem desde o 01_schema,
-- vazias, esperando por isto. Falta só o prazo.
--
--   · o VALOR sai daqui, do banco, e nunca do navegador: percentual do que a
--     cliente vai pagar (já com pacote e cupom), ou o fixo — que nunca passa
--     do valor do atendimento;
--   · sem Pix marcado, sem chave, ou atendimento de R$ 0 (pacote): não há
--     sinal — não dá para pedir um Pix sem ter para onde mandar;
--   · com sinal, o horário entra PENDENTE e reservado, até o prazo;
--   · o dono confirma = o sinal chegou (`tg_sinal_confirmado`);
--   · passou o prazo sem confirmar, o horário é liberado
--     (`liberar_sinais_vencidos`, de carona no agendador).
-- Só o link pede sinal: o que a recepção marca não passa por `agendar()`.
-- ---------------------------------------------------------------------------
alter table public.agendamentos add column if not exists sinal_ate timestamptz;

/* ⚠ A ASSINATURA MUDOU (entrou o "por serviço"): a de dois argumentos cai,
   senão ficariam duas vivas. Quem chama com dois continua chamando — os três
   novos têm padrão. */
drop function if exists public.sinal_do_salao(uuid, numeric);
/* Três jeitos, escolhidos em Meu negócio:
     · pct      uma porcentagem do que ela paga;
     · fixo     um valor, nunca maior que o do atendimento;
     · servicos a porcentagem de CADA serviço ("quero sinal só na mecha, 30%,
                e no corte não") — a parte de cada um sobre o preço dele no
                horário, na proporção do que ela paga de fato (cupom e pacote
                entram). Serviço sem porcentagem não pede sinal. */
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

-- O prazo para pagar: de 10 minutos a 24 horas; sem ajuste, 1 hora.
create or replace function public.sinal_prazo(p_salao uuid)
returns interval language sql stable security definer set search_path = public as $$
  select make_interval(mins => coalesce((
    select greatest(10, least(1440, (s.cfg->'pagamentos'->'sinal'->>'prazoMin')::int))
      from public.saloes s
     where s.id = p_salao
       and coalesce(s.cfg->'pagamentos'->'sinal'->>'prazoMin', '') ~ '^[0-9]{1,5}$'), 60))
$$;

/* O DONO CONFIRMAR É O SINAL TER CHEGADO. Ele só toca em Confirmar depois de
   ver o comprovante — então o "pago" anda junto com o status, por qualquer
   caminho que confirme (a lista "A confirmar", a ficha do horário). */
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

/* O prazo venceu e o sinal não chegou: o horário volta a ficar livre. Chamada
   pelo `gerar_resumos()` (21), que o agendador roda a cada 15 segundos.
   Cancelar, e não apagar: a cliente vê em "Meus horários" por quê, e o
   cancelamento dispara o que já dispara (a fila de mensagens sai, o cupom
   volta). Devolve quantos liberou. */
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

-- ---------------------------------------------------------------------------
-- 1c) A cliente que precisa de confirmação
--
-- O restaurante que confirma sozinho às vezes tem UMA cliente que ele quer olhar
-- antes: a que falta, a que desmarca em cima da hora, a que ele prefere não
-- atender. Na ficha dela o dono marca `exige_confirmacao`, e o horário que
-- ela marca pelo link nasce PENDENTE — esperando o "sim" do restaurante — mesmo
-- com a confirmação automática ligada para todo o resto.
--
-- ⚠ QUEM DECIDE É O agendar(), AQUI NO BANCO. A tela do link não sabe da
-- marca e não tem como saber: a função é security definer e não é liberada
-- para ninguém (nem anon, nem authenticated) — senão qualquer um descobriria,
-- digitando um telefone, se aquele número está marcado no restaurante.
--
-- ⚠ E VALE PELO TELEFONE TAMBÉM, não só pela ficha encontrada. A ficha é
-- reencontrada por telefone E primeiro nome; quem trocasse o nome ("Bia" em
-- vez de "Beatriz") cairia numa ficha nova, sem a marca, e escaparia. Por
-- isso qualquer ficha do restaurante com o mesmo WhatsApp e a marca basta.
-- ---------------------------------------------------------------------------
alter table public.clientes
  add column if not exists exige_confirmacao boolean not null default false;

-- plpgsql, e não sql: o `telefone_nacional()` nasce mais abaixo neste mesmo
-- arquivo, e uma função `language sql` é conferida na hora de criar.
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

-- ---------------------------------------------------------------------------
-- 2) agendar() passa a devolver o segredo, e a receber a ficha
--
-- Mudar o que uma função devolve exige derrubá-la antes: `create or replace`
-- recusa alterar o tipo de retorno.
--
-- ⚠ E O DROP TAMBÉM É O QUE IMPEDE DUAS `agendar()` VIVAS AO MESMO TEMPO.
--
-- No Postgres, acrescentar parâmetro — mesmo com `default` — não altera a
-- função: cria uma SOBRECARGA. Sem os drops, o banco acumularia uma
-- `agendar()` por versão — a de sete argumentos do 05_agenda.sql, a de nove
-- de quando entrou o cadastro, a de dez de agora — todas liberadas para o
-- anon ao mesmo tempo, e qual delas o PostgREST escolhe depende dos nomes
-- que o navegador mandar. Uma página velha em cache continuaria marcando
-- pela antiga, que ignora o cadastro inteiro — e o que a cliente preencheu
-- sumiria sem erro nenhum, que é o pior jeito de sumir.
--
-- Por isso os drops são CUMULATIVOS: cada assinatura que já existiu continua
-- listada aqui para sempre. Tirar uma da lista, um dia, é deixar viva a
-- sobrecarga que ela derrubava — num banco que já estava instalado.
-- ---------------------------------------------------------------------------
-- A de sete (do 05_agenda.sql), a de nove, a de dez, a de onze e a de doze
-- (versões anteriores deste arquivo; a de onze trouxe o cupom do
-- 34_cupons.sql, a de doze o `p_acompanhante`, e a de treze, de agora, a
-- forma de pagamento). Todas caem, sempre, para nunca sobrar sobrecarga viva.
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
  /* O segundo horário de "eu e mais alguém": é de quem veio COM ela. O pacote
     é dela, e não cobre a acompanhante — esse horário sai pelo preço normal,
     e a sessão do pacote não é gasta. */
  p_acompanhante  boolean default false,
  -- Como ela vai pagar (1d): 'pix', 'dinheiro', 'debito' ou 'credito'.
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
  /* ⚠ COM O HORÁRIO, e não sem. A soma vira `valor_previsto`, que é o
     número que a cliente vê antes de confirmar — e com regra de preço o mesmo
     serviço custa diferente na terça de manhã e no sábado à tarde. A versão
     sem data existia quando preço era uma coluna só; hoje ela responderia a
     pergunta errada, com a cara de estar certa. */
  v_valor   := public.preco_dos_servicos(p_profissional, p_servicos, p_inicio);
  v_fim     := p_inicio + make_interval(mins => v_duracao);

  v_perfil := auth.uid();

  -- Uma função só para as três chamadas — ver `ficha_do_cliente()` no
  -- 05_agenda.sql. Aqui estava a terceira cópia da busca só-por-telefone,
  -- e era ESTA a que rodava: o 09 substitui o agendar() do 05.
  v_cliente := public.ficha_do_cliente(v_salao, v_nome, v_tel);

  /* ══════════════════════════════════════════════════════════════════════
     O CADASTRO QUE A CLIENTE PREENCHEU

     O link pede e-mail e aniversário antes de confirmar. Eles chegam aqui e
     pousam na ficha — que é o único lugar onde servem para alguma coisa: o
     restaurante abre a ficha e vê, e o aniversário do mês sai de `nascimento`.

     ⚠ `is null` NAS DUAS PONTAS, E ESSA É A REGRA INTEIRA.

     Só preenche o que está VAZIO. Nunca corrige, nunca apaga:

       · a recepção pode ter arrumado um e-mail digitado errado, e o
         preenchimento automático do navegador da cliente mandaria o errado
         de volta na marcação seguinte — a correção do restaurante duraria até o
         próximo corte;

       · campo em branco no formulário não pode zerar o que já estava lá.
         `coalesce` sozinho não bastaria: `nullif(btrim(...), '')` é o que
         transforma "  " em null antes de a conta começar.

     Quem manda na ficha é o restaurante. A cliente só preenche o que falta.
     ══════════════════════════════════════════════════════════════════════ */
  /* ⚠ O CPF É NORMALIZADO AQUI, E CPF TORTO É IGNORADO EM SILÊNCIO.

     Guardado só se sobrarem exatamente onze dígitos. Não há `check` na
     coluna de propósito (o motivo está lá em cima, na seção 1b), então esta
     linha é o que garante que o que entra na coluna tem forma de CPF.

     E o que não tem é DESCARTADO, nunca recusado: o campo é opcional, a tela
     já avisou quem digitou errado, e derrubar a marcação inteira por causa
     dele seria cobrar da cliente o preço de um campo que ela nem precisava
     preencher. Marcar o corte é o que importa; o CPF é acessório. */
  update public.clientes c
     set email      = coalesce(c.email, nullif(btrim(coalesce(p_email, '')), '')),
         nascimento = coalesce(c.nascimento, p_nascimento),
         cpf        = coalesce(c.cpf,
                        case when public.so_digitos(p_cpf) ~ '^[0-9]{11}$'
                             then public.so_digitos(p_cpf) end)
   where c.id = v_cliente
     and (c.email is null or c.nascimento is null or c.cpf is null);

  /* QUEM DE FATO VEM, quando o nome informado não é o da ficha.

     A ficha é reencontrada pelo telefone, e sem SMS não há prova de que o
     número seja de quem digitou. Se alguém marca com o número da mãe, o
     horário cai na ficha da mãe — e o restaurante liga para a mãe perguntando de
     um horário que ela não marcou.

     Não dá para impedir sem verificar o número de verdade. Dá para o restaurante
     saber: o nome informado fica registrado em `atendido_nome`, que o painel
     mostra como "Quem vem". Melhor um nome a mais na tela do que um telefone
     errado em silêncio. */
  if nullif(btrim(coalesce(p_atendido_nome, '')), '') is null then
    select case when not public.mesmo_primeiro_nome(c.nome, v_nome)
                  then v_nome end
      into v_quem
      from public.clientes c where c.id = v_cliente;
  else
    v_quem := btrim(p_atendido_nome);
  end if;

  /* ══════════════════════════════════════════════════════════════════════
     O PACOTE, E A ÚNICA LINHA QUE SEPARA DESCONTO DE ROMBO

     Se a cliente tem pacote cobrindo estes serviços, neste dia, com sessão
     sobrando, o atendimento sai por R$ 0,00 — ela já pagou.

     ⚠ `c.perfil_id = v_perfil and v_perfil is not null` NÃO É REDUNDANTE.

     A ficha é reencontrada PELO TELEFONE quando não há login, e o
     `ficha_do_cliente()` diz, no 05_agenda.sql, que sem SMS não existe prova
     de que o número seja de quem digitou. Sem esta condição, qualquer pessoa
     que soubesse o telefone da Maria marcaria de graça no lugar dela — e o
     restaurante só descobriria na hora de fechar a conta, com a cliente na cadeira.

     Com login, `auth.uid()` é prova: senha é algo que só ela sabe.

     E o preço sai DAQUI, nunca do navegador. Quem chamar `agendar()` por fora
     com o mesmo horário leva o preço cheio, porque quem decide é esta linha.
     ══════════════════════════════════════════════════════════════════════ */
  /* ⚠ E O PACOTE É DELA, NÃO DE QUEM VEIO JUNTO. No "eu e mais alguém" o
     segundo horário chega com `p_acompanhante`: sem esta condição, os dois
     horários saíam por R$ 0,00 e gastavam DUAS sessões do pacote dela — a
     acompanhante era atendida de graça. Decisão do dono do produto: a
     acompanhante paga à parte.

     ⚠ E "PARA OUTRA PESSOA" TAMBÉM NÃO. A cliente logada marcava para a mãe,
     o filho, quem fosse (`p_atendido_nome` preenchido), e o horário saía por
     R$ 0,00 gastando a sessão do pacote DELA — a mãe era atendida de graça.
     "Somente para mim tem que funcionar": o pacote cobre quando quem vem é a
     dona da conta. Para outra pessoa, preço normal, e a sessão fica. */
  if v_perfil is not null and not coalesce(p_acompanhante, false)
     and nullif(btrim(coalesce(p_atendido_nome, '')), '') is null and exists (
       select 1 from public.clientes c
        where c.id = v_cliente and c.perfil_id = v_perfil)
  then
    v_pacote := public.pacote_que_cobre(v_cliente, p_servicos, p_inicio);
    if v_pacote is not null then v_valor := 0; end if;

    /* ── O DIA FORA DO PACOTE ─────────────────────────────────────────────
       Só chega aqui quem NÃO foi coberta — se o pacote cobriu, o dia estava
       certo por definição, e perguntar de novo seria perguntar duas vezes a
       mesma coisa com respostas que podem divergir.

       A recusa é do LINK, e só do link. O painel grava na tabela direto e não
       passa por aqui: a recepção marca a quinta-feira da Maria cobrando, que é
       exatamente a saída que o texto da recusa oferece a ela.

       ⚠ E ela mora AQUI DENTRO, no mesmo `if` do desconto, não no
       `porque_nao_agenda()`. Aquela função responde sobre o DIA e o
       PROFISSIONAL — ela não sabe quem está do outro lado, e o 19_teto_online
       já explica por quê. Um bloqueio de pacote colocado lá fecharia a
       quinta-feira para o restaurante inteiro por causa do pacote de uma pessoa. */
    if v_pacote is null then
      v_motivo := public.pacote_fora_do_dia(v_cliente, p_servicos, p_inicio);
      if v_motivo is not null then
        raise exception '%', v_motivo using errcode = 'check_violation';
      end if;
    end if;
  end if;

  /* ── O CUPOM (34_cupons.sql) ───────────────────────────────────────────────
     A conta é refeita AQUI, na hora de marcar, com o cupom travado: a prévia
     que a tela mostrou não vale nada para o banco. Cupom que não vale derruba
     a marcação com o motivo escrito — a tela devolve a cliente para tirá-lo
     ou trocá-lo, em vez de ela descobrir o preço cheio no balcão.

     Horário que o pacote já cobre sai por zero: o cupom não tem o que
     descontar, e é ignorado (sem gastar um uso). */
  if nullif(btrim(coalesce(p_cupom, '')), '') is not null and v_pacote is null then
    v_cupom := public.cupom_calcular(v_salao, p_cupom, 'agendamento', p_servicos,
                                     p_profissional, p_inicio, null, v_tel, v_cliente, true);
    if v_cupom->>'motivo' is not null then
      raise exception 'Cupom: %', v_cupom->>'motivo' using errcode = 'check_violation';
    end if;
    v_desconto := least((v_cupom->>'desconto')::numeric, v_valor);
    v_valor    := v_valor - v_desconto;
  end if;

  /* O SINAL (1e): sobre o que ela vai pagar de fato, já com pacote e cupom.
     Com sinal, o horário entra pendente, mesmo no restaurante que confirma sozinho:
     quem confirma é o dono, quando o comprovante chega. */
  v_sinal := public.sinal_do_salao(v_salao, v_valor, p_servicos, p_profissional, p_inicio);

  /* ⚠ SÓ O QUE ELA MESMA MARCOU PELO LINK (`origem = 'online'`). O freio é
     contra spam no formulário aberto; o que o RESTAURANTE marcou para ela não é
     spam. Contando tudo, a cliente do pacote com agenda fixa (43: as quatro
     terças já marcadas pela recepção) nunca mais marcava nada pelo link —
     "Você já tem 3 horários marcados aqui", visto pelo dono no teste. */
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

  /* ⚠ O STATUS SAI DA CONFIGURAÇÃO DO RESTAURANTE, e não escrito à mão.

     Aqui estava `'confirmado'` fixo, e o `'pendente'` era uma porta que o
     schema tinha desde o começo e ninguém abria: `ha_choque`, a cota e o
     `porque_nao_agenda` já contavam pendente, mas nada criava um.

     O restaurante que confirma à mão recebe pendente — e a cadeira fica reservada
     enquanto ele decide, porque `ha_choque()` conta pendente. Se não contasse,
     duas pessoas marcariam o mesmo horário durante a espera, e uma delas
     ouviria "não" depois de já ter combinado o dia.

     Quem NÃO configurou nada continua recebendo confirmado, como sempre —
     `confirma_automatico()` no 29 tem o padrão do lado de quem já usa.

     E a cliente marcada na ficha (1c, lá em cima) recebe pendente mesmo no
     restaurante que confirma sozinho. */
  begin
    /* A forma de pagamento: só uma das quatro, e só uma que o restaurante aceita
       (quando ele marcou quais aceita). Fora disso fica nula — a marcação
       não cai por causa da preferência de pagamento. Atendimento que sai por
       R$ 0 (pacote) não tem o que pagar. */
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
       -- Nunca depois do próprio horário: marcado para daqui a 20 minutos,
       -- o prazo é de 20 minutos.
       case when v_sinal > 0 then least(now() + public.sinal_prazo(v_salao), p_inicio) end)
    returning agendamentos.id, agendamentos.gerenciar_token into v_agend, v_token;
  exception
    when exclusion_violation then
      raise exception 'Alguém acabou de marcar esse horário. Escolha outro, por favor.'
        using errcode = 'check_violation';
  end;

  /* ⚠ O PREÇO NÃO É MAIS ESCOLHIDO AQUI.
     Era `coalesce(sp.preco, sv.preco)` — dois degraus de uma escada que agora
     tem três, e que o 33 mantém num lugar só. Quem escreve o preço da linha é
     o gatilho `tg_preco_agend_servico`, no insert logo abaixo; o número que
     sai daqui é ignorado por ele.

     Deixo a coluna no `select` assim mesmo, porque o `insert` precisa de algo
     na posição — e deixo o `preco_do_servico()`, e não o zero, para que uma
     leitura desta consulta fora do gatilho continue dizendo a verdade. */
  for s in
    select sv.id, coalesce(sp.duracao_min, sv.duracao_min) + sv.intervalo_min as dur,
           /* ⚠ NULO DE PROPÓSITO: é assim que o link diz "decide você".
              O gatilho `tg_preco_agend_servico` preenche com a escada. Mandar
              o número daqui funcionaria igual hoje e criaria um segundo lugar
              que decide preço — que é exatamente o que este módulo acabou. */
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

  -- O uso do cupom, preso a este agendamento: desmarcou, devolve o uso.
  if v_desconto > 0 then
    insert into public.cupom_usos (cupom_id, salao_id, origem, agendamento_id, telefone, desconto)
         values ((v_cupom->>'cupom_id')::uuid, v_salao, 'agendamento', v_agend,
                 nullif(public.telefone_nacional(v_tel), ''), v_desconto);
  end if;

  return query select v_agend, p_inicio, v_fim, v_valor, v_token;
end $$;

-- ---------------------------------------------------------------------------
-- 3) Ver o que é meu
--
-- Recebe a lista de segredos que o navegador guardou e devolve as marcações
-- correspondentes, já com o nome do serviço e de quem atende — a cliente não
-- alcança `servicos` nem `profissionais` diretamente, e não precisa.
--
-- Segredo que não existe simplesmente não devolve linha. Sem mensagem de erro
-- diferente: "este código não existe" versus "existe mas não é seu" seria um
-- oráculo para quem quisesse tentar.
-- ---------------------------------------------------------------------------
create or replace function public.meus_agendamentos(p_tokens uuid[])
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x->>'inicio'), '[]'::jsonb) from (
    select jsonb_build_object(
      'token',     a.gerenciar_token,
      'inicio',    a.inicio,
      'fim',       a.fim,
      'status',    a.status,
      /* O horário que a cliente TROCOU por outro sai como "Remarcado", e não
         "Cancelado" — ela não desistiu, mudou de horário. O motivo vem do
         `remarcar_agendamento()` (34_cupons). */
      'remarcado', a.status = 'cancelado' and coalesce(a.cancelado_motivo, '') like 'remarcado%',
      'atendido',  a.atendido_nome,
      'valor',     a.valor_previsto,
      /* O desconto do cupom (34_cupons.sql), para a remarcação mostrar que
         ele vai junto. Lido por `to_jsonb` porque este arquivo vem antes do
         34: função SQL valida as colunas na hora de criar, e `a.desconto`
         aqui derrubaria a instalação de quem ainda não tem a coluna. */
      'desconto',  coalesce((to_jsonb(a)->>'desconto')::numeric, 0),
      -- Como ela disse que ia pagar (1d), para "Meus horários" e a remarcação.
      'forma_pagamento', a.forma_pagamento,
      /* O sinal (1e): quanto, até quando, e para onde mandar. A chave, quem
         recebe e a regra são as que o restaurante mostra no link de todo jeito;
         o valor é o que ESTE banco calculou para ESTE horário. */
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
      /* Os IDS, além dos nomes. Nome serve para ler; para REMARCAR a tela
         precisa recompor a escolha, e escolha se faz com id. Sem isto a
         remarcação só existia no modo de demonstração — a nuvem mostrava o
         botão em lugar nenhum, e quem quisesse trocar de horário tinha que
         cancelar primeiro, ficando sem nada enquanto procurava outro.

         Não é dado novo exposto: quem tem o token deste agendamento já é
         dono dele, e os dois ids são justamente o que ele acabou de
         escolher. */
      'profissionalId', a.profissional_id,
      'servicoIds', coalesce((
        select jsonb_agg(asv.servico_id order by asv.ordem)
          from public.agendamento_servicos asv
         where asv.agendamento_id = a.id), '[]'::jsonb),
      -- A tela precisa saber se ainda dá tempo de mexer. A regra mora aqui
      -- para as duas pontas não discordarem: `cancelar_agendamento()` cobra
      -- o mesmo limite, e nada é oferecido para ser recusado depois.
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

-- ---------------------------------------------------------------------------
-- 4) Cancelar
--
-- As DUAS horas de antecedência não são burocracia: cadeira cancelada em cima
-- da hora não é revendida, e o prejuízo é do restaurante. Quem precisa cancelar
-- depois disso fala com a casa — e aí é uma conversa, não um botão.
-- ---------------------------------------------------------------------------
create or replace function public.cancelar_agendamento(p_token uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  a public.agendamentos%rowtype;
begin
  select * into a from public.agendamentos where gerenciar_token = p_token;

  -- Mesma frase para "não existe" e para "não é seu": qualquer diferença
  -- entre as duas responde perguntas para quem está tentando adivinhar.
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

-- ---------------------------------------------------------------------------
-- 5) A lista de espera
--
-- O dia cheio é onde o sistema comum perde o cliente: mostra "sem horário" e
-- a pessoa fecha a página. Aqui ela deixa o nome, e a cadeira que vagar tem
-- para quem ser oferecida.
--
-- Como `agendar()`, a duração sai dos SERVIÇOS e nunca do navegador: sem
-- isso, a fila encheria de pedidos de três horas que ninguém pediu.
-- ---------------------------------------------------------------------------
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

  -- Serviço tem que ser DESTE restaurante e estar aberto ao online, pela mesma
  -- razão de `agendar()`: sem conferir, dá para entrar na fila de um restaurante
  -- pedindo o serviço de outro, colando o id na chamada.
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

  /* ── ⚠ A JANELA PRECISA TER PELO MENOS UM DIA POSSÍVEL ─────────────────
     Sem isto, o mesmo link recusava marcar escova na segunda — com a frase
     certa — e aceitava a cliente na fila de domingo a quarta, janela em que a
     escova não é feita em dia nenhum. Ela recebia "pronto, a gente te avisa"
     e ficava esperando um telefonema que não podia acontecer.

     ⚠ E A CONFERÊNCIA VEM DEPOIS DAS DATAS, de propósito: com `p_ate` antes
     de `p_de`, "confira as datas" é a resposta útil; falar dos dias da semana
     de uma janela invertida seria responder outra pergunta.

     A frase é a mesma da recusa de marcar — ver `servico_fora_do_periodo()`
     no 31_dias_servico.sql. Dois textos para o mesmo motivo fazem a cliente
     achar que são dois problemas. */
  v_motivo := public.servico_fora_do_periodo(p_servicos, p_de, p_ate);
  if v_motivo is not null then
    raise exception '%', v_motivo using errcode = 'check_violation';
  end if;

  -- Mesma função das outras duas. Entrar na fila com um número diferente do
  -- que está na ficha dava o mesmo erro de chave duplicada do agendamento.
  v_cliente := public.ficha_do_cliente(p_salao, v_nome, v_tel);

  -- O mesmo freio de spam de `agendar()`, e pelo mesmo motivo: é um
  -- formulário aberto na internet.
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

-- ---------------------------------------------------------------------------
-- 6) Quem pode chamar
--
-- Tudo para `anon`: a cliente que abre o link não fez login, e é ela quem
-- precisa disso. O segredo é a credencial — as funções não confiam em nada
-- além dele, e nenhuma delas aceita "me dê a lista de fulano".
--
-- E `anon` continua SEM alcançar `agendamentos`, `clientes` e `lista_espera`
-- pelas tabelas. Todo o acesso passa por estas funções, que só respondem a
-- quem apresenta o segredo daquela linha.
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 7) A CONTA DA CLIENTE NO LINK
--
-- A cliente passa a poder criar conta (e-mail e senha) e entrar pelo próprio
-- link. Duas coisas precisam do banco para isso valer:
--
--   · ligar a ficha que o restaurante já tinha à conta dela — sem isto o pacote
--     vendido no balcão não aparece nem dá desconto, porque os dois exigem
--     `clientes.perfil_id = auth.uid()`;
--   · "Meus horários" em qualquer aparelho — hoje a lista sai dos segredos
--     que ESTE aparelho guardou; com conta, sai das fichas dela.
-- ---------------------------------------------------------------------------

/* ── ligar_minha_ficha(): a ficha do balcão encontra a conta ──────────────
   O MESMO critério do `ficha_do_cliente()` (05_agenda.sql), e de propósito:
   se entrar ligasse por uma regra e marcar por outra, a cliente veria o
   pacote num caminho e não no outro.

     1. já existe ficha DESTE restaurante ligada à conta → é ela;
     2. senão, a ficha com o telefone do perfil, ainda sem conta, e com o
        mesmo primeiro nome (`mesmo_primeiro_nome`) → liga.

   ⚠ NÃO CRIA FICHA. Entrar não é marcar: quem só entrou para olhar não vira
   cliente do restaurante na lista do dono. A ficha nasce na primeira marcação,
   como sempre.

   ⚠ E O LIMITE CONTINUA ESCRITO, porque continua valendo: e-mail e senha
   provam o e-mail, não o telefone. Sem código por WhatsApp/SMS, quem souber
   o telefone e o primeiro nome de uma cliente que ainda não tem conta pode
   ligar a ficha dela à própria conta. É o mesmo risco que o `agendar()` já
   aceita ao marcar, e o código por telefone é o que fecha os dois.

   ⚠ O TELEFONE É COMPARADO SEM O 55. A ficha guarda o que se digita no
   Brasil — DDD e número, "51987650001" (`so_digitos` no agendar() e no
   painel) — e o perfil guarda E.164, "+5551987650001" (08_conta.sql).
   Comparados como vieram, nunca batem: a ligação não aconteceria para
   ninguém, e o pacote continuaria invisível sem erro nenhum.

   Devolve o que a tela precisa para preencher o cadastro: os dados do
   perfil, e se a ficha foi achada. */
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

/* ── meus_agendamentos_da_conta(): os horários das fichas dela ────────────
   Os segredos das marcações de TODAS as fichas ligadas à conta, entregues
   à `meus_agendamentos()` — a mesma que responde pelos segredos do
   aparelho. Uma função só desenha a lista: o que muda é só de onde vêm os
   segredos, e as regras (o que aparece, o "podeMexer" das duas horas) ficam
   num lugar.

   Inclui o que a recepção marcou para ela no balcão: é dela do mesmo jeito,
   e cancelar continua sob a mesma regra das duas horas. */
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

-- Só para quem está logado: as duas leem `auth.uid()`, e sem ele não há o
-- que responder. ⚠ O `anon` vai escrito: no Supabase, função nova nasce com
-- execute para anon e authenticated (privilégio padrão do esquema), e um
-- `revoke ... from public` sozinho não tira o que foi dado ao anon por nome.
revoke all on function public.ligar_minha_ficha(uuid)       from public, anon;
revoke all on function public.meus_agendamentos_da_conta()  from public, anon;
grant execute on function public.ligar_minha_ficha(uuid)      to authenticated;
grant execute on function public.meus_agendamentos_da_conta() to authenticated;

-- ###########################################################################
-- ## 10_campanhas.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 10: Campanhas de WhatsApp
--
-- Mandar mensagem para a clientela é o pedido mais repetido de quem tem
-- restaurante, e é também o mais fácil de fazer errado de um jeito que custa o
-- número do dono. Este arquivo é a metade que mora no banco: as tabelas, o
-- isolamento por restaurante e a FILA.
--
-- A outra metade é a função de borda (supabase/functions/enviar-campanha),
-- que roda no servidor do Supabase e é a única que enxerga o token da Meta.
--
-- ── O QUE NÃO ESTÁ AQUI, E POR QUÊ ─────────────────────────────────────────
-- Nenhuma credencial. Nem token, nem id de número, nem segredo de webhook.
-- Eles vivem nas variáveis de ambiente da função de borda. O painel do dono é
-- HTML servido do GitHub Pages: tudo o que chega nele é público por
-- construção, e um token da Cloud API vazado manda mensagem em nome do restaurante
-- até alguém revogar.
--
-- ── A REGRA DA META QUE MUDA O DESENHO ─────────────────────────────────────
-- A Cloud API só entrega texto livre para quem falou com o número nas
-- últimas 24 horas. Fora dessa janela — que é o caso de toda campanha de
-- marketing — a mensagem PRECISA ser um template aprovado pela Meta, com os
-- valores entrando como parâmetros numerados.
--
-- Por isso a campanha guarda as duas formas: `template_nome` (o caminho que
-- funciona para marketing) e `corpo` (texto livre, que só sai para quem está
-- dentro da janela). Fingir que texto livre resolve marketing seria entregar
-- um módulo que falha justamente no dia da promoção.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) CONSENTIMENTO
--
-- Antes de qualquer tabela de campanha: o direito de não receber. Sem isto o
-- módulo nasce ilegal — LGPD, art. 18 — e, pior no dia a dia, queima o
-- número do restaurante em denúncia de spam.
--
-- `default true` é decisão consciente: quem já é cliente do restaurante e deu o
-- telefone no balcão tem relação com a casa. O que não pode é não haver saída
-- — e a saída existe, na ficha e pelo pedido da própria pessoa.
-- ---------------------------------------------------------------------------
alter table public.clientes
  add column if not exists aceita_marketing boolean not null default true;

alter table public.clientes
  add column if not exists marketing_saiu_em timestamptz;

-- ---------------------------------------------------------------------------
-- 2) A CAMPANHA
-- ---------------------------------------------------------------------------
create table if not exists public.campanhas (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  nome          text not null check (length(btrim(nome)) between 2 and 120),

  -- Para que serve. Separa marketing de transacional porque as duas coisas
  -- têm regras diferentes na Meta E na lei: lembrete de horário vai para quem
  -- pediu para não receber promoção, promoção não vai.
  tipo          text not null default 'promocao'
                check (tipo in ('promocao','lembrete','confirmacao','aniversario',
                                'ausente','retorno','aviso','personalizada')),

  -- Texto livre. Só chega em quem falou com o número nas últimas 24h.
  corpo         text,
  -- O caminho do marketing: template aprovado pela Meta.
  template_nome text,
  template_idioma text not null default 'pt_BR',

  status        text not null default 'rascunho'
                check (status in ('rascunho','agendada','processando','concluida',
                                  'cancelada','concluida_com_falhas')),

  -- Preparado para "enviar amanhã às 10:00" sem precisar de outra tabela.
  agendada_para timestamptz,

  -- Intervalo entre mensagens, em segundos. O disparo usa um valor sorteado
  -- na faixa: cadência de metrônomo é o padrão que denuncia robô.
  intervalo_min int not null default 5  check (intervalo_min between 3 and 300),
  intervalo_max int not null default 12 check (intervalo_max between 3 and 600),
  check (intervalo_max >= intervalo_min),

  iniciada_em   timestamptz,
  concluida_em  timestamptz,
  criada_por    uuid references public.perfis(id) on delete set null,
  criada_em     timestamptz not null default now(),

  -- Ou template, ou corpo. Campanha sem nenhum dos dois não tem o que mandar,
  -- e descobrir isso no meio do disparo é descobrir tarde.
  check (coalesce(nullif(btrim(template_nome), ''), nullif(btrim(corpo), '')) is not null)
);

create index if not exists ix_camp_salao on public.campanhas(salao_id, criada_em desc);
-- O índice que a fila varre. Parcial porque só interessa quem está rodando.
create index if not exists ix_camp_rodando on public.campanhas(status)
  where status = 'processando';

-- ---------------------------------------------------------------------------
-- 3) O DESTINATÁRIO
--
-- Uma linha por pessoa por campanha, com o estado dela. É esta tabela que
-- torna o envio idempotente: o worker não guarda nada em memória, e nada é
-- decidido no navegador.
--
-- `salao_id` está repetido aqui de propósito, apesar de já vir pela campanha.
-- É o que deixa a policy de RLS ser direta em vez de depender de subconsulta
-- — e policy simples é policy que se confere de olho.
-- ---------------------------------------------------------------------------
create table if not exists public.campanha_destinatarios (
  id            uuid primary key default gen_random_uuid(),
  campanha_id   uuid not null references public.campanhas(id) on delete cascade,
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  cliente_id    uuid not null references public.clientes(id) on delete cascade,

  -- O telefone é COPIADO no momento em que a campanha é montada. Se a ficha
  -- mudar de número depois, o histórico continua dizendo para onde foi.
  telefone      text not null,

  status        text not null default 'pendente'
                check (status in ('pendente','processando','enviado','falhou','cancelado')),
  tentativas    smallint not null default 0 check (tentativas >= 0),
  -- Espera antes da próxima tentativa. É o que impede a retentativa de virar
  -- laço apertado quando a API está fora do ar.
  proxima_em    timestamptz,
  tentado_em    timestamptz,
  enviado_em    timestamptz,
  erro_codigo   text,
  erro_msg      text,
  -- O id que a Meta devolve. Serve para casar o webhook de status depois.
  wam_id        text,
  criado_em     timestamptz not null default now(),

  -- ⚠ A TRAVA CONTRA MENSAGEM REPETIDA
  -- Refresh, timeout, retry, worker reiniciado, dois workers ao mesmo tempo:
  -- todos terminam tentando inserir a mesma pessoa na mesma campanha. Aqui o
  -- banco recusa, e nenhum caminho de código precisa lembrar de conferir.
  constraint ux_camp_dest unique (campanha_id, cliente_id)
);

create index if not exists ix_dest_camp on public.campanha_destinatarios(campanha_id, status);
-- O índice do worker: os pendentes prontos para sair, na ordem de entrada.
create index if not exists ix_dest_fila
  on public.campanha_destinatarios(campanha_id, criado_em)
  where status = 'pendente';

-- ---------------------------------------------------------------------------
-- 4) RLS — O RESTAURANTE A NÃO ENXERGA O RESTAURANTE B
--
-- Este é o requisito que não admite engano. As duas tabelas ligam RLS, e a
-- policy usa os mesmos auxiliares do resto do sistema: `e_gestor()` para
-- escrever, `e_equipe()` para ler.
--
-- Campanha é assunto de quem manda no restaurante — quem atende não precisa ver a
-- lista de telefone da casa inteira para trabalhar.
-- ---------------------------------------------------------------------------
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

-- O `anon` não tem nada a fazer aqui. Explícito porque o Supabase liga por
-- padrão "expose new tables", que dá ALL para anon em toda tabela nova — foi
-- assim que 20 tabelas deste projeto já nasceram abertas uma vez.
revoke all on public.campanhas              from anon;
revoke all on public.campanha_destinatarios from anon;
grant select, insert, update, delete on public.campanhas              to authenticated;
grant select, insert, update, delete on public.campanha_destinatarios to authenticated;

-- ---------------------------------------------------------------------------
-- 5) QUEM ENTRA NA CAMPANHA
--
-- Uma função só, porque a mesma pergunta é feita três vezes: para mostrar o
-- número no resumo, para montar a fila, e para o teste conferir. Três cópias
-- da regra é como o resumo passa a prometer 127 e a fila mandar 119.
--
-- `security definer` com `search_path` fixo, e a PRIMEIRA linha confere se
-- quem chamou manda neste restaurante. Sem essa linha, `security definer` seria uma
-- porta para ler a clientela alheia trocando o uuid na chamada — que é o
-- IDOR que o pedido manda procurar.
-- ---------------------------------------------------------------------------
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
     -- Sem telefone não há para onde mandar. Fica de fora antes de virar
     -- linha de fila, senão a campanha nasce com falha garantida.
     and public.so_digitos(c.telefone) is not null
     -- ⚠ O opt-out vale só para marketing. Lembrete e confirmação de horário
     -- são serviço, não propaganda: quem pediu para não receber promoção
     -- continua sendo avisado de que tem horário marcado.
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

-- ---------------------------------------------------------------------------
-- 6) MONTAR A FILA
--
-- Copia o público para `campanha_destinatarios` e deixa a campanha pronta.
-- `on conflict do nothing` mais a trava única: chamar duas vezes não duplica
-- ninguém, e é o que faz um refresh no meio do caminho ser inofensivo.
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 7) COMEÇAR E PARAR
-- ---------------------------------------------------------------------------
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
  -- A recusa mora aqui, no banco (22_cotas, 2c): sem tela de campanha, o
  -- caminho era o console — e console não passa por botão escondido.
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

/* Cancelar não interrompe quem já está no ar.
   Quem está em 'processando' foi entregue à Meta ou está a caminho: marcar
   como cancelado ali criaria um registro que diz "não mandei" para uma
   mensagem que a cliente recebeu. Os pendentes param; o resto o worker
   fecha. */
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

-- ---------------------------------------------------------------------------
-- 8) O PLACAR
--
-- Uma consulta só para a tela de progresso e a de detalhes. Sem ela, o painel
-- baixaria a lista inteira de destinatários para contar no navegador — que é
-- exatamente o que trava com mil clientes.
-- ---------------------------------------------------------------------------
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

-- ===========================================================================
-- 9) A FILA, DO LADO DO WORKER
--
-- ⚠ TUDO NESTA SEÇÃO É SÓ PARA `service_role`.
--
-- Estas funções contornam o RLS de propósito: o worker não é dono de restaurante
-- nenhum e precisa atender todos. É por isso que elas NÃO são concedidas a
-- `authenticated` nem a `anon` — quem as chama é a função de borda, com a
-- chave secreta que só existe no servidor.
--
-- Se alguma delas aparecer concedida a `authenticated`, é falha grave: dá
-- para varrer telefone de qualquer restaurante da plataforma.
-- ===========================================================================

/* Pega o próximo da fila e marca como 'processando' NA MESMA transação.

   `for update skip locked` é o que torna isto seguro com mais de um worker:
   quem chega depois pula a linha travada em vez de esperar por ela, e a
   mesma pessoa nunca é entregue duas vezes. Sem isso, dois workers — ou o
   mesmo worker reiniciado — mandariam a mesma mensagem duas vezes, que é o
   item 23 do pedido. */
create or replace function public.fila_proxima(p_lote int default 1)
returns table (
  destinatario_id uuid, campanha_id uuid, telefone text,
  nome text, salao text, corpo text, template_nome text, template_idioma text,
  tentativas smallint, intervalo_min int, intervalo_max int)
language plpgsql security definer set search_path = public as $$
begin
  /* ⚠ O DESTINATÁRIO QUE FICOU "PROCESSANDO" E NINGUÉM RESPONDEU.

     Se o worker cai entre tomar a linha e devolver o resultado, ela ficava
     'processando' para sempre — e a campanha inteira junto: o fechamento lá
     no `fila_resultado()` espera não sobrar nenhum 'pendente' nem
     'processando', então a campanha nunca chegava a "concluída". Achado pelo
     caça-bug, junto com o mesmo buraco na fila da agenda (22_cotas).

     Dez minutos depois de tomada, a linha vira 'falhou', sem voltar para a
     fila: a mensagem pode ter saído, e repetir é mandar duas vezes para quem
     nem pediu campanha. E as campanhas que ficaram sem nada na fila fecham
     aqui mesmo, com a mesma regra do `fila_resultado()`. */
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
       -- O plano libera campanha E ainda há franquia (22_cotas, 2c). Sem
       -- isto a campanha era a porta dos fundos do limite de mensagens.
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

/* Registra o resultado. Erro temporário volta para a fila com espera
   crescente; a partir da terceira tentativa vira falha definitiva.

   Três é o teto do pedido, e é teto de verdade: sem ele, um número inválido
   fica girando na fila para sempre e segura a campanha inteira atrás dele. */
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
    -- Espera crescente: 30s, 2min, 8min. Erro de rede costuma passar; erro de
    -- rede consultado a cada segundo vira mais erro de rede.
    update public.campanha_destinatarios
       set status = 'pendente', erro_codigo = p_erro_codigo,
           erro_msg = left(coalesce(p_erro_msg, ''), 500),
           proxima_em = now() + make_interval(secs => 30 * power(4, d.tentativas - 1))
     where id = d.id;
  end if;

  -- Acabou a fila desta campanha? Fecha, dizendo se foi limpo ou não.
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

-- ###########################################################################
-- ## 11_equipe.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 11: dar login para a equipe
--
-- O banco já sabia lidar com `recepcao` e `profissional`: as policies estão
-- escritas desde o 02_rls.sql, e a policy `vinc_gerir` até deixa o dono criar
-- vínculo no próprio restaurante. O que faltava era o CAMINHO.
--
-- ── POR QUE UM CONVITE, E NÃO UM CAMPO DE E-MAIL ───────────────────────────
-- Para criar o vínculo é preciso o `perfil_id` da pessoa. O dono não tem como
-- descobrir esse id: `perfis` tem RLS, e cada um só enxerga o próprio. E é
-- para continuar assim — um campo "digite o e-mail e eu procuro" seria uma
-- porta para descobrir quem tem conta na plataforma, um e-mail por vez.
--
-- No convite quem traz o `perfil_id` é a PRÓPRIA PESSOA, ao aceitar logada.
-- O dono nunca precisa saber o id de ninguém, e a plataforma não vira lista
-- telefônica.
--
-- ── O LINK VAI PELO WHATSAPP, NÃO POR E-MAIL ───────────────────────────────
-- Não há servidor de e-mail neste projeto, e não vale inventar um para isto:
-- o dono já manda o link do restaurante pelo WhatsApp o dia inteiro. O convite é
-- mais um link, no mesmo canal, com o mesmo gesto.
--
-- Isso tem uma consequência de segurança que o desenho leva em conta: um link
-- que circula no WhatsApp pode ser encaminhado. Por isso ele é de UM USO SÓ,
-- vence em 7 dias, e dá para revogar antes disso.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O CONVITE
-- ---------------------------------------------------------------------------
create table if not exists public.convites_equipe (
  id         uuid primary key default gen_random_uuid(),
  salao_id   uuid not null references public.saloes(id) on delete cascade,

  -- O papel que a pessoa vai ter. `cliente` não entra: para ser cliente
  -- basta abrir o link do restaurante, e `dono` não se convida — transferir a casa
  -- é outra operação, com outras perguntas.
  papel      text not null check (papel in ('admin','recepcao','profissional')),

  -- Só um rótulo, para o dono saber de quem é o convite na lista. Não é
  -- usado para achar ninguém, e não precisa bater com nada.
  para_quem  text,

  /* ⚠ QUAL FICHA DA AGENDA É ESTE LOGIN — obrigatório para `profissional`.

     Sem isto o convite entregava um painel VAZIO. O RLS decide o que quem
     atende enxerga por `meu_profissional_id()`, que procura a ficha de
     `profissionais` com o `perfil_id` dela. Vínculo sem ficha ligada = função
     devolve NULL = nenhum atendimento passa pela policy.

     Ou seja: a pessoa aceitava o convite, entrava, e via a agenda em branco
     no primeiro dia de trabalho. O login existia e não servia para nada. */
  profissional_id uuid references public.profissionais(id) on delete cascade,

  -- O segredo do link. Índice único porque é por ele que se entra.
  token      uuid not null default gen_random_uuid(),

  expira_em  timestamptz not null default now() + interval '7 days',
  usado_em   timestamptz,
  usado_por  uuid references public.perfis(id) on delete set null,
  revogado_em timestamptz,

  criado_por uuid references public.perfis(id) on delete set null,
  criado_em  timestamptz not null default now()
);

/* ⚠ O `alter` abaixo NÃO é repetição do `create table` acima.

   `create table if not exists` é tudo ou nada: se a tabela já existe, ele não
   olha o que tem dentro — não acrescenta coluna nenhuma. Quem instalou este
   arquivo ANTES de o convite saber ligar a ficha da agenda ficou com uma
   `convites_equipe` sem `profissional_id`, e colar a versão nova por cima não
   consertava: a tabela "já existe", o `create` passa batido, e a coluna
   continua faltando.

   O estrago aparecia longe daqui. A função de quatro argumentos era criada
   sem reclamar — corpo plpgsql não é conferido contra o schema na hora do
   `create` — o PostgREST passava a enxergá-la, o painel parava de acusar
   "Could not find the function", e só no clique do dono, no restaurante de verdade,
   é que estourava `column "profissional_id" does not exist`. Instalação
   "bem-sucedida", convite quebrado.

   Foi encontrado comparando o banco de quem atualiza contra o banco de quem
   instala do zero: os dois têm que terminar iguais. Enquanto essa comparação
   não existia, este buraco passava. */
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

-- `anon` não lê esta tabela nem por acidente: quem tiver acesso a ela tem
-- todos os tokens do sistema, e cada token é uma cadeira dentro de um restaurante.
revoke all on public.convites_equipe from anon;
grant select, insert, update, delete on public.convites_equipe to authenticated;

-- ---------------------------------------------------------------------------
-- 2) CRIAR
-- ---------------------------------------------------------------------------
-- A versão de três argumentos existiu antes de o convite saber ligar a ficha
-- da agenda. Deixá-la no banco criaria duas funções com o mesmo nome, e a
-- chamada sem o quarto argumento cairia na antiga — que entrega o painel
-- vazio de novo, em silêncio.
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
    -- Ficha de OUTRO restaurante seria dar acesso à agenda alheia.
    if pr.id is null or pr.salao_id <> p_salao then
      raise exception 'Esta agenda não é deste restaurante.' using errcode = 'check_violation';
    end if;
    -- E ficha que já tem dono não se entrega duas vezes: seria roubar a
    -- agenda de quem já entra com ela.
    if pr.perfil_id is not null then
      raise exception 'A agenda de % já tem login.', pr.nome
        using errcode = 'check_violation';
    end if;
  else
    p_profissional := null;   -- recepção e admin não têm coluna na agenda
  end if;

  insert into public.convites_equipe
         (salao_id, papel, para_quem, profissional_id, criado_por)
       values (p_salao, p_papel,
               nullif(btrim(coalesce(p_para_quem, '')), ''),
               p_profissional, auth.uid())
    returning token into v_token;

  return jsonb_build_object('token', v_token);
end $$;

-- ---------------------------------------------------------------------------
-- 3) O QUE A PESSOA CONVIDADA VÊ ANTES DE ENTRAR
--
-- Chamável por quem NÃO fez login: é a página do convite, e ela precisa dizer
-- de que restaurante se trata antes de pedir a conta. Devolve o mínimo — nome do
-- restaurante e papel — e nada mais. Nem quem convidou, nem quem já é da equipe,
-- nem o id de coisa nenhuma.
--
-- Token inválido e token vencido dão a MESMA resposta genérica de propósito:
-- distinguir os dois diria a quem está tentando adivinhar que ele acertou o
-- formato e errou só a validade.
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 4) ACEITAR
--
-- Quem aceita é sempre `auth.uid()`. Não há parâmetro de "para quem" — se
-- houvesse, um convite vazado viraria a chance de colocar OUTRA pessoa
-- dentro do restaurante.
-- ---------------------------------------------------------------------------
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

  /* `for update` trava a linha até o fim desta transação. Sem isso, dois
     cliques no mesmo instante — ou o mesmo link aberto em dois aparelhos —
     passariam os dois pela conferência de "já foi usado" antes de qualquer um
     marcar. O convite é de um uso só, e quem garante isso é esta linha. */
  select * into c from public.convites_equipe where token = p_token for update;

  if c.id is null
     or c.usado_em is not null
     or c.revogado_em is not null
     or c.expira_em < now() then
    raise exception 'Este convite não vale mais. Peça outro ao restaurante.'
      using errcode = 'check_violation';
  end if;

  -- Já é da casa: não cria de novo, e não estraga o convite de quem ainda
  -- vai usar. Acontece quando a pessoa abre o link duas vezes.
  if exists (select 1 from public.vinculos v
              where v.perfil_id = v_eu and v.salao_id = c.salao_id
                and v.papel = c.papel and v.status = 'ativo') then
    return jsonb_build_object('ok', true, 'jaEra', true, 'salaoId', c.salao_id);
  end if;

  insert into public.vinculos (perfil_id, salao_id, papel, status)
       values (v_eu, c.salao_id, c.papel, 'ativo')
  on conflict (perfil_id, salao_id, papel)
    do update set status = 'ativo';

  /* Amarra o login à ficha da agenda. É esta linha que faz o RLS entregar os
     atendimentos dela — sem ela, `meu_profissional_id()` devolve NULL e a
     agenda abre em branco.

     `perfil_id is null` na condição: se alguém já ficou com essa ficha entre
     a criação e o aceite, o convite não a rouba. */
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

-- ---------------------------------------------------------------------------
-- 5) QUEM TEM ACESSO
--
-- A lista que o painel mostra. `security definer` porque precisa ler `perfis`
-- de outras pessoas — e por isso devolve só o que o dono precisa ver para
-- administrar: nome, papel e desde quando. O e-mail NÃO vai junto: ele é a
-- chave de login da pessoa, e não é preciso para tirar o acesso dela.
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 6) TIRAR O ACESSO
--
-- Duas recusas, e as duas evitam um restaurante sem dono:
--   · ninguém tira o próprio acesso de dono (ficaria de fora da própria casa,
--     sem caminho de volta pela tela);
--   · não se tira o ÚLTIMO dono, mesmo sendo outra pessoa a fazer isso.
--
-- Tirar o acesso NÃO apaga a ficha de profissional nem o histórico: são
-- coisas diferentes. Quem sai da equipe para de entrar no sistema; os
-- atendimentos que ela fez continuam no caixa do restaurante.
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 7) REVOGAR UM CONVITE QUE AINDA NÃO FOI USADO
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 8) PERMISSÕES
--
-- `ver_convite` é a única que `anon` alcança, e é por desenho: a página do
-- convite precisa dizer de que restaurante se trata ANTES de a pessoa ter conta.
-- Ela devolve nome do restaurante e papel, nada mais.
-- ---------------------------------------------------------------------------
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

-- ###########################################################################
-- ## 12_relatorios.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 12: os relatórios
--
-- O restaurante já tinha todo o dado e nenhuma resposta. Comanda, item, pagamento e
-- comissão estão gravados desde o começo; o que não existia era a pergunta
-- "quanto eu faturei em outubro e quanto eu devo para a Ana".
--
-- ── POR QUE NO BANCO, E NÃO NO NAVEGADOR ───────────────────────────────────
-- O painel já baixa perto de vinte tabelas ao abrir. Somar o mês no
-- JavaScript exigiria baixar TODO o histórico de comandas do restaurante — que
-- cresce para sempre — só para mostrar quatro números. Um restaurante com dois anos
-- de casa passaria minutos carregando para ver o fechamento de um mês.
--
-- Aqui a conta é feita onde o dado mora, e volta um jsonb pequeno.
--
-- ── A REGRA QUE DECIDE TUDO: O QUE CONTA COMO FATURAMENTO ──────────────────
-- Comanda FECHADA, e pela data em que fechou. Não pela data em que abriu.
--
-- Não é detalhe. A comanda abre quando a cliente senta e fecha quando ela
-- paga; abrindo dia 31 e fechando dia 1º, o dinheiro entrou no mês novo. Usar
-- `aberta_em` jogaria a receita para o mês errado, e o dono só descobriria
-- fechando o caixa e não batendo.
--
-- Comanda ABERTA não entra: é atendimento em andamento, não é dinheiro.
-- Comanda CANCELADA também não.
-- ===========================================================================

/* Uma função só, e devolve tudo de uma vez.

   Quatro chamadas separadas — faturamento, comissão, serviços, faltas —
   seriam quatro idas ao servidor para montar UMA tela, e quatro chances de a
   tela mostrar um pedaço do mês e outro pedaço de outro se o dono trocasse o
   período no meio. */
create or replace function public.relatorio(
  p_salao uuid, p_de date, p_ate date)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso  text;
  v_ini   timestamptz;
  v_fim   timestamptz;
  v_dias  int;
  v_ini_a timestamptz;   -- o período ANTERIOR, do mesmo tamanho
  v_fim_a timestamptz;
begin
  /* A permissão é de GESTÃO, não de equipe. Faturamento e comissão da casa
     inteira não são assunto da recepção nem de quem atende — e é a mesma
     linha que impede o dono do restaurante B de ler o mês do restaurante A trocando o
     uuid na chamada. */
  if not public.e_gestor(p_salao) then
    raise exception 'Sem permissão neste restaurante.'
      using errcode = 'insufficient_privilege';
  end if;
  -- Relatórios são do Básico para cima (22_cotas, exigir_recurso).
  perform public.exigir_recurso(p_salao, 'relatorios', 'O relatório');
  if p_de is null or p_ate is null or p_ate < p_de then
    raise exception 'Confira as datas do período.' using errcode = 'check_violation';
  end if;

  select fuso into v_fuso from public.saloes where id = p_salao;
  v_fuso := coalesce(v_fuso, 'America/Sao_Paulo');

  /* O dia do restaurante, não o dia de quem está olhando. Um dono viajando lê o
     relatório do fuso dele e veria o dia 1º começar às 20h do dia 31. */
  v_ini := (p_de::timestamp) at time zone v_fuso;
  v_fim := ((p_ate + 1)::timestamp) at time zone v_fuso;   -- fim exclusivo

  v_dias  := (p_ate - p_de) + 1;
  v_fim_a := v_ini;
  v_ini_a := v_ini - make_interval(days => v_dias);

  return jsonb_build_object(
    'de',  p_de,
    'ate', p_ate,
    'dias', v_dias,

    -- ── O DINHEIRO ────────────────────────────────────────────────────────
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

    -- O MESMO período, imediatamente antes. É o que transforma "R$ 8.400" em
    -- "R$ 8.400, 12% acima do mês passado" — o número sozinho não diz se o
    -- restaurante está melhorando.
    'faturamentoAntes', coalesce((
      select round(sum(t.total), 2) from public.comandas_totais t
        join public.comandas c on c.id = t.id
       where c.salao_id = p_salao and c.status = 'fechada'
         and c.fechada_em >= v_ini_a and c.fechada_em < v_fim_a), 0),

    -- ── COMO ENTROU ───────────────────────────────────────────────────────
    -- A taxa da maquininha vem junto: o restaurante recebe menos do que a cliente
    -- pagou, e sem isso o "faturamento" mente sobre o que entra na conta.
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

    -- ── A COMISSÃO, POR PESSOA ────────────────────────────────────────────
    -- O relatório mais pedido de restaurante, e o que hoje se faz na calculadora
    -- no fim do mês. Sai do item, não da comanda: o corte é do João e a
    -- escova é da Ana, na mesma cliente.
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
                /* No CREDIÁRIO (47), a comissão é conforme a cliente paga: na
                   venda conta a parte paga na hora (`fator_a_vista`, que é 1
                   nas comandas sem crediário), e cada parcela recebida conta
                   a dela, no dia em que entrou (o último union). */
                from (select i.profissional_id as pid, i.total as vendido,
                             i.comissao_valor * public.fator_a_vista(c.id) as comissao,
                             true as item
                /* ⚠ `comanda_itens_calculados`, e não `comanda_itens`.

                   A vista é o ÚNICO lugar deste sistema que calcula
                   comissão, e o único que enxerga a comanda inteira — sem
                   isso não há como tirar do item a parte que lhe cabe do
                   desconto da comanda, que é o que a regra "comissão sobre
                   o líquido" pede.

                   Ela nasce no 16_comissao.sql, que roda DEPOIS deste
                   arquivo. Não é problema: o corpo de uma função plpgsql
                   não é conferido contra o schema na hora do `create`, e
                   quando alguém chamar o relatório o 16 já rodou. Se um dia
                   isto virar `language sql`, quebra na instalação — e é
                   para lembrar disso que está escrito aqui. */
                from public.comanda_itens_calculados i
                join public.comandas c on c.id = i.comanda_id
               where c.salao_id = p_salao and c.status = 'fechada'
                 and c.fechada_em >= v_ini and c.fechada_em < v_fim
                 /* A venda do pacote (43) é item sem profissional e sem
                    comissão: é faturamento, e não trabalho de ninguém. */
                 and not (i.profissional_id is null and coalesce(i.comissao_valor, 0) = 0
                          and c.automatica and c.agendamento_id is null)
              /* A sessão de PACOTE atendida (44_pacote_comissao.sql): não
                 vira comanda — o dinheiro entrou na venda —, mas é trabalho,
                 e a comissão dela entra aqui, no dia em que foi atendida. */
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

    -- ── O CREDIÁRIO (47) ──────────────────────────────────────────────────
    -- Vendido no fiado no período, recebido das parcelas no período, e o que
    -- está em aberto hoje. O vendido já está no faturamento; o recebido não
    -- soma com ele (seria contar a venda duas vezes).
    'crediario', public.crediario_no_periodo(p_salao, v_ini, v_fim),

    -- ── O QUE MAIS SAI ────────────────────────────────────────────────────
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

    -- ── A AGENDA ──────────────────────────────────────────────────────────
    -- Aqui a data é a do ATENDIMENTO (`inicio`), não a do pagamento: falta é
    -- do dia em que a cadeira ficou parada.
    'agenda', (
      select jsonb_build_object(
        'concluidos', count(*) filter (where a.status = 'concluido'),
        'faltas',     count(*) filter (where a.status = 'faltou'),
        'cancelados', count(*) filter (where a.status = 'cancelado'),
        'marcados',   count(*),
        -- Quanto ficou na mesa: o preço previsto do que faltou e do que
        -- cancelou. É o número que faz o dono decidir se pede sinal.
        'perdido', coalesce(round(sum(a.valor_previsto)
                     filter (where a.status in ('faltou','cancelado')), 2), 0))
        from public.agendamentos a
       where a.salao_id = p_salao
         and a.arquivado_em is null
         and a.inicio >= v_ini and a.inicio < v_fim),

    -- ── QUEM VOLTOU ───────────────────────────────────────────────────────
    -- Cliente nova é a que não tinha atendimento concluído ANTES do período.
    -- É a diferença entre um restaurante que cresce e um que troca de clientela.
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

-- ###########################################################################
-- ## 13_cobranca.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 13: a cobrança (Pix e boleto, pelo Mercado Pago)
--
-- Este arquivo é a metade que mora no banco. A outra metade são duas funções
-- de borda: `criar-cobranca` (que fala com o Mercado Pago) e `webhook-mp`
-- (que ouve a confirmação). Nenhuma credencial mora aqui, e nenhuma mora no
-- navegador.
--
-- ── AS TRÊS COISAS QUE, SE SAÍREM ERRADAS, DÃO O PRODUTO DE GRAÇA ─────────
--
-- 1. O VALOR NUNCA VEM DA TELA.
--    Se o navegador mandasse quanto pagar, qualquer pessoa com o console
--    aberto assinaria o plano de R$ 297 por um centavo. O preço é lido de
--    `planos` no servidor, pelo código do plano — e é por isso que
--    `abrir_cobranca()` recebe o CÓDIGO do plano, nunca o valor.
--
-- 2. O RESTAURANTE NÃO EDITA A PRÓPRIA ASSINATURA.
--    Já era verdade antes deste arquivo (`assinaturas` só tem `grant select`
--    para `authenticated`, e a policy de escrita exige `is_super()`), e
--    continua sendo: quem move `plano` e `vence_em` é `registrar_pagamento()`,
--    que `anon` e `authenticated` não podem executar.
--
-- 3. "PAGOU" SÓ QUEM O MERCADO PAGO DISSER QUE PAGOU — E CONFERIDO NA FONTE.
--    O aviso (webhook) é um endereço público: qualquer um pode fazer POST
--    nele dizendo que a cobrança tal foi paga. Por isso a função de borda faz
--    DUAS conferências antes de chamar `registrar_pagamento()`: valida a
--    assinatura HMAC do aviso e, mesmo assim, vai buscar o pagamento na API
--    do Mercado Pago pelo id para ler status e valor de lá. O corpo do aviso
--    não é fonte de nada.
--
-- ── POR QUE PIX E BOLETO, E NÃO CARTÃO RECORRENTE ─────────────────────────
-- Pix não exige cartão salvo — e dono de restaurante pequeno resiste a deixar
-- cartão em arquivo. Em compensação, Pix avulso NÃO se renova sozinho: quem
-- renova é a gente, com aviso antes do vencimento e uma folga depois. É o que
-- as funções do fim deste arquivo fazem.
--
-- O desenho não fecha a porta do cartão: `cobrancas.metodo` já é uma coluna,
-- e `registrar_pagamento()` não olha para ela. Assinatura recorrente entra
-- depois sem mexer em nada disto.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) A COBRANÇA
--
-- Uma linha por tentativa de pagamento. Não é o extrato do restaurante (isso é
-- `comandas`, o dinheiro que ele RECEBE) — é o que ele nos paga.
-- ---------------------------------------------------------------------------
create table if not exists public.cobrancas (
  id          uuid primary key default gen_random_uuid(),
  salao_id    uuid not null references public.saloes(id) on delete cascade,

  -- O plano que esta cobrança compra, e o preço no momento em que ela nasceu.
  -- O valor fica GRAVADO de propósito: se amanhã o plano subir de preço, a
  -- cobrança que já está na mão do dono continua valendo o que ele viu.
  plano       text not null references public.planos(codigo),
  valor       numeric(10,2) not null check (valor > 0),

  metodo      text not null check (metodo in ('pix','boleto')),

  status      text not null default 'pendente'
              check (status in ('pendente','paga','vencida','cancelada','devolvida')),

  vence_em    timestamptz not null,
  criada_em   timestamptz not null default now(),
  paga_em     timestamptz,

  -- ── O que o Mercado Pago devolveu ────────────────────────────────────────
  -- `mp_id` é o id do pagamento lá. É ÚNICO, e é ele que torna o aviso
  -- repetido inofensivo: o mesmo webhook chega várias vezes por desenho, e
  -- sem esta unicidade cada chegada estenderia a assinatura mais um mês.
  mp_id       text unique,
  mp_status   text,

  -- ── O instrumento de pagamento ───────────────────────────────────────────
  -- Isto CHEGA ao navegador, e pode: é o código que a pessoa copia para pagar
  -- a própria conta dela. Não é credencial nossa. O que não chega, nunca, é o
  -- access token do Mercado Pago.
  pix_copia_cola text,
  pix_qr_base64  text,
  boleto_url     text,
  linha_digitavel text,

  -- Quem clicou em assinar. Serve para o suporte saber com quem falar.
  aberta_por  uuid references public.perfis(id) on delete set null
);

create index if not exists ix_cobranca_salao
  on public.cobrancas(salao_id, criada_em desc);

/* O que a cobrança cobra, item por item: o plano e os módulos adicionais
   (46_adicionais). [{tipo:'plano'|'adicional', codigo, nome, valor}]. Nula
   nas cobranças de antes dos adicionais — eram só o plano. */
alter table public.cobrancas add column if not exists itens jsonb;

/* ⚠ UMA COBRANÇA ABERTA POR RESTAURANTE, E SÓ UMA.
   Sem isto, cada clique em "Assinar" abre uma cobrança nova no Mercado Pago.
   O dono acaba com seis Pix na mão sem saber qual vale, paga dois, e a gente
   fica devendo devolução — que é o pior jeito de começar uma assinatura.

   O índice é PARCIAL: só as pendentes disputam. Cobrança paga, vencida ou
   cancelada pode haver quantas o histórico tiver. */
create unique index if not exists ux_cobranca_aberta
  on public.cobrancas(salao_id) where (status = 'pendente');

alter table public.cobrancas enable row level security;

/* Ler: só a gestão do próprio restaurante. É onde está o Pix copia-e-cola dele.
   Escrever: ninguém, por aqui. Quem cria é `abrir_cobranca()` e quem conclui
   é `registrar_pagamento()`, ambas `security definer` — a tabela em si não
   aceita INSERT nem UPDATE vindo de sessão de navegador. */
drop policy if exists cobranca_ler on public.cobrancas;
create policy cobranca_ler on public.cobrancas for select to authenticated
  using ( e_gestor(salao_id) );

drop policy if exists cobranca_gerir on public.cobrancas;
create policy cobranca_gerir on public.cobrancas for all to authenticated
  using ( is_super() ) with check ( is_super() );

revoke all on public.cobrancas from anon, authenticated;
grant select on public.cobrancas to authenticated;

-- ---------------------------------------------------------------------------
-- 1b) PREÇO ESPECIAL POR RESTAURANTE
--
-- O preço é do PLANO, e vale para todo restaurante. Mas tem casos de um restaurante só:
-- o restaurante de teste do dono da plataforma (o Essencial a R$ 1 para pagar um
-- Pix de verdade sem gastar R$ 97), um combinado com um cliente, um
-- desconto de lançamento. Mudar o preço do plano para isso mudaria para
-- todos — e foi exatamente a armadilha de abrir a venda com o Essencial a
-- R$ 1 na tabela.
--
-- `precos_especiais` é por restaurante, por plano: {"individual": 1.00}. Plano
-- fora do mapa usa o preço normal. Quem escreve é só a plataforma: a tabela
-- `assinaturas` já não aceita escrita do restaurante (policy `is_super()`), então
-- ninguém dá desconto a si mesmo. Quem lê o preço — Pix, cartão e a
-- recorrência do cartão — lê por `preco_do_plano()`, e só por ela.
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 2) ABRIR UMA COBRANÇA
--
-- Chamada pela função de borda `criar-cobranca` com a chave de serviço,
-- DEPOIS de ela verificar o JWT de quem pediu. Devolve a linha para a borda
-- preencher com o que o Mercado Pago responder.
--
-- Repare no que ela NÃO recebe: valor. Ele é lido de `planos` aqui dentro.
--
-- ⚠ E REPARE EM COMO A PERMISSÃO É CONFERIDA: pelo `p_quem`, não por
-- `e_gestor()`.
--
-- `e_gestor()` pergunta pelo `auth.uid()` da sessão — e a função de borda roda
-- com a chave de serviço, que não tem sessão de usuário nenhuma. A primeira
-- versão deste arquivo tinha `if not e_gestor(p_salao) then raise`, e teria
-- recusado 100% das chamadas em produção; quem pegou foi o teste, na primeira
-- execução.
--
-- O conserto não é tirar a conferência — é conferir a pessoa CERTA. A borda
-- só sabe o uuid depois de validar o token, então exigir `p_quem` aqui é o
-- que amarra a autorização a alguém de verdade em vez de ao ambiente.
-- ---------------------------------------------------------------------------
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
  /* ⚠ BOLETO SAIU DA VENDA — mas a coluna e o histórico ficam.

     A tarifa do boleto é FIXA por emissão. Num plano de entrada de R$ 57 ela
     pesava mais de 6% da mensalidade: cinco vezes o que pesa num plano de
     R$ 297. Somado à compensação de até três dias úteis, com o restaurante sem plano
     enquanto espera, ele não se pagava.

     A recusa mora AQUI, e não só no botão da tela: esconder botão não é
     validação, e quem chamar a função na mão tem que levar o mesmo não.

     `'boleto'` continua valendo no `check` da tabela e no histórico. Cobrança
     de boleto já emitida precisa continuar sendo lida, paga e conciliada — o
     que acabou foi emitir nova. Apagar o valor do domínio quebraria a
     renovação de quem está com um boleto em aberto agora. */
  if p_metodo = 'boleto' then
    raise exception 'O boleto foi descontinuado. Use o Pix.'
      using errcode = 'check_violation';
  end if;
  if p_metodo <> 'pix' then
    raise exception 'Forma de pagamento desconhecida.' using errcode = 'check_violation';
  end if;

  -- O preço do plano PARA ESTE RESTAURANTE (1b): o normal, ou o especial dele —
  -- mais os módulos adicionais que ele contratou (46_adicionais).
  if not exists (select 1 from public.planos where codigo = p_plano) then
    raise exception 'Plano não encontrado.' using errcode = 'check_violation';
  end if;
  v_itens := public.itens_da_mensalidade(p_salao, p_plano);
  v_preco := public.soma_dos_itens(v_itens);
  if v_preco is null then
    raise exception 'Plano não encontrado.' using errcode = 'check_violation';
  end if;
  -- Plano sem preço não se compra: é o Grátis ou o teste, e cobrar R$ 0,00
  -- só serviria para o Mercado Pago recusar com uma mensagem ilegível.
  if v_preco <= 0 then
    raise exception 'Este plano não é pago.' using errcode = 'check_violation';
  end if;

  /* Já existe uma pendente? Devolve ELA, em vez de abrir outra.
     E só se for do mesmo plano e da mesma forma — quem estava no Pix e
     resolveu ir de boleto, ou subiu de plano, precisa de uma cobrança nova.
     A antiga é cancelada aqui mesmo, para o índice parcial não brigar.

     ⚠ E "pendente" aqui significa pendente QUE O DONO PODE PAGAR NA MÃO.
     A tentativa recusada do cartão também fica `pendente`, e sem o filtro ela
     entrava nesta consulta: o dono que saiu do cartão e clicava em Pix via a
     linha do cartão ser cancelada no lugar — apagando o registro da tentativa
     automática, que é o rastro de por que a renovação falhou.
     Sem contar que várias podem coexistir (o índice parcial passou a ignorá-
     las), e `select into` com muitas linhas pega uma qualquer.
     Mesma regra do `ux_cobranca_aberta`, do `minha_cobranca` e do
     `assinaturas_a_vencer` — são os quatro lugares que precisam dela. */
  select * into v_ja from public.cobrancas
   where salao_id = p_salao and status = 'pendente'
     and metodo <> 'cartao'
   for update;

  if found then
    -- E do mesmo VALOR: contratou um módulo depois de gerar o Pix, o Pix
    -- velho não serve mais (46_adicionais).
    if v_ja.plano = p_plano and v_ja.metodo = p_metodo and v_ja.vence_em > now()
       and v_ja.valor = v_preco then
      return v_ja;
    end if;
    update public.cobrancas set status = 'cancelada' where id = v_ja.id;
  end if;

  -- Pix vence em 24h: tempo de a pessoa pagar sem a cobrança envelhecer no
  -- painel. Boleto precisa de mais, porque compensa em dia útil.
  v_dias := case when p_metodo = 'boleto' then 3 else 1 end;

  insert into public.cobrancas (salao_id, plano, valor, metodo, vence_em, aberta_por, itens)
  values (p_salao, p_plano, v_preco, p_metodo,
          now() + make_interval(days => v_dias), p_quem, v_itens)
  returning * into v_nova;

  return v_nova;
end $$;

-- ---------------------------------------------------------------------------
-- 3) GUARDAR O QUE O MERCADO PAGO DEVOLVEU
--
-- Separado de `abrir_cobranca()` porque são dois momentos: a linha nasce
-- aqui, a borda vai ao Mercado Pago, e volta para preencher. Se a ida falhar,
-- fica uma cobrança pendente sem instrumento — que a própria `abrir_cobranca`
-- reaproveita ou cancela na tentativa seguinte.
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 3b) QUEM ESTÁ PAGANDO
--
-- Boleto no Mercado Pago exige pagador com nome, e-mail e CPF/CNPJ. O CPF já
-- é pedido no cadastro e mora em `documentos_cobranca`, que tem RLS próprio
-- porque é o dado mais sensível do cadastro do dono.
--
-- ⚠ E É POR ISSO QUE ESTA FUNÇÃO EXISTE, EM VEZ DE A TELA MANDAR O CPF.
-- Se o checkout pedisse o documento no navegador, o CPF do dono passaria a
-- trafegar num formulário toda vez que ele fosse pagar a mensalidade — e a
-- gente já tem o dado guardado. A borda lê aqui, com a chave de serviço, e o
-- navegador nunca vê.
-- ---------------------------------------------------------------------------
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
-- E o service_role, que é quem a borda usa, precisa do grant de volta:
-- `revoke ... from public` tira dele junto. Ver a nota na seção 4.
grant execute on function public.dados_do_pagador(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- 4) O PAGAMENTO CONFIRMADO
--
-- É a única porta que move `assinaturas`. Chamada só pela função de borda do
-- webhook, DEPOIS de ela conferir a assinatura HMAC do aviso e reler o
-- pagamento na API do Mercado Pago.
--
-- ⚠ IDEMPOTENTE POR CONSTRUÇÃO. O Mercado Pago reenvia o mesmo aviso até
-- receber 200, e reenvia de novo em cada mudança do pagamento. Sem a trava do
-- `status <> 'paga'` abaixo, cada reenvio somaria mais um mês de assinatura —
-- e o restaurante que pagou uma vez ficaria com meio ano de graça.
-- ---------------------------------------------------------------------------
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
   for update;                       -- dois avisos ao mesmo tempo: um espera

  if not found then
    -- Não é erro nosso: pode ser aviso de um pagamento que não é deste
    -- sistema. A borda responde 200 assim mesmo, senão o Mercado Pago
    -- reenvia para sempre.
    return jsonb_build_object('ok', false, 'motivo', 'cobranca_desconhecida');
  end if;

  if c.status = 'paga' then
    return jsonb_build_object('ok', true, 'motivo', 'ja_registrada');
  end if;

  if p_status <> 'approved' then
    update public.cobrancas set mp_status = p_status where id = c.id;
    return jsonb_build_object('ok', true, 'motivo', 'nao_aprovado');
  end if;

  /* ⚠ O VALOR TEM QUE BATER.
     Chega aqui vindo da API do Mercado Pago, não do corpo do aviso — mas
     conferir mesmo assim custa uma linha e fecha o caso de alguém pagar uma
     cobrança de R$ 57 e receber o plano de R$ 297 porque o id foi trocado no
     caminho. */
  if p_valor is distinct from c.valor then
    update public.cobrancas
       set mp_status = 'valor_divergente:' || coalesce(p_valor::text, 'null')
     where id = c.id;
    return jsonb_build_object('ok', false, 'motivo', 'valor_divergente');
  end if;

  update public.cobrancas
     set status = 'paga', paga_em = now(), mp_status = p_status
   where id = c.id;

  /* A partir de quando conta o mês.
     Quem paga ANTES de vencer soma ao que ainda tem — não perde os dias que
     comprou. Quem paga depois começa de hoje: dar retroativo faria a
     assinatura vencer de novo na semana seguinte. */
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

  -- Os módulos adicionais que vieram nesta mensalidade passam a valer; os que
  -- o plano pago não aceita param (46_adicionais).
  perform public.adicionais_pagos(c.salao_id, c.plano, c.itens);

  return jsonb_build_object('ok', true, 'salao', c.salao_id, 'plano', c.plano);
end $$;

/* ⚠ ESTAS DUAS NÃO SÃO DE NINGUÉM QUE ESTEJA NUM NAVEGADOR.
   `anotar_cobranca` escreve o instrumento; `registrar_pagamento` estende a
   assinatura. Alcançáveis por `authenticated`, qualquer dono de restaurante
   assinaria o plano maior de graça chamando a segunda com o mp_id certo. */
revoke all on function public.abrir_cobranca(uuid, text, text, uuid) from public, anon, authenticated;
revoke all on function public.anotar_cobranca(uuid, text, text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.registrar_pagamento(text, numeric, text) from public, anon, authenticated;

/* ⚠ E O CARTEIRO PRECISA DA CHAVE.

   `revoke ... from public` tira o acesso de TODO MUNDO — inclusive do
   `service_role`, que é o papel com que as funções de borda falam com o
   banco. Elas não ganham privilégio por serem de borda: `service_role`
   contorna o RLS, não a permissão de EXECUTE.

   Sem os grants abaixo eu tranquei a porta com o carteiro do lado de fora: o
   checkout devolvia 42501 (insufficient_privilege) e o painel mostrava "Não
   consegui abrir a cobrança", sem que nada no banco estivesse errado.

   Descoberto em produção, na primeira vez que o checkout rodou de verdade. A
   suíte não pegava porque os testes chamam como `postgres`, que é
   superusuário e nunca leva 42501 — o teste estava certo sobre o que fazia, e
   cego para o papel que importa lá fora. O `bordas.test.sql` passou a cobrar. */
grant execute on function public.abrir_cobranca(uuid, text, text, uuid) to service_role;
grant execute on function public.anotar_cobranca(uuid, text, text, text, text, text, text) to service_role;
grant execute on function public.registrar_pagamento(text, numeric, text) to service_role;

-- ---------------------------------------------------------------------------
-- 5) O QUE A TELA DO DONO PRECISA SABER
--
-- Uma chamada só, como o relatório: a cobrança aberta (se houver) e as
-- últimas pagas. A tela não monta isso de três consultas.
-- ---------------------------------------------------------------------------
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

/* CANCELAR O PIX QUE O DONO GEROU E NÃO VAI PAGAR. "Cliquei para assinar,
   mas não paguei — só tenho que assinar quando pagar." Gerar o Pix nunca
   trocou o plano (só o pagamento troca); isto tira a cobrança do caminho,
   para a tela não ficar dizendo que há um pagamento a fazer.

   ⚠ SE O PIX FOR PAGO MESMO ASSIM, VALE: o `registrar_pagamento` aceita a
   cobrança cancelada, confere o valor e credita o plano — dinheiro recebido
   nunca fica sem plano. A tentativa do cartão não entra: ela é o rastro da
   renovação automática, e não é o dono quem a cancela por aqui. */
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

-- ---------------------------------------------------------------------------
-- 6) A RENOVAÇÃO, QUE É O QUE PIX AVULSO NÃO FAZ SOZINHO
--
-- Cartão recorrente cobra sozinho. Pix não: alguém precisa lembrar o dono
-- antes de vencer, e dar uma folga depois. Sem isso, a assinatura morre por
-- esquecimento — que é a forma mais cara de perder cliente, porque ele nem
-- decidiu sair.
--
-- Estas duas funções são para a função de borda agendada (uma vez por dia).
-- Elas não mandam mensagem nenhuma: devolvem QUEM avisar. Quem manda é o
-- worker de WhatsApp que já existe.
-- ---------------------------------------------------------------------------

/* Quem vence nos próximos `p_dias` dias e ainda não tem cobrança aberta.
   É a lista de quem precisa receber o Pix do mês. */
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

/* A faxina do dia: cobrança que passou da validade vira 'vencida'.
   Sem isto o índice parcial de "uma pendente por restaurante" travaria o dono para
   sempre num Pix que ele nunca pagou. */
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

-- ###########################################################################
-- ## 14_motor.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 14: o motor da disponibilidade
--
-- ── O PROBLEMA QUE ESTE ARQUIVO RESOLVE ────────────────────────────────────
-- Existiam DOIS caminhos de escrita em `agendamentos`, e eles não passavam
-- pela mesma porta:
--
--   a cliente   → agendar(), que revalida jornada, bloqueio, conflito
--   a recepção  → INSERT direto pelo PostgREST
--
-- O segundo passava por RLS, pela trava anti-choque e pelos gatilhos de
-- bloqueio — mas NÃO por jornada. Medido antes de escrever este arquivo: o
-- banco aceitou um agendamento às 03:00 num profissional com jornada das
-- 09:00 às 18:00.
--
-- A jornada era, na prática, um aviso de tela. E aviso de tela não é regra:
-- some quando alguém chama a API direto, quando o JavaScript falha, ou
-- quando a pessoa simplesmente clica em salvar depois de ler o aviso.
--
-- ── A SOLUÇÃO: UMA PERGUNTA, DUAS FORMAS ───────────────────────────────────
-- `horarios_livres()` já era quase o motor central. Mas ela responde só a
-- pergunta da CLIENTE:
--
--     "quais horários servem?"
--
-- A recepção faz a outra, e ninguém respondia:
--
--     "este intervalo exato serve — e se não serve, POR QUÊ?"
--
-- É `porque_nao_cabe()`. As duas passam a compartilhar os mesmos auxiliares,
-- então não existe como uma conhecer uma regra que a outra desconhece.
--
-- ── O ENCAIXE DEIXA DE SER UM BURACO E VIRA UMA COLUNA ─────────────────────
-- Encaixar fora da jornada é legítimo: é o que salva o dia num restaurante. O que
-- não pode é o encaixe deliberado e o erro de digitação entrarem no banco
-- exatamente iguais, sem ninguém saber qual foi qual.
--
-- Agora o gatilho recusa fora da jornada, A NÃO SER que a linha diga
-- explicitamente que é encaixe e quem autorizou. A exceção passou a ter nome,
-- dono e registro.
--
-- ⚠ E o encaixe NÃO fura bloqueio nem choque de horário. Ele afrouxa só a
-- jornada. Bloqueio continua sendo recusado pelo `tg_agend_vs_bloqueio`, e
-- dois atendimentos em cima um do outro continuam sendo recusados pela
-- `agenda_sem_choque` — que são gatilho e constraint separados, e continuam
-- valendo por cima disto aqui.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) A EXCEÇÃO COM NOME
-- ---------------------------------------------------------------------------
alter table public.agendamentos
  add column if not exists encaixe boolean not null default false;

-- Quem autorizou. Sem isto o encaixe seria anônimo, e "quem marcou fora da
-- jornada da Ana?" é exatamente a pergunta que se faz quando dá errado.
alter table public.agendamentos
  add column if not exists encaixe_por uuid references public.perfis(id)
    on delete set null;

comment on column public.agendamentos.encaixe is
  'Marcado fora da jornada, com confirmação explícita de quem tem acesso ao restaurante.';

-- ---------------------------------------------------------------------------
-- 2) OS AUXILIARES COMPARTILHADOS
--
-- Tudo o que decide disponibilidade mora aqui, e só aqui. `horarios_livres()`
-- e `porque_nao_cabe()` são duas leituras destes mesmos quatro auxiliares.
-- ---------------------------------------------------------------------------

/* A jornada do dia, já costurada e já em instante.

   ⚠ COSTURADA porque uma jornada pode estar cadastrada em faixas que se
   cruzam — 08:00–13:00 e 12:00–18:00 é erro de digitação comum, e o painel
   aceita. Percorrendo as faixas cruas, o trecho comum saía DUAS VEZES e a
   lista de horários voltava no tempo: ...12:15, 12:30, 12:00, 12:15...

   Faixas separadas de verdade — manhã e tarde, com almoço no meio —
   continuam separadas. É por isso que o horário do almoço simplesmente não
   existe na lista, em vez de aparecer e ser recusado depois.

   ⚠ E EM INSTANTE porque a hora da jornada é hora de parede ("09:00 de
   segunda"). Convertida no fuso do restaurante, a agenda continua certa na semana
   em que o horário de verão muda: o restaurante abre às 9 dos dois lados da
   virada, não "9 menos uma hora". */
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

/* O intervalo inteiro cabe DENTRO de uma faixa da jornada?

   Repare no `<=` do fim: a última vaga é a que ainda TERMINA dentro da
   jornada. Com jornada até 19:00 e serviço de 40 minutos, 18:20 cabe e 18:30
   não. Conferir só o início deixaria o serviço terminar depois de fechar —
   que é o TESTE 2 da especificação, e o erro mais comum deste tipo de
   sistema.

   ── ⚠ SEM JORNADA NENHUMA CADASTRADA, A REGRA NÃO SE APLICA ────────────────
   A primeira versão desta função recusava tudo quando não havia jornada — e
   quem pegou foi um teste que já existia, na primeira execução.

   Recusar parece o lado seguro e é o errado. Um restaurante que acabou de se
   cadastrar tem profissional e não tem jornada: a tela de jornada é outro
   passo. Com a regra estrita, ele não conseguiria marcar NADA no primeiro
   dia — e leria isso como "o sistema não me deixa trabalhar", que é o
   momento exato em que se desiste de um produto novo.

   A distinção que importa não é "tem faixa hoje?", é "esta pessoa tem jornada
   configurada em ALGUM dia?":

     nenhuma linha em lugar nenhum  →  não configurado, a regra não vale
     linhas em outros dias, hoje não  →  hoje é FOLGA, e folga se respeita

   E o buraco que isso deixa é pequeno de propósito: o link público continua
   não oferecendo horário nenhum para quem não tem jornada (é
   `horarios_livres()` devolvendo vazio), então a pressão para preencher
   continua existindo — do lado certo, que é o da cliente que não consegue
   marcar sozinha. */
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
     -- profissional_id nulo = bloqueio do restaurante inteiro (feriado, reforma)
     and (b.profissional_id = p_profissional or b.profissional_id is null)
     and tstzrange(b.inicio, b.fim, '[)') && tstzrange(p_inicio, p_fim, '[)')
   limit 1;
$$;

/* Devolve o agendamento que atrapalha, ou null.

   `p_ignorar` é o id de quem está sendo remarcado — senão o atendimento
   conflitaria consigo mesmo e nunca daria para mudar a observação de um
   horário sem mudar o horário.

   Os mesmos quatro estados da trava `agenda_sem_choque`, e pelo mesmo
   motivo: cancelado e faltou liberam a cadeira, arquivado também. */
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

-- ---------------------------------------------------------------------------
-- 3) A PERGUNTA DA RECEPÇÃO
--
-- Devolve o MOTIVO, em português, ou null quando cabe. O motivo é o produto
-- desta função: "não deu" manda a pessoa adivinhar, e adivinhar no balcão com
-- a cliente esperando é o que faz o restaurante desistir do sistema.
--
-- A ordem das conferências não é aleatória — é da mais barata para a mais
-- cara, e da mais provável para a menos provável.
-- ---------------------------------------------------------------------------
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

  /* ⚠ A EXPLICAÇÃO TEM NOME DE CLIENTE E MOTIVO DE BLOQUEIO — "Ana já tem
     Maria Silva das 10:00 às 11:00", "bloqueado: consulta médica". É a frase
     certa para a recepção, e era entregue a QUALQUER conta logada: o id da
     profissional é público (a vitrine o devolve), e perguntando horário por
     horário dava para ler a agenda e a clientela de qualquer restaurante. Achado na
     auditoria de segurança.

     Pela internet (anon/authenticated), só a equipe DESTE restaurante pergunta. O
     SQL Editor, o worker e o service_role não passam por aqui (`role` não é
     anon nem authenticated) — e os testes do motor continuam valendo. */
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

  -- Choque primeiro: é o mais provável no dia a dia e o mais fácil de
  -- entender, e a mensagem consegue dizer COM QUEM está o horário.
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

  -- Por último a jornada, que é a única que o encaixe pode afrouxar. Vem no
  -- fim de propósito: assim, quando a tela oferecer o encaixe, ela já sabe
  -- que não há choque nem bloqueio por baixo.
  if not public.cabe_na_jornada(p_profissional, p_inicio, p_fim) then
    return format('Fora da jornada de %s neste dia.', v_prof.nome);
  end if;

  return null;
end $$;

/* O mesmo, mas dizendo se dá para encaixar.

   A tela precisa das duas informações juntas: o motivo, e se aquele motivo é
   contornável. Fora da jornada, sim — é encaixe. Choque e bloqueio, não:
   nesses a resposta é "escolha outro horário", e oferecer um botão de
   encaixe ali seria oferecer um botão que o banco vai recusar. */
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
    -- Só a jornada é contornável. As outras duas o encaixe não fura.
    'encaixavel',
      public.ha_choque(p_profissional, p_inicio, p_fim, p_ignorar) is null
      and public.ha_bloqueio(p_profissional, p_inicio, p_fim) is null);
end $$;

-- ---------------------------------------------------------------------------
-- 4) O GATILHO — ONDE A REGRA DEIXA DE SER SUGESTÃO
--
-- ⚠ TRÊS DECISÕES QUE PARECEM DETALHE E NÃO SÃO:
--
-- 1. Em UPDATE, só revalida quando o INTERVALO ou a PESSOA mudam.
--    Sem isto, todo agendamento que hoje está fora da jornada — e existem,
--    porque até agora nada impedia — ficaria impossível de concluir, cancelar
--    ou marcar como falta. A recepção não conseguiria fechar o dia. A regra
--    nova vale para marcação nova e para remarcação, não para o passado.
--
-- 2. `encaixe` pula a conferência, mas não pula os outros dois guardas.
--    Bloqueio (`tg_agend_vs_bloqueio`) e choque (`agenda_sem_choque`) são
--    gatilho e constraint separados: continuam valendo por cima.
--
-- 3. Estado que não ocupa a cadeira sai fora.
--    Cancelado, faltou e arquivado não precisam caber em jornada nenhuma —
--    são exatamente os estados que LIBERAM o horário.
-- ---------------------------------------------------------------------------
/* ⚠ QUARTA DECISÃO, E ELA É DE PRIVACIDADE.
   O gatilho NÃO usa a mensagem de `porque_nao_cabe()`.

   Aquela mensagem diz "Ana já tem Maria Silva das 14:00 às 15:00" — o que é
   exatamente o que a recepção precisa ler, e exatamente o que uma
   desconhecida NÃO pode ler. `agendar()` é `security definer` e alcançável
   por `anon`: numa corrida entre duas clientes pelo link público, a que
   perdesse receberia o nome da que ganhou.

   Não é hipótese — foi o `auditoria.test.mjs` que pegou, na primeira
   execução, com a frase inteira no relatório de falha.

   Então são duas mensagens para o mesmo fato:

     o gatilho          diz O QUE houve, sem dizer de quem
     porque_nao_cabe()  diz com quem e a que horas, e só responde a
                        `authenticated` — o painel de quem trabalha ali

   E o choque sai com `exclusion_violation` de propósito: é o código que o
   `agendar()` já trata, trocando por "Alguém acabou de marcar esse horário".
   Sem isso o `exception when exclusion_violation` de lá nunca dispararia,
   porque o gatilho chega antes da constraint. */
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

  -- O motivo do bloqueio fica de fora: "médico", "terapia" e "advogado" são
  -- assunto de quem trabalha no restaurante, não de quem está marcando.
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

-- ---------------------------------------------------------------------------
-- 5) horarios_livres(), REESCRITA SOBRE OS MESMOS AUXILIARES
--
-- O corpo encolheu porque a costura da jornada saiu daqui e virou
-- `jornada_costurada()`. O comportamento é o mesmo, de propósito: esta função
-- já estava certa. O que mudou é que agora ela e `porque_nao_cabe()` leem a
-- MESMA jornada, o MESMO bloqueio e o MESMO choque.
--
-- Passo de 15 minutos, e a última vaga é a que ainda termina dentro da
-- jornada.
-- ---------------------------------------------------------------------------
create or replace function public.horarios_livres(
  p_profissional uuid, p_data date, p_servicos uuid[])
returns setof timestamptz
language plpgsql stable security definer set search_path = public as $$
declare
  v_duracao int;
  v_passo   constant interval := '15 minutes';
  /* ── A ANTECEDÊNCIA MÍNIMA, ESCOLHIDA PELO RESTAURANTE ────────────────────────
     Ninguém quer receber "disponível: daqui a 4 minutos". Era meia hora fixa
     para todo mundo; virou ajuste porque os restaurantes não se parecem: uma
     barbearia de corte rápido atende quem aparece em 15 minutos, e uma
     clínica precisa de horas para separar ficha e sala.

     ⚠ E REPARE NO QUE ELA NÃO RESOLVE. Ela impede marcar um horário PRESTES a
     começar. Não impede o choque com o atendimento presencial que ninguém
     lançou: se a cliente combina de manhã o horário das 11h e isso não é
     registrado, o app continua oferecendo as 11h. Nenhuma antecedência
     conserta um atendimento que o sistema não conhece — o que fecha aquele
     buraco é a dona lançar o encaixe na agenda.

     ⚠⚠ E ESTA FUNÇÃO MORA AQUI, NÃO NO 05_agenda.sql.

     Existe uma `horarios_livres()` lá também, e numa instalação completa ela é
     MORTA: este arquivo a reescreve por cima. Escrevi este ajuste no 05
     primeiro, instalei, e a agenda ignorou — a régua do painel gravava no
     `cfg` e o motor seguia com os 30 minutos de sempre. Nada avisa: as duas
     funções compilam, as duas existem, e a de número maior é a que vale.

     Ausente vale 30: é o que valia antes, então nenhum restaurante muda de
     comportamento por causa desta linha e não há migração.

     ── O CAST PRECISA SER À PROVA DE TEXTO ────────────────────────────────
     `cfg` é jsonb e guarda o que puserem nele. E `'abc'::int` no Postgres NÃO
     devolve NULL: ele LEVANTA. Cast direto derrubaria esta função inteira — a
     agenda da cliente ficaria com ERRO, não com o padrão. Daí a peneira do
     `~ '^[0-9]+$'`, a mesma que o `dias_liberados()` já usa.

     ── O PISO E O TETO ────────────────────────────────────────────────────
     Número absurdo passa pela peneira e ainda assim faz estrago:
     `antecedenciaMin: 999999` deixaria a agenda VAZIA para sempre. O teto é 7
     dias; acima disso não é antecedência, é fechar a agenda — e para isso
     existe desligar o link. O piso é zero: quem quiser aceitar marcação para
     daqui a cinco minutos que aceite, é o negócio dele. */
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

  -- As regras de POLÍTICA da agenda online (aceita online, cota do plano,
  -- dias liberados, serviço deste restaurante) continuam onde estavam. Elas são
  -- diferentes das regras FÍSICAS de disponibilidade, e misturar as duas faria
  -- a recepção herdar limites que são do link público.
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

-- ---------------------------------------------------------------------------
-- 6) Quem pode chamar
--
-- Os auxiliares são `security definer` e leem jornada e bloqueio, que são
-- assunto interno do restaurante. Ficam fechados: quem os alcança são as duas
-- funções de cima.
--
-- `avaliar_horario` e `porque_nao_cabe` vão para `authenticated` — é o painel
-- perguntando antes de gravar. Não para `anon`: a jornada de trabalho e a
-- folga médica da equipe não são assunto de quem só abriu o link.
-- ---------------------------------------------------------------------------
revoke all on function public.jornada_costurada(uuid, date) from public, anon, authenticated;
revoke all on function public.cabe_na_jornada(uuid, timestamptz, timestamptz) from public, anon, authenticated;
revoke all on function public.ha_bloqueio(uuid, timestamptz, timestamptz) from public, anon, authenticated;
revoke all on function public.ha_choque(uuid, timestamptz, timestamptz, uuid) from public, anon, authenticated;

revoke all on function public.porque_nao_cabe(uuid, timestamptz, timestamptz, uuid) from public;
revoke all on function public.avaliar_horario(uuid, timestamptz, timestamptz, uuid) from public;
grant execute on function public.porque_nao_cabe(uuid, timestamptz, timestamptz, uuid) to authenticated;
grant execute on function public.avaliar_horario(uuid, timestamptz, timestamptz, uuid) to authenticated;

-- ###########################################################################
-- ## 15_comanda.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 15: as travas do dinheiro (Fase 2A)
--
-- ── O QUE A AUDITORIA MEDIU, E QUE ESTE ARQUIVO FECHA ──────────────────────
-- Três sondagens rodadas no banco antes de escrever qualquer coisa aqui, e as
-- três confirmaram o defeito:
--
--   · dois `insert` de comanda com o MESMO agendamento → aceitos
--   · R$ 500,00 de pagamento numa comanda de R$ 100,00 → aceito
--   · desconto de R$ 300,00 num subtotal de R$ 100,00 → total de −R$ 200,00
--
-- Os três já estavam conferidos na tela. Nenhum estava conferido no banco.
--
-- ── POR QUE GATILHO, E NÃO FUNÇÃO ─────────────────────────────────────────
-- O painel escreve DIRETO em `comandas`, `comanda_itens` e `pagamentos` pelo
-- PostgREST — `Dados.subir()` manda INSERT e PATCH, sem função no meio.
--
-- Regra de dinheiro escrita como função seria regra que o painel não chama, e
-- portanto regra que não existe. É a mesma lição da Fase 1, quando a jornada
-- de trabalho vivia só num aviso de tela: o que não está no gatilho não vale.
--
-- ── O QUE ESTE ARQUIVO NÃO FAZ ────────────────────────────────────────────
-- Não cria caixa, não cria estorno, não muda a regra de comissão. Caixa e
-- estorno são a 2B; a comissão sobre líquido é a 2D, e ela mexe em dinheiro
-- já apurado — precisa de data de corte, não de um `update`.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 0) DINHEIRO ESCRITO EM PORTUGUÊS
--
-- ⚠ ISTO NÃO É ENFEITE, E CUSTOU UMA VOLTA PARA DESCOBRIR.
-- A primeira versão usava `to_char(v, 'FM999G999D00')`. O `G` (separador de
-- milhar) e o `D` (separador decimal) seguem o `lc_numeric` DO SERVIDOR — e
-- num Postgres com locale C eles saem como `1,234.56`, à americana. A
-- recepção leria "o desconto (300.00)" e o teste, que esperava vírgula,
-- reprovou.
--
-- O `.` e o `,` escritos direto no molde são literais, e não olham locale
-- nenhum. Daí a troca em três passos: o resultado é o mesmo em qualquer
-- instalação, esteja ela configurada como estiver.
-- ---------------------------------------------------------------------------
create or replace function public.reais(v numeric)
returns text language sql immutable set search_path = public as $$
  select 'R$ ' || replace(replace(replace(
           to_char(coalesce(v, 0), 'FM999,999,990.00'),
           '.', '|'), ',', '.'), '|', ',')
$$;

-- ---------------------------------------------------------------------------
-- 1) UM ATENDIMENTO POR AGENDAMENTO
--
-- A tela já procurava a comanda existente antes de criar. Só que procurar em
-- `bd.comandas` é procurar na memória de UM navegador: duplo clique, duas
-- abas, ou a recepção e o profissional ao mesmo tempo, e nascem duas comandas
-- para a mesma cliente — com o atendimento cobrado duas vezes.
--
-- O índice é PARCIAL de propósito, em duas dimensões:
--
--   `agendamento_id is not null`  a comanda de balcão, sem agendamento, não
--                                 disputa com ninguém — e pode haver quantas
--                                 o dia tiver
--   `status <> 'cancelada'`       cancelar uma comanda aberta por engano tem
--                                 que liberar o agendamento para abrir outra;
--                                 sem isto, o engano trancaria a cliente para
--                                 sempre
-- ---------------------------------------------------------------------------
/* ⚠ ANTES DO ÍNDICE, DESEMPATAR O QUE JÁ ESTÁ GRAVADO.

   Índice único não nasce em cima de dado que já o viola: o `create` falha
   com "could not create unique index", e num arquivo colado de uma vez isso
   é pior do que parece. Tudo que vem ANTES desta linha já rodou e ficou; o
   que vem DEPOIS — a vista nova, as travas do desconto, o gatilho que
   impede pagar mais do que se deve — não roda. O restaurante fica com meia
   instalação e uma mensagem em inglês sobre índice.

   E não é hipótese: enquanto o painel criava item e pagamento sem `id`, o
   `Dados.subir()` apagava e reinseria a comanda a cada gravação, e a tela
   abria outra quando não achava a do atendimento. Duas comandas no mesmo
   atendimento é exatamente o rastro que aquele defeito deixava.

   ── POR QUE DESLIGAR, E NÃO APAGAR NEM CANCELAR ──────────────────────────
   Estas linhas têm dinheiro dentro. Apagar tira faturamento do mês que já
   foi fechado e conferido. Cancelar é quase tão ruim: comanda cancelada sai
   do relatório, então o mês encolhe sozinho e ninguém sabe por quê.

   Desligar do atendimento (`agendamento_id = null`) não perde nada: a
   comanda continua existindo, com os itens, os pagamentos e o valor, e
   continua contando no relatório. Só deixa de estar amarrada àquele
   atendimento — que é a única coisa que o índice exige.

   Fica a do meio: a que tem mais pagamento, depois a que tem mais item,
   depois a mais antiga. A ordem é determinística de propósito — colar duas
   vezes tem que dar no mesmo, e `ties` resolvidos por `id` garantem isso. */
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

-- ---------------------------------------------------------------------------
-- 2) O ACRÉSCIMO
--
-- Existia desconto e não existia o contrário. Taxa de urgência, domingo,
-- atendimento em casa: o restaurante cobra a mais e não tinha onde lançar — ia como
-- item inventado, e aí entrava na comissão de alguém sem ser serviço.
-- ---------------------------------------------------------------------------
alter table public.comandas
  add column if not exists acrescimo numeric(10,2) not null default 0
    check (acrescimo >= 0);

comment on column public.comandas.acrescimo is
  'Taxa de urgência, domingo, deslocamento. Entra no total e NÃO gera comissão.';

-- ---------------------------------------------------------------------------
-- 3) A VISTA, REFEITA COM ACRÉSCIMO E COM A SITUAÇÃO DO PAGAMENTO
--
-- ⚠ SITUAÇÃO DE PAGAMENTO É DERIVADA, NÃO GUARDADA.
-- Uma coluna `status_pagamento` gravada precisaria ser atualizada a cada
-- pagamento inserido, removido, e a cada item que entra ou sai da comanda.
-- Toda coluna que precisa ser lembrada é uma coluna que um dia fica velha —
-- e "pago" gravado numa comanda que ninguém pagou é o pior tipo de mentira
-- que este sistema pode contar.
--
-- Calculada na vista, ela não tem como divergir: é sempre a soma de agora.
--
-- `security_invoker = true` continua OBRIGATÓRIO. Sem isso a vista roda com
-- os poderes de quem a criou e passa por cima do RLS das tabelas de baixo —
-- qualquer pessoa logada leria o faturamento de todos os restaurantes.
-- ---------------------------------------------------------------------------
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
         -- Calculado, e não lido de `i.comissao_valor`: o 16_comissao.sql
         -- remove aquela coluna e refaz esta vista. Lendo a coluna, a
         -- segunda colagem do arquivo morreria aqui — o 15 roda antes do
         -- 16, e a coluna já não existe.
         coalesce(sum(round(i.qtd * i.preco_unit * i.comissao_pct / 100, 2)), 0)
                                                                  as comissao_total,
         coalesce((select sum(p.valor) from public.pagamentos p
                    where p.comanda_id = c.id), 0)                as pago,
         -- O que ainda falta receber. Negativo significa troco a devolver.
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

-- ---------------------------------------------------------------------------
-- 4) O TOTAL NUNCA É NEGATIVO
--
-- Medido: subtotal de R$ 100,00 com desconto de R$ 300,00 dava −R$ 200,00 — e
-- entrava SOMANDO no faturamento do mês, porque o relatório soma o total.
--
-- ⚠ A CONFERÊNCIA VALE NOS DOIS SENTIDOS, E É POR ISSO QUE SÃO DOIS GATILHOS.
-- Conferir só ao mudar o desconto deixaria o caminho de trás aberto: põe
-- R$ 100 de desconto numa comanda de R$ 100, depois APAGA o item — e o
-- subtotal cai para zero com o desconto de pé. O mesmo buraco, entrando pela
-- porta dos fundos.
-- ---------------------------------------------------------------------------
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
  -- No DELETE o que interessa é a comanda de onde o item SAIU.
  perform public.conferir_desconto(coalesce(new.comanda_id, old.comanda_id));
  return coalesce(new, old);
end $$;

/* ⚠ `deferrable INITIALLY IMMEDIATE`, e a diferença entre as duas palavras
   custou uma volta.

   A primeira versão era `initially deferred`: a conferência só rodava no
   COMMIT. Parecia mais seguro — deixaria uma transação inserir a comanda com
   desconto e os itens em qualquer ordem. Só que o painel não faz isso: o
   `Dados.subir()` grava a comanda com desconto ZERO e os itens depois, e o
   desconto só é alterado num PATCH sozinho, quando os itens já existem.

   O que `deferred` trouxe de concreto foi o erro aparecendo longe da causa —
   no fim da transação, sem dizer qual comando o provocou. E o teste nem
   conseguia enxergá-lo, porque `recusado()` retorna antes do commit.

   `deferrable` fica: quem precisar de uma ordem diferente pede
   `set constraints tg_comanda_desconto deferred` dentro da própria
   transação. O padrão é conferir na hora, junto do comando que errou. */
/* ⚠ E SÓ NO UPDATE, NÃO NO INSERT.
   No instante em que a comanda nasce, os itens dela ainda não existem — a
   chave estrangeira aponta do item para a comanda, então é impossível que
   existam. Conferir ali seria recusar toda comanda criada já com desconto,
   que é exatamente o que aconteceu com o fixture dos relatórios.

   O buraco que isso deixaria — nascer com desconto de R$ 300 e subtotal zero
   — é fechado pelo gatilho do ITEM logo abaixo: no momento em que o primeiro
   item entra, a conta é refeita e o desconto grande é recusado ali. E uma
   comanda sem item nenhum não fecha (seção 7), então nunca vira faturamento. */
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

-- ---------------------------------------------------------------------------
-- 5) NÃO SE RECEBE MAIS DO QUE A CONTA
--
-- Medido: R$ 500,00 lançados numa comanda de R$ 100,00, aceitos sem reclamar.
-- Um zero a mais na digitação vira R$ 400,00 de faturamento que nunca entrou
-- — e o dono só descobre fechando o caixa e não batendo.
--
-- ⚠ E POR QUE ISTO SÓ VALE NA DIREÇÃO DO PAGAMENTO.
-- O caminho contrário — receber R$ 100 e depois tirar um item, deixando a
-- conta em R$ 50 — é TROCO, uma situação de balcão de verdade. Recusar
-- prenderia a recepção: ela não conseguiria corrigir um item lançado errado
-- numa comanda já paga. Então isso passa, e a vista mostra `falta` negativo,
-- que é o troco a devolver.
-- ---------------------------------------------------------------------------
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

  -- Um centavo de folga: dinheiro tem arredondamento, e recusar por
  -- 0,001 seria recusar o pagamento certo.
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

-- ---------------------------------------------------------------------------
-- 6) COMANDA FECHADA NÃO SE MEXE
--
-- Fechar é o que transforma atendimento em faturamento — é a data de
-- fechamento que diz de que mês é o dinheiro. Deixar item entrar depois faz o
-- mês mudar de valor sozinho, dias depois de o dono ter conferido.
--
-- O caminho para corrigir existe e é explícito: reabrir. A tela já faz isso,
-- e já restringe reabrir comanda de outro dia a quem administra o restaurante.
-- ---------------------------------------------------------------------------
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

/* E o desconto e o acréscimo da própria comanda fechada.

   ⚠ Repare que a trava olha o status ANTIGO e o NOVO. Bloquear por
   `old.status = 'fechada'` sozinho impediria de REABRIR — que é justamente o
   caminho legítimo de correção. O que não pode é mudar valor com ela fechada
   dos dois lados. */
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

-- ---------------------------------------------------------------------------
-- 7) FECHAR EXIGE A CONTA PAGA
--
-- A tela já pedia isso — foi o botão que nasceu junto com os relatórios. Mas
-- pedir na tela é pedir por favor: quem chama a API direto fecha do mesmo
-- jeito, e a comanda entra no faturamento do mês sem o dinheiro ter entrado.
--
-- Zero item também não fecha: comanda vazia fechada é atendimento que sumiu
-- do relatório sem ninguém notar.
-- ---------------------------------------------------------------------------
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

  -- A hora do fechamento é o que decide de que mês é o dinheiro. Se a tela
  -- esqueceu de mandar, o banco carimba.
  if new.fechada_em is null then new.fechada_em := now(); end if;

  return new;
end $$;

drop trigger if exists tg_fechar_comanda on public.comandas;
create trigger tg_fechar_comanda
  before update of status on public.comandas
  for each row execute function public.tg_fechar_comanda();

-- ---------------------------------------------------------------------------
-- 8) Quem pode chamar
--
-- Os auxiliares das travas rodam DENTRO dos gatilhos, com os poderes de quem
-- os criou. Ninguém precisa alcançá-los de fora, e deixar aberto seria dar a
-- qualquer sessão uma porta para ler valor de comanda alheia pelo id.
--
-- `reais()` fica aberta: ela só formata um número, e a tela usa a mesma
-- grafia nas mensagens que monta.
-- ---------------------------------------------------------------------------
revoke all on function public.conferir_desconto(uuid) from public, anon, authenticated;
revoke all on function public.reais(numeric) from public;
grant execute on function public.reais(numeric) to anon, authenticated;

-- ###########################################################################
-- ## 16_comissao.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 16: a comissão passa a ser do banco
--
-- ── O DEFEITO QUE ESTE ARQUIVO EXISTE PARA CONSERTAR ───────────────────────
-- A comissão de cada item da comanda vinha PRONTA do navegador. O `app.html`
-- fazia o `coalesce(servico.comissaoPct, profissional.comissaoPct)` em
-- JavaScript e mandava o número; o banco gravava o que chegasse.
--
-- Medido contra um banco de verdade, antes de escrever uma linha disto:
-- serviço cadastrado com 40% de comissão, item inserido dizendo 100%, e o
-- banco aceitou — R$ 100 de venda, R$ 100 de comissão.
--
--    descricao | preco_unit | comissao_pct | comissao_valor
--    Corte     |     100.00 |       100.00 |         100.00
--
-- O que torna isso indefensável é que a MESMA regra já era aplicada no banco
-- pelo outro caminho: quando a cliente marca pelo link, o `agendar()` resolve
-- `coalesce(sv.comissao_pct, pr.comissao_pct, 0)` dentro do Postgres. Duas
-- portas para a mesma regra, uma trancada e outra encostada — o mesmo padrão
-- que já produziu quase todo defeito sério deste projeto.
--
-- ── O QUE MUDA, E POR QUE ASSIM ────────────────────────────────────────────
-- 1. A TAXA é resolvida pelo banco e CONGELADA no item.
-- 2. O VALOR é DERIVADO da taxa congelada — não guardado.
--
-- A segunda metade é o que impede o relatório de um mês fechado de mudar
-- sozinho. Se o valor fosse recalculado ao vivo a partir do cadastro, mudar
-- a comissão de um serviço em dezembro reescreveria o faturamento de março.
-- Se a taxa fica no item, o valor é função de coisas que já não mudam mais:
-- a taxa daquele dia, o preço daquele dia, o desconto daquela comanda.
--
-- Determinístico e impossível de divergir, porque só existe UM lugar que
-- calcula: a vista `comanda_itens_calculados`. O relatório lê dela, a vista
-- de totais lê dela, a tela lê dela.
--
-- ── A ESCADA DA COMISSÃO ───────────────────────────────────────────────────
-- Ganha o primeiro degrau que DIZ ALGUMA COISA:
--
--   1. o par serviço+profissional   "a escova da Ana paga 60%"
--   2. o serviço (ou o produto)     "toda escova paga 50%"
--   3. o profissional               "a Ana paga 40% no que fizer"
--   4. nada                         zero
--
-- Cada degrau pode falar em PORCENTAGEM, em VALOR FIXO, ou nos dois — R$ 5
-- por unidade vendida mais 10% do preço é um arranjo comum em produto.
--
-- "Diz alguma coisa" é ter `comissao_pct` OU `comissao_fixa` não nulo. Um
-- degrau que diz `0` está dizendo zero de propósito, e ganha do degrau de
-- baixo: é assim que se combina "a Ana ganha 40% em tudo, MENOS na escova".
--
-- ⚠ `produtos.comissao_pct` é `not null default 0`, diferente de
-- `servicos.comissao_pct`, que é nulo para herdar. Então produto nunca herda
-- do profissional: a comissão do produto é do produto. Não é descuido, é o
-- que já estava valendo — mudar para nulo transformaria "0%" em "herda" em
-- todo restaurante que já usa, e ninguém pediu isso.
--
-- ── BRUTO OU LÍQUIDO, COM DATA DE CORTE ────────────────────────────────────
-- `comissao_sobre` é do RESTAURANTE, mas fica CONGELADO NA COMANDA quando ela
-- abre. Sem isso, virar a chave hoje mudaria a comissão de toda comanda
-- ainda aberta — e a de qualquer mês que fosse reaberto.
--
-- `comissao_regra_desde` é a data de corte: a regra nova vale para comanda
-- aberta a partir dela. Antes disso, bruto, que é como sempre foi. A data
-- existe para a mudança ter um começo declarado, e não "o dia em que
-- alguém mexeu no ajuste".
--
-- O acréscimo NÃO entra na comissão, no bruto nem no líquido: taxa de
-- domingo é do restaurante, não é serviço de ninguém.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) ONDE A COMISSÃO PODE SER DITA
-- ---------------------------------------------------------------------------

-- O par serviço+profissional. A tabela já existia para preço e duração
-- diferentes por pessoa; comissão é a terceira coisa que varia pelo par.
--
-- ⚠ E ela ganha um `id`, que não é enfeite: o `Dados.subir()` do painel
-- compara as linhas por `id`, e sem essa coluna TODAS viram a chave
-- `undefined` — a segunda sobrescreve a primeira e sobe uma só, sem erro
-- nenhum. Medido antes de existir tela que escrevesse aqui: dois pares
-- pedidos, um gravado, silêncio.
--
-- A chave primária continua sendo o PAR; o `id` é só o endereço que a
-- sincronização precisa para saber de que linha está falando.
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

-- No item, a taxa congelada. `comissao_pct` já existia; a fixa é nova.
alter table public.comanda_itens
  add column if not exists comissao_fixa numeric(10,2) not null default 0
    check (comissao_fixa >= 0);

comment on column public.comanda_itens.comissao_pct is
  'Congelada pelo gatilho no lançamento. NÃO é o que o navegador mandou.';
comment on column public.comanda_itens.comissao_fixa is
  'Por unidade: 2 itens a R$ 5 fixos = R$ 10. Congelada junto com a pct.';

-- A regra do restaurante, e desde quando.
alter table public.saloes
  add column if not exists comissao_sobre text not null default 'bruto'
    check (comissao_sobre in ('bruto','liquido'));
alter table public.saloes
  add column if not exists comissao_regra_desde date;

comment on column public.saloes.comissao_regra_desde is
  'A regra vale para comanda aberta a partir daqui. Nulo = nunca virou.';

-- E a regra congelada na comanda, no dia em que ela abriu.
alter table public.comandas
  add column if not exists comissao_sobre text not null default 'bruto'
    check (comissao_sobre in ('bruto','liquido'));

-- ---------------------------------------------------------------------------
-- 2) A ESCADA
-- ---------------------------------------------------------------------------
-- Devolve a taxa que vale para este item. É `stable`, não `volatile`: só lê.
--
-- Não recebe nada do navegador além de QUEM e O QUÊ — o resto sai do
-- cadastro. É essa assinatura que faz a regra ser inegociável: não há
-- parâmetro por onde passar uma taxa.
create or replace function public.comissao_de(
  p_tipo text, p_servico uuid, p_produto uuid, p_profissional uuid,
  out pct numeric, out fixa numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  -- 1) o par
  if p_tipo = 'servico' and p_servico is not null and p_profissional is not null then
    select sp.comissao_pct, sp.comissao_fixa into pct, fixa
      from public.servicos_profissionais sp
     where sp.servico_id = p_servico and sp.profissional_id = p_profissional
       and (sp.comissao_pct is not null or sp.comissao_fixa is not null);
    if found then
      return;
    end if;
  end if;

  -- 2) o catálogo
  if p_tipo = 'servico' and p_servico is not null then
    select sv.comissao_pct, sv.comissao_fixa into pct, fixa
      from public.servicos sv
     where sv.id = p_servico
       and (sv.comissao_pct is not null or sv.comissao_fixa is not null);
    if found then
      return;
    end if;
  elsif p_tipo = 'produto' and p_produto is not null then
    -- Produto sempre diz alguma coisa: `comissao_pct` é not null aqui.
    select pd.comissao_pct, pd.comissao_fixa into pct, fixa
      from public.produtos pd
     where pd.id = p_produto;
    if found then
      return;
    end if;
  end if;

  -- 3) a pessoa
  if p_profissional is not null then
    select pr.comissao_pct, pr.comissao_fixa into pct, fixa
      from public.profissionais pr
     where pr.id = p_profissional;
    if found then
      return;
    end if;
  end if;

  -- 4) ninguém disse nada
  pct := 0; fixa := 0;
end $$;

comment on function public.comissao_de(text, uuid, uuid, uuid) is
  'A escada: par, catálogo, pessoa, zero. Não aceita taxa por parâmetro.';

/* ⚠ Fechada para todo mundo. Quem chama é o gatilho que congela a taxa na
   comanda, logo abaixo — e ele É `security definer`. Conferido, não suposto:
   supor isso sobre um gatilho já quebrou a comanda em produção uma vez.

   Sem este revoke ela ficava aberta ao `anon`, e o caminho era curto: a
   vitrine pública entrega o id do serviço e o do profissional, e com os dois
   a `comissao_de` devolvia o percentual. Medido — `{"pct":"60.00"}` de um
   restaurante alheio, sem login.

   Não é dado pessoal: é o acordo interno do restaurante com quem trabalha nele.
   Serve para um concorrente montar proposta para o profissional, ou para o
   profissional descobrir quanto o colega ganha. */
revoke all on function public.comissao_de(text, uuid, uuid, uuid)
  from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3) O GATILHO QUE CONGELA A TAXA
-- ---------------------------------------------------------------------------
-- ⚠ Ele IGNORA o que veio no INSERT. De propósito.
--
-- A tentação era conferir e recusar quando divergisse. Seria pior: a tela
-- que hoje manda a taxa continuaria mandando, e qualquer diferença de
-- arredondamento entre o JavaScript e o Postgres viraria um erro na cara da
-- recepção no meio do atendimento. Sobrescrever não tem esse risco e fecha
-- a porta do mesmo jeito.
--
-- Só recalcula quando algo que MUDA a taxa muda: o serviço, o produto ou
-- quem executou. Editar a quantidade de um item não pode reabrir a taxa —
-- se o cadastro tiver mudado no meio, o item sairia com uma comissão que
-- não é a do dia em que foi lançado.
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
    -- Nada que mexa na taxa mudou: preserva a congelada.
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

-- ---------------------------------------------------------------------------
-- 4) O GATILHO QUE CONGELA A REGRA NA COMANDA
-- ---------------------------------------------------------------------------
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

  -- Sem data de corte, a regra nova não vale para ninguém: virar a chave e
  -- esquecer a data não pode mudar comissão às escondidas.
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

-- ---------------------------------------------------------------------------
-- 5) O ÚNICO LUGAR QUE CALCULA COMISSÃO
-- ---------------------------------------------------------------------------
-- `comissao_valor` era uma coluna GERADA E GUARDADA:
--
--     generated always as (round(qtd * preco_unit * comissao_pct / 100, 2))
--
-- Coluna gerada só enxerga a PRÓPRIA LINHA. Comissão sobre líquido precisa
-- do desconto da comanda e do subtotal dela — que estão noutras linhas — e
-- por isso a coluna gerada não tinha como existir junto com esta regra.
--
-- Vira vista. E a vista consegue ser a única, porque tudo que ela lê já
-- está congelado: a taxa no item, a regra na comanda, o preço no item, o
-- desconto na comanda. Mudar o cadastro amanhã não mexe em nada disto.
--
-- ⚠ Rateio com centavo: o desconto é dividido entre os itens na proporção
-- do valor de cada um, e a soma dos rateios arredondados pode ficar um
-- centavo longe do desconto total. Para comissão isso é aceitável e está
-- dito aqui para ninguém "consertar" depois achando que é defeito.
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

-- ---------------------------------------------------------------------------
-- 6) A VISTA DE TOTAIS, REFEITA SOBRE A DE CIMA
-- ---------------------------------------------------------------------------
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
         /* ⚠ O VOCABULÁRIO É O MESMO DE ANTES, palavra por palavra.

            Ao refazer esta vista eu escrevi 'paga', 'fechada', 'em aberto'.
            Parecia melhor português e era mudança gratuita: o
            `comanda.test.sql` reprovou com «esperava "pago", veio "paga"»,
            e estava certo — a tela mapeia estes valores em
            `{parcial:[...], pago:[...]}`, e renomear aqui apagaria a cor do
            cartão da comanda sem ninguém ligar uma coisa à outra.

            Este arquivo mexe em COMISSÃO. Trocar nome de estado de pagamento
            de carona é como se corrige uma coisa e se quebra outra. */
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

-- ###########################################################################
-- ## 17_caixa.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 17: o caixa do dia, e o estorno
--
-- ── O QUE FALTAVA ─────────────────────────────────────────────────────────
-- Havia pagamento e não havia GAVETA. O sistema sabia que a cliente pagou
-- R$ 50 em dinheiro e não sabia responder a única pergunta que a recepção
-- faz no fim do dia: "quanto tem que ter aqui dentro?"
--
-- E não havia como desfazer. Pagamento lançado errado — R$ 50 no débito que
-- foram em dinheiro, o valor digitado com um zero a mais — só saía apagando
-- a linha, o que some com o rastro: some o erro, some quem errou, e some a
-- razão de a gaveta não bater.
--
-- ── AS DUAS COISAS SÃO A MESMA COISA ──────────────────────────────────────
-- Estão no mesmo arquivo porque a conferência da gaveta é justamente o que
-- torna o estorno necessário: o caixa não bate, e aí se descobre o
-- pagamento errado. Um sem o outro deixa a recepção com um problema e sem a
-- ferramenta.
--
-- ── POR QUE O ESTORNO EXIGE A COMANDA ABERTA ──────────────────────────────
-- Estornar uma comanda FECHADA a deixaria fechada e com saldo a receber —
-- dois fatos que se contradizem, e que a tela teria de exibir juntos.
--
-- Reabrir sozinha seria pior: `fechada_em` viraria nulo, e a venda sairia do
-- mês em que aconteceu sem entrar em nenhum outro. Um relatório já conferido
-- encolheria, e ninguém saberia por quê.
--
-- Então o estorno não reabre nada: ele EXIGE que a comanda já esteja aberta.
-- Reabrir é um gesto que já existe, é deliberado, e quem o faz sabe que está
-- mexendo num fechamento. A ordem fica: reabrir, estornar, corrigir, fechar.
--
-- ── O QUE CONTA NA GAVETA ─────────────────────────────────────────────────
-- Só DINHEIRO. Cartão e Pix não estão na gaveta — conferir a gaveta contra o
-- total recebido faria a recepção procurar a tarde inteira uma diferença que
-- é só a maquininha. Os outros meios aparecem no fechamento como informação,
-- separados, sem entrar na conta do que se conta à mão.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O CAIXA
-- ---------------------------------------------------------------------------
create table if not exists public.caixas (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,

  aberto_em     timestamptz not null default now(),
  aberto_por    uuid references public.perfis(id) on delete set null,
  -- O troco que fica na gaveta de um dia para o outro.
  valor_abertura numeric(10,2) not null default 0 check (valor_abertura >= 0),

  fechado_em    timestamptz,
  fechado_por   uuid references public.perfis(id) on delete set null,
  -- O que foi CONTADO à mão no fim do dia. Nulo enquanto aberto.
  valor_contado numeric(10,2) check (valor_contado >= 0),

  observacao    text,

  -- Fechado tem que ter as três coisas juntas, ou nenhuma.
  check ( (fechado_em is null and valor_contado is null)
       or (fechado_em is not null and valor_contado is not null) )
);

create index if not exists ix_caixa_salao
  on public.caixas(salao_id, aberto_em desc);

/* ⚠ UM CAIXA ABERTO POR RESTAURANTE, e o índice é quem garante.

   Conferir com `select ... where fechado_em is null` antes de inserir não
   garante nada: duas recepções abrindo ao mesmo tempo passam as duas pela
   conferência antes de qualquer uma gravar. O dinheiro do dia se dividiria
   entre dois caixas, e a gaveta não bateria em nenhum dos dois — com os dois
   "corretos" pela conta deles.

   Índice único parcial não tem essa brecha: quem chega em segundo lugar
   esbarra no banco. */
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

-- Quem atende NÃO enxerga o caixa: é dinheiro do restaurante inteiro, e a Fase 2
-- pede que profissional não veja informação financeira global.
revoke all on public.caixas from anon;
grant select, insert, update on public.caixas to authenticated;

-- Abrir caixa é do Básico para cima (22_cotas, exigir_recurso).
create or replace function public.tg_caixa_do_plano() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.exigir_recurso(new.salao_id, 'caixa', 'O caixa');
  return new;
end $$;
drop trigger if exists tg_caixa_do_plano on public.caixas;
create trigger tg_caixa_do_plano before insert on public.caixas
  for each row execute function public.tg_caixa_do_plano();

-- ---------------------------------------------------------------------------
-- 2) SANGRIA E SUPRIMENTO
-- ---------------------------------------------------------------------------
-- Sangria: dinheiro que SAI da gaveta sem ser troco (levar ao banco, pagar o
-- entregador). Suprimento: dinheiro que ENTRA sem ser venda (trazer troco).
--
-- `motivo` é obrigatório, e não é burocracia: uma sangria sem motivo é
-- indistinguível de um desfalque na hora de conferir, três dias depois.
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

-- Movimento em caixa já fechado reescreveria uma conferência assinada.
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

-- ---------------------------------------------------------------------------
-- 3) O PAGAMENTO SABE EM QUAL CAIXA CAIU
-- ---------------------------------------------------------------------------
-- Sem esta coluna, "quanto entrou hoje em dinheiro" só poderia ser respondido
-- por intervalo de horas — e um caixa que vira a madrugada, ou dois turnos no
-- mesmo dia, dariam a resposta errada.
alter table public.pagamentos
  add column if not exists caixa_id uuid
  references public.caixas(id) on delete set null;

create index if not exists ix_pgto_caixa on public.pagamentos(caixa_id);

-- Preenchido pelo BANCO, com o caixa que estiver aberto. A tela não escolhe:
-- deixar a tela mandar o caixa é deixar um pagamento cair no caixa de ontem
-- por causa de uma aba que ficou aberta.
create or replace function public.tg_pagamento_caixa() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_salao uuid;
begin
  if new.caixa_id is not null then
    -- Já veio escolhido (importação, correção): respeita, mas não inventa.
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

-- ---------------------------------------------------------------------------
-- 4) O ESTORNO
-- ---------------------------------------------------------------------------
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

/* ⚠ O ESTORNO SAI DA GAVETA DE HOJE, NÃO DA DO DIA DO PAGAMENTO.

   A conferência descontava o estorno no caixa onde o PAGAMENTO caiu. Com o
   pagamento de ontem estornado hoje, o caixa de ontem — já contado e fechado
   com diferença zero — passava a mostrar "sobra de R$ 100", e o de hoje
   esperava R$ 100 que tinham saído da gaveta. Um caixa fechado mudando
   sozinho, e o de hoje acusando falta. Achado pelo caça-bug.

   Agora o estorno guarda o caixa ABERTO na hora em que foi feito (o gatilho
   preenche). O que já existia fica no caixa do pagamento, que era como já
   estava sendo contado — nada muda no que foi fechado antes. */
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
-- Sem UPDATE e sem DELETE de propósito: estorno é registro do que aconteceu.
-- Corrigir um estorno errado é lançar o pagamento de novo, não apagar a
-- linha — apagar sumiria com o rastro, que é exatamente o que o estorno
-- existe para preservar.
grant select, insert on public.estornos to authenticated;

/* As três travas do estorno, num gatilho só.

   Elas moram aqui, e não na tela, pelo mesmo motivo de sempre neste
   projeto: regra de dinheiro que não está num gatilho é regra que não
   existe. A recepção alcança a tabela `estornos` direto pelo PostgREST. */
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

  -- 1) o restaurante do estorno é o da comanda, e não o que a tela disser
  new.salao_id := v_salao;

  -- 1b) a gaveta de onde o dinheiro sai é a ABERTA agora; sem caixa aberto,
  --     fica no do pagamento (era como contava antes). A tela não escolhe.
  select k.id into new.caixa_id
    from public.caixas k
   where k.salao_id = v_salao and k.fechado_em is null
   limit 1;
  if new.caixa_id is null then new.caixa_id := v_caixa; end if;

  -- 2) comanda fechada não estorna. Ver o cabeçalho: estornar sem reabrir
  --    deixaria a comanda fechada e devendo ao mesmo tempo.
  if v_status = 'fechada' then
    raise exception 'Reabra a comanda antes de estornar este pagamento.'
      using errcode = 'check_violation';
  end if;
  if v_status = 'cancelada' then
    raise exception 'Esta comanda foi cancelada.' using errcode = 'check_violation';
  end if;

  -- 3) não se estorna mais do que se recebeu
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

-- ---------------------------------------------------------------------------
-- 5) O QUE JÁ FOI PAGO PASSA A DESCONTAR O QUE FOI ESTORNADO
-- ---------------------------------------------------------------------------
-- Sem isto, uma comanda estornada continuaria "paga" e fecharia de novo sem
-- ninguém receber nada — o estorno seria enfeite.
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
                      -- `pago` já é LÍQUIDO de estorno: é o que sobrou de
                      -- verdade. Quem lê esta coluna — a trava do
                      -- fechamento, a tela, o relatório — passa a enxergar
                      -- o estorno sem precisar saber que ele existe.
                      sum(g.valor) - coalesce(sum(e.estornado), 0) as pago,
                      coalesce(sum(e.estornado), 0)                as estornado
                 from public.pagamentos g
                 left join (select x.pagamento_id, sum(x.valor) as estornado
                              from public.estornos x
                             group by x.pagamento_id) e
                        on e.pagamento_id = g.id
                group by g.comanda_id) p on p.comanda_id = c.id;

grant select on public.comandas_totais to authenticated;

-- ---------------------------------------------------------------------------
-- 5b) A TRAVA DO PAGAMENTO PRECISA ENXERGAR O ESTORNO
-- ---------------------------------------------------------------------------
-- `tg_pagamento_cabe` nasceu na Fase 2A somando `pagamentos.valor` cru. Com
-- o estorno existindo, essa soma passa a mentir na pior hora:
--
--   comanda de R$ 100, paga em dinheiro, valor errado
--   estorno de R$ 100
--   a recepção tenta lançar o pagamento certo  →  RECUSADO
--   "Pagamento de R$ 100,00 excede o que falta nesta comanda: R$ 0,00"
--
-- A trava diria que a comanda está paga por uma soma que já não é verdade, e
-- travaria justamente a correção que o estorno existe para permitir. O
-- estorno viraria um beco sem saída.
--
-- Foi o `caixa.test.sql` que pegou, na seção que lança o pagamento novo
-- depois de estornar — e não numa seção sobre a trava, três arquivos longe
-- da causa.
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

-- ---------------------------------------------------------------------------
-- 6) A CONFERÊNCIA DA GAVETA
-- ---------------------------------------------------------------------------
-- Devolve tudo o que o fechamento precisa mostrar, num jsonb só: o esperado
-- em dinheiro, o que veio por cada meio, os movimentos, e — quando já
-- fechado — a diferença entre o contado e o esperado.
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

  -- Só dinheiro entra na conta da gaveta, e já descontado o que foi
  -- estornado DESTA gaveta: devolver R$ 50 hoje tira R$ 50 da de hoje, mesmo
  -- que o pagamento tenha entrado ontem (ver o `caixa_id` do estorno).
  select (select coalesce(sum(g.valor), 0) from public.pagamentos g
           where g.caixa_id = p_caixa and g.forma = 'dinheiro')
       - (select coalesce(sum(x.valor), 0) from public.estornos x
            join public.pagamentos g on g.id = x.pagamento_id
           where coalesce(x.caixa_id, g.caixa_id) = p_caixa and g.forma = 'dinheiro')
       -- A parcela do crediário paga em dinheiro neste caixa (47_crediario).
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
    -- Positivo: sobrou na gaveta. Negativo: faltou.
    'diferenca',     case when k.valor_contado is null then null
                          else round(k.valor_contado - v_esperado, 2) end,
    -- Os outros meios NÃO entram no esperado, e aparecem à parte para a
    -- recepção conferir com a maquininha sem confundir com a gaveta.
    'outrosMeios', coalesce((
      select jsonb_agg(jsonb_build_object('forma', y.forma, 'valor', y.valor)
                       order by y.valor desc)
        from (select z.forma, round(sum(z.valor), 2) as valor
                from (select g.forma, g.valor
                        from public.pagamentos g
                       -- O `crediario` não entrou em lugar nenhum: é o que a
                       -- cliente ficou devendo (47). Entra a parcela, quando paga.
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
    -- As parcelas do crediário recebidas neste caixa (já somadas acima).
    'crediarioRecebido', (select coalesce(sum(r.valor), 0) from public.crediario_recebimentos r
                           where r.caixa_id = p_caixa and r.desfeito_em is null)
  );
end $$;

revoke all on function public.conferir_caixa(uuid) from public, anon;
grant execute on function public.conferir_caixa(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 7) FECHAR O CAIXA
-- ---------------------------------------------------------------------------
-- Fechar é gravar o que foi CONTADO. A diferença não é gravada: ela é
-- sempre recalculada de coisas que já não mudam — o valor de abertura, os
-- pagamentos daquele caixa, os movimentos daquele caixa. Diferença guardada
-- é mais um número para ficar velho.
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

-- ###########################################################################
-- ## 18_painel.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 18: o painel do dia
--
-- ── QUE PERGUNTA ELE RESPONDE ─────────────────────────────────────────────
-- A que o dono faz ao abrir o sistema de manhã, e de novo no fim da tarde:
-- "como está hoje?". Hoje ele só tinha a agenda — que mostra horários, não
-- dinheiro — e o Relatórios, que é do MÊS e exige escolher um período.
--
-- Não é um relatório menor. É outra pergunta: o relatório olha para trás e
-- fecha contas; o painel olha para AGORA e responde o que ainda dá para
-- fazer com o dia — quem falta chegar, quanto ainda há para receber, se a
-- gaveta está aberta.
--
-- ── UMA CHAMADA SÓ, PELO MESMO MOTIVO DO RELATÓRIO ────────────────────────
-- Seis perguntas em seis chamadas seriam seis idas ao servidor para montar
-- UMA tela, e seis chances de mostrar um pedaço de hoje e outro de ontem se
-- a virada do dia acontecer no meio. Vai tudo num jsonb.
--
-- ── O DIA É O DO RESTAURANTE ────────────────────────────────────────────────────
-- Pelo `fuso` do restaurante, como no relatório. Um dono olhando o painel de outro
-- fuso veria o dia começar na hora errada, e a agenda "de hoje" traria os
-- atendimentos de ontem à noite.
--
-- ── QUEM VÊ ───────────────────────────────────────────────────────────────
-- `e_gestor`. Faturamento do dia e o que falta receber são da casa, não da
-- recepção nem de quem atende — a Fase 2 pede isso em uma linha, e é a mesma
-- trava que impede ler o dia do restaurante do vizinho trocando o uuid.
-- ===========================================================================

create or replace function public.painel_hoje(
  p_salao uuid, p_dia date default null)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_fuso  text;
  v_hoje  date;
  v_ini   timestamptz;
  v_fim   timestamptz;
  v_ini_o timestamptz;   -- ontem, para a comparação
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

  -- `p_dia` existe para o teste poder fixar o dia, e para o dono conseguir
  -- olhar ontem sem abrir o relatório. Sem ele, hoje NO FUSO DO RESTAURANTE.
  v_hoje := coalesce(p_dia, (now() at time zone v_fuso)::date);

  v_ini   := (v_hoje::timestamp) at time zone v_fuso;
  v_fim   := ((v_hoje + 1)::timestamp) at time zone v_fuso;   -- exclusivo
  v_fim_o := v_ini;
  v_ini_o := v_ini - interval '1 day';

  select k.id into v_caixa
    from public.caixas k
   where k.salao_id = p_salao and k.fechado_em is null
   limit 1;

  return jsonb_build_object(
    'dia',  v_hoje,
    'fuso', v_fuso,

    /* ── A AGENDA DE HOJE ────────────────────────────────────────────────
       Contada por `inicio`, que é quando o atendimento acontece — e não por
       quando foi marcado. Arquivado fica de fora: é o mesmo critério da
       agenda na tela, e divergir aqui faria o painel contar um atendimento
       que a agenda não mostra. */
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

    /* ── O DINHEIRO DE HOJE ──────────────────────────────────────────────
       Faturamento é o das comandas FECHADAS, pelo `fechada_em` — é o mesmo
       critério do relatório, de propósito: dois números com o mesmo nome
       contados de jeitos diferentes é o defeito mais caro que um sistema
       assim pode ter, porque os dois parecem certos.

       `aReceber` é o outro lado: o que está lançado e ainda não entrou.
       Nunca soma com o faturamento — some ao lado, com nome próprio. */
    'dinheiro', (
      select jsonb_build_object(
        'faturamento', coalesce(round(sum(t.total) filter (
                         where c.status = 'fechada'), 2), 0),
        'comandas',    count(*) filter (where c.status = 'fechada'),
        'ticket',      case when count(*) filter (where c.status = 'fechada') > 0
                            then round(sum(t.total) filter (where c.status = 'fechada')
                                       / count(*) filter (where c.status = 'fechada'), 2)
                            else 0 end,
        /* + a comissão das sessões de pacote atendidas hoje (44): não são
           comanda, mas são trabalho de hoje. */
        'comissoes',   coalesce(round(sum(t.comissao_total * public.fator_a_vista(c.id)) filter (
                         where c.status = 'fechada'), 2), 0)
                       + coalesce((select round(sum(pk.comissao), 2)
                                     from public.pacote_comissoes pk
                                    where pk.salao_id = p_salao
                                      and pk.atendida_em >= v_ini and pk.atendida_em < v_fim), 0)
                       /* + as parcelas do crediário recebidas hoje (47): a
                          comissão é conforme a cliente paga. */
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

    /* ── ONTEM, PARA SABER SE HOJE ESTÁ BOM ──────────────────────────────
       Número sozinho não diz nada: R$ 1.200 é ótimo numa terça e ruim num
       sábado. A comparação é o que transforma o número em informação. */
    'ontem', (
      select jsonb_build_object(
        'faturamento', coalesce(round(sum(t.total), 2), 0),
        'comandas',    count(*))
        from public.comandas c
        join public.comandas_totais t on t.id = c.id
       where c.salao_id = p_salao and c.status = 'fechada'
         and c.fechada_em >= v_ini_o and c.fechada_em < v_fim_o),

    /* ── A GAVETA ────────────────────────────────────────────────────────
       Só o essencial: se está aberta e quanto deveria ter. O detalhe fica
       na tela do caixa. */
    'caixa', case when v_caixa is null then null
                  else public.conferir_caixa(v_caixa) end,

    /* ── QUEM AINDA VEM ──────────────────────────────────────────────────
       Os próximos do dia, para o dono saber se pode sair para almoçar.
       Nome da cliente só para quem é gestor — e esta função já é. */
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

-- ###########################################################################
-- ## 19_teto_online.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 19: o teto do link público
--
-- ── O QUE FOI MEDIDO ──────────────────────────────────────────────────────
-- Numa bancada de pé, com SÓ a chave publicável — a mesma que está à vista no
-- config.js, e que está certa ali, porque quem protege é o RLS:
--
--     horários que o link oferece para amanhã: 45
--       telefone 11910000000: marcou 3 · "Você já tem 3 horários marcados"
--       telefone 11910000001: marcou 3 · "Você já tem 3 horários marcados"
--       telefone 11910000002: marcou 3 · "Você já tem 3 horários marcados"
--       telefone 11910000003: marcou 3 · "Você já tem 3 horários marcados"
--     marcados: 12 com 4 telefones · horários restantes: 0 (eram 45)
--
-- Quatro telefones inventados fecharam o dia inteiro de uma profissional em
-- menos de um minuto, sem login nenhum. O freio de "3 horários abertos"
-- existe e funciona — só que conta por FICHA, e a ficha nasce do telefone que
-- a pessoa digitou. Telefone novo, ficha nova, freio zerado.
--
-- ── O NÚMERO FIXO QUE EU IA ESCREVER, E POR QUE ELE NÃO SERVE ─────────────
-- A primeira versão deste arquivo era um teto de 20 marcações por restaurante por
-- dia. O teste reprovou na cara: as 12 marcações acima JÁ ERAM o dia inteiro.
-- Numa agenda de 08:00 às 20:00 com serviço de uma hora cabem doze pessoas —
-- um teto de vinte nunca chega a valer, e um teto de dez estraga o dia de um
-- restaurante movimentado.
--
-- Não existe número fixo certo, porque "o dia" tem tamanho diferente em cada
-- restaurante. O que funciona é limite que ANDA COM A AGENDA. São dois, e cada um
-- cobre o que o outro não cobre:
--
--   a reserva do balcão   o link nunca ocupa a agenda inteira de alguém
--   o freio de rajada     doze marcações em um minuto não é gente marcando
--
-- ── ISTO É CURATIVO, E É BOM DIZER ────────────────────────────────────────
-- Sem provar que o telefone é de quem digitou, dá para encarecer o estrago e
-- não dá para impedi-lo. Quem impede é o código por WhatsApp, que depende da
-- verificação na Meta. Até lá, o que estes dois limites compram é tempo: o
-- restaurante nunca amanhece com a agenda inteira tomada, e encher o mês passa a
-- exigir horas de insistência em vez de um minuto.
--
-- ── POR QUE NO `porque_nao_agenda()` E NÃO NO `agendar()` ─────────────────
-- Porque é ali que moram as regras de POLÍTICA da agenda online — o plano, os
-- dias liberados, o serviço que aceita online — e porque as DUAS pontas leem
-- a mesma função:
--
--     horarios_livres()  não oferece o horário
--     agendar()          recusa a marcação
--
-- Posto só no `agendar()`, o link continuaria oferecendo horário para recusá-
-- lo no clique. Posto aqui, o dia aparece sem vaga, que é o que a pessoa já
-- sabe ler — e o balcão continua enxergando as vagas, porque o painel escreve
-- direto na tabela e não passa por aqui.
--
-- ── O TETO É DO LINK, NUNCA DA CASA ───────────────────────────────────────
-- Um limite que pegasse no balcão deixaria a recepção sem poder anotar quem
-- ligou justamente no dia em que a internet mandou gente demais — o contrário
-- do que se quer.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) A RESERVA DO BALCÃO
--
-- Quanto da jornada de um profissional, num dia, o link pode ocupar. O resto
-- fica guardado para quem liga, para quem entra na loja e para o encaixe.
--
-- 70% é o padrão porque deixa a conta redonda para o dono: de dez cadeiras, o
-- link marca sete e três ficam com a casa. Quem trabalha só com marcação pela
-- internet põe 100 e desliga a reserva — aí quem protege é o freio de rajada
-- lá embaixo, sozinho.
--
-- Mesma forma do `dias_liberados()`: mora no `cfg`, tem padrão, e é aparado
-- nas duas pontas.
-- ---------------------------------------------------------------------------
create or replace function public.teto_online_pct(p_salao uuid)
returns int language sql stable set search_path = public as $$
  select greatest(10, least(100,
    coalesce((select (cfg->>'tetoOnlinePct')::int from public.saloes
               where id = p_salao and cfg->>'tetoOnlinePct' ~ '^[0-9]+$'), 70)))
$$;

-- ---------------------------------------------------------------------------
-- 2) O FREIO DE RAJADA
--
-- Quantas pessoas DESCONHECIDAS o link aceita, no restaurante inteiro, em dez
-- minutos.
--
-- ⚠ O "desconhecidas" não é enfeite, e custou uma reprova para aparecer.
--
-- A primeira versão contava toda marcação online da janela, com teto de
-- cinco. Um teste de auditoria — que exercita a geometria da agenda marcando
-- vários horários seguidos — reprovou inteiro com "congestionada". E aquilo
-- não era um defeito do teste: era o retrato de uma coisa que acontece de
-- verdade no restaurante. O dono publica um story, oito pessoas marcam em dez
-- minutos, e o freio manda todas embora — justamente no melhor momento do
-- mês. Um limite que estraga o dia bom não é proteção, é prejuízo.
--
-- Contando só ficha NOVA, o freio passa a separar as duas coisas: uma correria
-- de clientes conhecidas — a turma remarcando depois de um story — não ENCHE o
-- contador e nunca aciona o freio; um script, que só sabe inventar telefone, é
-- 100% ficha nova e bate no teto na hora.
--
-- ⚠ E o que isto NÃO quer dizer, para ninguém se enganar lendo depois: quando
-- o freio DISPARA, ele segura o link para todo mundo por até dez minutos —
-- inclusive para uma cliente conhecida que chegar no meio. A função
-- `porque_nao_agenda()` responde sobre o DIA e o PROFISSIONAL; ela não sabe
-- quem está do outro lado, porque quem descobre a ficha é o `agendar()`, mais
-- adiante. Deixar cada cliente de fora exigiria copiar o `agendar()` inteiro
-- para dentro deste módulo e mantê-lo igual ao 09_cliente.sql para sempre —
-- caro demais para dez minutos de porta fechada num evento raro.
--
-- É por isso que o padrão é dez, e não cinco: o custo de errar para o lado
-- apertado é fechar a porta num dia bom.
--
-- Dez é muito para um restaurante de uma a três pessoas — dez desconhecidas
-- marcando no mesmo intervalo de dez minutos é um dia excepcional — e é pouco
-- para quem está rodando um script.
--
-- ⚠ E este conta TUDO que foi criado na janela, inclusive cancelado. É de
-- propósito, e é a diferença entre este e a reserva de cima: a reserva mede
-- ocupação, e cancelar devolve a cadeira; a rajada mede INSISTÊNCIA, e marcar
-- e desmarcar depressa é justamente o padrão que se quer barrar.
-- ---------------------------------------------------------------------------
create or replace function public.teto_online_rajada(p_salao uuid)
returns int language sql stable set search_path = public as $$
  select greatest(1, least(100,
    coalesce((select (cfg->>'tetoOnlineRajada')::int from public.saloes
               where id = p_salao and cfg->>'tetoOnlineRajada' ~ '^[0-9]+$'), 10)))
$$;

-- ---------------------------------------------------------------------------
-- 3) AS DUAS MEDIDAS
--
-- `minutos_online_no_dia` conta MINUTOS, não marcações: o slot tem tamanho
-- diferente para cada serviço, e contar cabeças faria uma escova de duas
-- horas valer o mesmo que uma sobrancelha de quinze minutos.
--
-- Cancelado, faltou e arquivado ficam de fora — são exatamente os estados que
-- devolvem a cadeira. Contá-los faria uma cliente que se organizou e desmarcou
-- roubar a vaga da próxima.
-- ---------------------------------------------------------------------------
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

-- Os minutos que o profissional trabalha naquele dia, pela jornada já
-- costurada — a mesma que o `horarios_livres()` percorre. Zero quer dizer
-- folga, e aí nem se chega a perguntar de reserva.
create or replace function public.minutos_de_jornada(
  p_profissional uuid, p_data date)
returns int language sql stable security definer set search_path = public as $$
  select coalesce(sum(extract(epoch from (j.fim - j.inicio)) / 60), 0)::int
    from public.jornada_costurada(p_profissional, p_data) j
$$;

/* Só quem o restaurante nunca viu: ficha aberta nas últimas 24 horas. Cliente que
   já foi atendida ali tem ficha velha e não entra nesta conta — pode marcar,
   desmarcar e remarcar à vontade, que o freio não a enxerga. */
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

-- ---------------------------------------------------------------------------
-- 4) A POLÍTICA DA AGENDA ONLINE, COM OS DOIS LIMITES NO FIM
--
-- Cópia fiel do 05_agenda.sql com um bloco a mais. Vai inteira, e não um
-- remendo, porque `create or replace function` não sabe acrescentar linha: o
-- corpo que estiver aqui é o corpo que vale.
--
-- Os limites entram por ÚLTIMO de propósito. Todas as recusas acima são sobre
-- a escolha da pessoa — serviço errado, data que passou, profissional que não
-- atende online — e ela resolve mudando a escolha. Estes dois são os únicos
-- que não têm conserto do lado dela, e mandá-la para o WhatsApp antes de
-- conferir o resto seria mandá-la embora por um motivo que talvez nem fosse o
-- dela.
-- ---------------------------------------------------------------------------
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

  /* ── A RESERVA DO BALCÃO ───────────────────────────────────────────────
     A conta é em minutos e inclui o que está sendo pedido AGORA: sem isso a
     última marcação sempre passaria, e a reserva vazaria um atendimento
     inteiro — logo o maior deles, porque é o que mais demora a caber. */
  v_jornada := public.minutos_de_jornada(p_profissional, p_data);
  if v_jornada > 0 then
    v_online := public.minutos_online_no_dia(p_profissional, p_data);
    v_pedido := public.duracao_dos_servicos(p_profissional, p_servicos);
    if (v_online + v_pedido) * 100 > v_jornada * public.teto_online_pct(v_salao) then
      return 'Este dia já está quase todo marcado. '
          || 'Chame o restaurante no WhatsApp que a gente encaixa você.';
    end if;
  end if;

  /* ── O FREIO DE RAJADA ─────────────────────────────────────────────────
     Nenhuma das duas frases fala em limite, cota ou teto, e é decisão: quem
     lê isto na esmagadora maioria das vezes é uma cliente de verdade num
     restaurante movimentado, e ela precisa de um caminho, não da explicação de um
     mecanismo. O caminho é o WhatsApp, onde tem gente.

     E para quem está do outro lado tentando encher a agenda, a frase também
     não entrega nada: não diz qual é o número nem quanto falta. */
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

-- ###########################################################################
-- ## 20_corrida.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 20: bloqueio e atendimento param de passar juntos
--
-- ── O QUE FOI MEDIDO ──────────────────────────────────────────────────────
-- Duas conexões, caminho normal, sem encaixe, jornada aberta:
--
--     A inseriu o atendimento (sem comitar)
--     B inseriu o bloqueio    (sem comitar)
--     A comitou
--     B comitou
--     depois das duas: {"atendimentos":"1","bloqueios":"1"}
--
-- O almoço e o atendimento ficaram no mesmo horário, e nada detecta o estado
-- depois. A grade desenha um bloco em cima do outro — foi o que já aconteceu
-- uma vez nos dados de demonstração, e ninguém percebeu até alguém olhar.
--
-- ── POR QUE PASSAVA ───────────────────────────────────────────────────────
-- Atendimento contra atendimento é uma CONSTRAINT: `agenda_sem_choque`, um
-- EXCLUDE com GiST. Constraint não tem corrida — o banco recusa e pronto.
--
-- Atendimento contra BLOQUEIO são duas tabelas, e EXCLUDE não atravessa duas
-- tabelas. A regra virou um par de gatilhos, e gatilho enxerga só o que já
-- foi comitado. Em READ COMMITTED — o padrão do Postgres e o que o Supabase
-- usa — as duas transações abertas ao mesmo tempo são invisíveis uma para a
-- outra: cada gatilho consulta, não acha nada, e deixa passar.
--
-- Não é caso de laboratório. É a recepção bloqueando o almoço no exato
-- momento em que uma cliente confirma pelo link, que é justamente o horário
-- em que as duas coisas competem.
--
-- ── O CONSERTO, E POR QUE ESTE E NÃO OUTRO ────────────────────────────────
-- `pg_advisory_xact_lock`, chaveado pelo restaurante, tomado no COMEÇO dos dois
-- caminhos — antes de qualquer consulta. Quem chega em segundo espera o
-- primeiro comitar, e aí enxerga o que ele gravou. A trava morre sozinha no
-- fim da transação; não há o que esquecer de soltar.
--
-- Foram consideradas duas alternativas:
--
--   · `select … from saloes … for update` — funciona, e prende a linha do
--     restaurante. Aí toda marcação passa a brigar com quem estiver salvando os
--     dados do restaurante em "Meu restaurante", por um motivo que não tem nada a ver.
--     Trava consultiva não toca em linha nenhuma.
--
--   · SERIALIZABLE — correto e caro: exigiria a aplicação inteira saber
--     repetir transação que falhou por serialização, e o PostgREST não sabe.
--
-- Fica registrado o conserto MAIOR, para quando houver fôlego: bloqueio virar
-- um agendamento de um tipo próprio, na mesma tabela, para o mesmo EXCLUDE
-- cobrir os dois casos e a regra deixar de ter duas metades.
--
-- ── O CUSTO ───────────────────────────────────────────────────────────────
-- Uma trava por restaurante, mantida por alguns milissegundos, e só enquanto se
-- escreve na agenda daquele restaurante. Dois restaurantes diferentes nunca se esperam.
-- Dentro de um restaurante, duas marcações simultâneas passam a ser sequenciais —
-- que é exatamente o que se quer, e num volume de restaurante nem se mede.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- A trava, num lugar só
--
-- `hashtext` do uuid: `pg_advisory_xact_lock` quer um bigint. Duas chaves
-- diferentes podem colidir no mesmo número — e colisão aqui não causa erro
-- nenhum, só faz dois restaurantes esperarem um ao outro por alguns milissegundos.
-- Trocar correção por raridade seria o contrário do que este arquivo faz.
-- ---------------------------------------------------------------------------
create or replace function public.travar_agenda(p_salao uuid)
returns void language sql set search_path = public as $$
  select pg_advisory_xact_lock(hashtext(p_salao::text))
$$;

revoke all on function public.travar_agenda(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 1) MARCANDO: trava, depois confere os bloqueios
--
-- Cópia fiel do 01_schema.sql com a trava na primeira linha útil. Ela vem
-- ANTES do `return new` dos estados que liberam a cadeira, de propósito: um
-- cancelamento não precisa de trava, e pegá-la ali só faria a recepção
-- esperar para desmarcar.
-- ---------------------------------------------------------------------------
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
    return new;                    -- cancelado, faltou e arquivado liberam
  end if;

  -- ⚠ Antes da consulta, sempre. Depois dela a trava não serve para nada:
  -- o que se quer impedir é justamente ler antes de o outro comitar.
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

-- ---------------------------------------------------------------------------
-- 2) BLOQUEANDO: a mesma trava, do outro lado
--
-- Tem que ser a MESMA chave, senão as duas transações pegam travas diferentes
-- e continuam sem se ver. Por isso a chave é o restaurante, e não o profissional:
-- bloqueio com `profissional_id` nulo vale para a casa inteira, e precisa
-- brigar com a marcação de qualquer pessoa dela.
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 3) E O GATILHO QUE RODA ANTES DE TODOS
--
-- Gatilhos do mesmo evento disparam em ordem alfabética de nome:
-- `tg_agend_cabe` vem antes de `tg_agend_vs_bloqueio`. O `cabe` também lê
-- bloqueio, então sem a trava aqui ele leria cedo demais — e recusaria ou
-- deixaria passar por um retrato velho da tabela.
--
-- Pegar a mesma trava duas vezes na mesma transação não custa nada: o
-- Postgres já a tem, e a segunda chamada volta na hora.
-- ---------------------------------------------------------------------------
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

  -- O motivo do bloqueio fica de fora: "médico", "terapia" e "advogado" são
  -- assunto de quem trabalha no restaurante, não de quem está marcando.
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

-- ###########################################################################
-- ## 21_notificacoes.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 21: confirmação, lembrete e resumo do dia
--
-- ── O QUE ESTA FASE É, E O QUE ELA NÃO É ──────────────────────────────────
-- Três mensagens que nascem da AGENDA e de mais nada:
--
--     confirmação        quando o horário é marcado
--     lembrete           uma vez, antes do horário
--     resumo do dia      uma vez por manhã, para quem trabalha
--
-- Não é campanha, não é promoção, não é disparo em massa. A diferença não é
-- de tamanho: é de origem. Campanha é um lote que alguém decide mandar;
-- estas três são consequência de um agendamento existir, e por isso quem as
-- cria é um gatilho, não uma tela.
--
-- ── A REGRA QUE MANDA EM TUDO AQUI ────────────────────────────────────────
-- NADA É MARCADO COMO ENVIADO SEM TER SIDO ENVIADO.
--
-- Enquanto a conta na Meta não estiver aprovada, as linhas nascem
-- `pendente` e ficam. O painel mostra "pendente", que é a verdade. Marcar
-- como enviada uma mensagem que não saiu é pior do que não ter mensagem
-- nenhuma: o restaurante para de ligar para a cliente confiando num aviso que
-- ninguém recebeu.
--
-- ── POR QUE UMA FILA, E NÃO UM ENVIO DIRETO ───────────────────────────────
-- Porque as três mensagens têm HORA. A confirmação sai agora; o lembrete sai
-- daqui a dois dias menos duas horas; o resumo sai amanhã às 8h. Um envio
-- direto teria de acontecer no instante do clique — e o lembrete não tem
-- clique nenhum.
--
-- A fila também é o que dá idempotência de graça: a chave única no banco
-- recusa a segunda tentativa, e nenhum caminho de código precisa lembrar de
-- conferir. É a mesma lição do 10_campanhas.sql.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O TELEFONE DE QUEM ATENDE
--
-- `profissionais` nasceu sem telefone: até agora ninguém precisava falar com
-- a pessoa, só marcar na agenda dela. A notificação de "novo agendamento"
-- precisa, e sem coluna não há para onde mandar.
--
-- Anulável de propósito: profissional que não quer receber nada no WhatsApp
-- simplesmente não tem número aqui, e isso é uma resposta legítima — não um
-- cadastro pela metade.
-- ---------------------------------------------------------------------------
alter table public.profissionais
  add column if not exists telefone text;

-- Duas chaves de vontade, por pessoa. O `cfg` do restaurante liga o recurso para a
-- casa; estas duas deixam cada um decidir por si dentro do que a casa ligou.
alter table public.profissionais
  add column if not exists notif_novo boolean not null default true;
alter table public.profissionais
  add column if not exists notif_resumo boolean not null default true;
-- O lembrete antes de cada atendimento (7c). Por pessoa, como as duas acima:
-- a casa liga o recurso; cada um pode desligar o seu.
alter table public.profissionais
  add column if not exists notif_lembrete boolean not null default true;

-- ---------------------------------------------------------------------------
-- 2) AS CONFIGURAÇÕES DO RESTAURANTE
--
-- Moram no `cfg` (jsonb), como `diasLiberados` e `tetoOnlinePct`. Tabela nova
-- para sete chaves seria tabela para manter, migrar e conferir sem ganhar
-- nada — e o `cfg` já é o lugar onde a tela sabe gravar.
--
-- Cada uma tem padrão, e o padrão é o comportamento de hoje quando existe um:
-- restaurante que nunca abriu a tela de notificações não muda de comportamento por
-- causa de uma publicação.
-- ---------------------------------------------------------------------------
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

/* Quantos minutos antes o lembrete sai. Zero desliga — e desligar por aqui é
   diferente de desligar pela chave `notifLembrete`: um é "não quero lembrete",
   o outro é "quero, mas não sei quando". Os dois desligam; só o primeiro
   aparece desmarcado na tela. */
create or replace function public.lembrete_minutos(p_salao uuid)
returns int language sql stable set search_path = public as $$
  select case when public.notif_liga(p_salao, 'notifLembrete', true)
              then greatest(0, least(1440,
                     public.notif_num(p_salao, 'notifLembreteMin', 120)))
              else 0 end
$$;

-- ---------------------------------------------------------------------------
-- 3) A FILA
--
-- Uma linha por mensagem, com a hora em que ela deve sair. O worker não
-- guarda nada em memória e o navegador não decide nada.
--
-- `corpo` é gravado no momento em que a linha nasce, e REESCRITO quando o
-- agendamento muda de hora (seção 7). Guardar o texto pronto é o que faz o
-- histórico dizer o que de fato foi mandado, em vez de remontar depois com
-- dados que já mudaram.
-- ---------------------------------------------------------------------------
create table if not exists public.notificacoes (
  id              uuid primary key default gen_random_uuid(),
  salao_id        uuid not null references public.saloes(id) on delete cascade,

  tipo            text not null
                  check (tipo in ('confirmacao','lembrete','resumo','novo',
                                  'lembrete_equipe')),

  -- Para onde vai. Copiado no momento em que a linha nasce: se a ficha trocar
  -- de número depois, o histórico continua dizendo para onde foi.
  destino         text not null,
  -- De quem é o telefone acima. Os dois são anuláveis porque a mensagem é ou
  -- para a cliente, ou para quem trabalha — nunca para os dois.
  cliente_id      uuid references public.clientes(id) on delete set null,
  profissional_id uuid references public.profissionais(id) on delete set null,
  -- A confirmação e o lembrete morrem com o agendamento. O resumo não tem
  -- agendamento: ele fala de vários.
  agendamento_id  uuid references public.agendamentos(id) on delete cascade,

  -- O instante em que deve sair. É por ele que o worker varre.
  quando          timestamptz not null,
  corpo           text not null,

  /* ⚠ OS SEIS ESTADOS, E POR QUE SÃO SEIS.
     `pendente` é o estado de quem ainda não saiu — inclusive quando a conta
     na Meta não existe. `entregue` e `lido` só chegam por webhook de status,
     e enquanto o webhook não existir eles nunca aparecem. Estado que o
     sistema não sabe apurar é estado que ele não escreve. */
  status          text not null default 'pendente'
                  check (status in ('pendente','enviando','enviado',
                                    'entregue','lido','falhou','cancelado')),
  tentativas      smallint not null default 0 check (tentativas >= 0),
  proxima_em      timestamptz,
  enviado_em      timestamptz,
  erro_codigo     text,
  erro_msg        text,
  -- O que a Meta devolve, para casar o webhook de status quando ele existir.
  wam_id          text,
  -- Por que foi cancelada, quando foi: 'agendamento cancelado', 'venceu'.
  motivo          text,

  /* ⚠ A TRAVA CONTRA MENSAGEM REPETIDA.

     Refresh, duplo clique, retentativa, worker reiniciado, gatilho disparando
     duas vezes numa transação que voltou atrás: todos terminam tentando
     inserir a MESMA mensagem. A chave é natural, não sorteada —
     'lembrete:<agendamento>' é sempre a mesma string para o mesmo horário —
     e por isso o banco recusa a segunda antes de qualquer código pensar. */
  chave           text not null,

  criado_em       timestamptz not null default now()
);

/* O tipo novo (7c) também em banco instalado antes dele: o `check` do
   `create table` acima só vale para quem instala do zero. O nome é o que o
   Postgres dá a um `check` de coluna sem nome. */
/* ⚠ COM OS TIPOS DO PEDIDO (37_pedidos) JÁ NA LISTA. Este trecho roda a cada
   colagem do 00_tudo; sem eles aqui, colar de novo num banco que já tem
   mensagem de pedido estouraria neste `add constraint`, que confere as linhas
   existentes. A lista do 37 é a mesma, e as duas andam juntas. */
alter table public.notificacoes drop constraint if exists notificacoes_tipo_check;
alter table public.notificacoes add constraint notificacoes_tipo_check
  check (tipo in ('confirmacao','lembrete','resumo','novo','lembrete_equipe',
                  'pedido_novo','pedido_confirmado','pedido_a_caminho',
                  'pedido_pronto','pedido_cancelado',
                  -- O pacote (45_pacote_mensagens.sql): o aviso de que está
                  -- acabando e o lembrete do pagamento a receber.
                  'pacote_renovar','pacote_pagamento','pacote_agenda'));

create unique index if not exists ux_notif_chave
  on public.notificacoes(salao_id, chave);
-- O índice do worker: o que está pendente e já passou da hora, na ordem.
create index if not exists ix_notif_fila
  on public.notificacoes(quando)
  where status = 'pendente';
create index if not exists ix_notif_salao
  on public.notificacoes(salao_id, criado_em desc);
create index if not exists ix_notif_cliente
  on public.notificacoes(cliente_id, criado_em desc);
/* O índice do webhook de status. A Meta avisa de duas a três vezes por
   mensagem (delivered, read, e às vezes failed), e cada aviso é um `update
   ... where wam_id = ?`. Sem índice isso é uma varredura da fila inteira por
   aviso — barato hoje, com a fila vazia, e caro exatamente quando o volume
   chegar. Parcial porque só a linha já enviada tem wam_id. */
create index if not exists ix_notif_wam
  on public.notificacoes(wam_id)
  where wam_id is not null;

alter table public.notificacoes enable row level security;
alter table public.notificacoes force row level security;

/* Quem vê o histórico: a gestão e a recepção — é ela que atende o telefone
   quando a cliente diz "não recebi nada". Quem atende vê só as suas, que é o
   mesmo corte da agenda.

   Ninguém ESCREVE por aqui. As linhas nascem de gatilho e mudam de estado
   pelo worker, que usa a chave secreta. Uma tela que pudesse marcar como
   enviada seria uma tela que mente. */
drop policy if exists notif_ler on public.notificacoes;
create policy notif_ler on public.notificacoes for select to authenticated
  using ( public.ve_agenda_toda(salao_id)
          or profissional_id = public.meu_profissional_id(salao_id) );

revoke all on public.notificacoes from anon, authenticated;
grant select on public.notificacoes to authenticated;

-- ---------------------------------------------------------------------------
-- 4) O TEXTO
--
-- Montado no banco, e não na tela, porque quem manda é o worker — que não tem
-- tela. As variáveis do pedido ({{nome}}, {{data}}, {{horario}}, {{servico}},
-- {{profissional}}, {{empresa}}) são substituídas aqui, uma vez, e o
-- resultado fica gravado.
--
-- Tudo no FUSO DO RESTAURANTE. Uma cliente lendo "14:00" precisa que sejam 14:00 no
-- restaurante, não no servidor.
-- ---------------------------------------------------------------------------
/* ── AS PEÇAS, NUM LUGAR SÓ ─────────────────────────────────────────────────
   Nome, profissional, serviço, data e hora saem daqui — e daqui saem DUAS
   coisas: o texto que o histórico mostra e as variáveis que vão para o modelo
   aprovado na Meta.

   ⚠ E é por isso que existe esta função. A tentação seria escrever uma segunda
   rotina para as variáveis, com as mesmas cinco buscas dentro. Duas cópias das
   mesmas regras divergem — alguém conserta o nome do profissional num lado e o
   outro continua velho, e o defeito aparece como "o WhatsApp da cliente diz
   uma coisa e o histórico diz outra", que é impossível de investigar.

   Uma fonte, dois formatos. */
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

  /* O VALOR, pela mesma conta que o painel faz (`totalDe()` no app.html): a
     soma dos serviços, menos o desconto do cupom, e zero na sessão de
     pacote. Sem linha de serviço ainda (o gatilho do agendamento dispara
     antes delas), vale o `valor_previsto`; quando os serviços chegam, o 7b
     refaz o texto e a conta fecha. Pacote e desconto por `to_jsonb`: as
     colunas nascem depois deste módulo (27 e 34), e esta função roda nas
     colagens de quem atualiza. */
  select count(*), coalesce(sum(asv.preco), 0) into v_linhas, v_soma
    from public.agendamento_servicos asv where asv.agendamento_id = a.id;
  v_pacote := to_jsonb(a)->>'pacote_cliente_id' is not null;
  /* O pacote ainda não pago (43_pacote_agenda.sql: valor combinado, sem
     `pago_em`) não pode sair como "já pago" na mensagem. Por `to_jsonb`, como
     o resto daqui: o 21 roda antes do 43 numa instalação do zero. */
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
    /* O valor e como a cliente vai pagar — "falta forma de pagamento e
       valor" nos modelos, para o profissional e a cliente. Em reais, do
       jeito brasileiro: R$ 1.250,00. */
    /* ⚠ SESSÃO DE PACOTE: o valor é o DO PACOTE, e não o da sessão. Cada
       sessão vale zero na agenda (o dinheiro entra uma vez, no pacote), e a
       mensagem dizia "Valor: R$ 0,00" e "a combinar" — o dono testou e leu
       "chega sem valor e pagamento". Agora vai o preço do pacote, e o
       pagamento diz se já foi pago, e como, ou se é a pagar. Pacote ligado
       sem valor (cortesia, ou vendido antes de o valor existir) segue como
       antes.

       ⚠ E DEPOIS: "R$ 250,00 (valor do pacote)" em CADA sessão fazia a
       cliente achar que pagava R$ 250 toda vez. Pacote PAGO: a sessão diz
       "R$ 0,00 — sessão do pacote" (e a linha do pagamento, "Pacote já pago
       (Pix)"). Pacote A PAGAR continua com o valor do pacote: é o que ela
       ainda deve. */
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

/* ── A FORMA DE PAGAMENTO NA MENSAGEM: LIGADA PELA PLATAFORMA ───────────────
   A linha "💳 Pagamento" só existe nos modelos `*_valor` (MODELOS.md).
   Modelo aprovado na Meta não se edita, e mandar uma variável a mais para o
   modelo antigo faz a Meta recusar a mensagem inteira (132000). Então os
   modelos novos ficam desligados até a plataforma cadastrá-los, vê-los
   aprovados e ligar no admin — até lá sai tudo como sempre saiu.

   O ajuste mora numa tabela da plataforma, fechada a todo mundo: só as
   funções abaixo leem, e só a conta da plataforma muda. */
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

-- As linhas do texto do histórico: o valor e a forma de pagamento. Vazias
-- enquanto os modelos com pagamento estiverem desligados. (As variáveis que
-- vão para a Meta, `variaveis_pagamento`, moram depois do `variavel_limpa()`,
-- que elas usam.)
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
  -- ⚠ Nome INTEIRO: a confirmação e o lembrete cortam no primeiro logo abaixo,
  -- mas o aviso ao profissional diz o nome completo — é ele que a pessoa vai
  -- procurar na agenda.
  v_cli  := j->>'cliente';  v_prof := j->>'prof';
  v_serv := j->>'servico';  v_casa := j->>'casa';
  v_data := j->>'data';     v_hora := j->>'hora';

  -- O `%s` depois do local é a linha "💳 Pagamento" — vazia com os modelos
  -- de pagamento desligados (ver `mensagens_com_pagamento()`).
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

-- ---------------------------------------------------------------------------
-- 4b) O MODELO APROVADO, E AS VARIÁVEIS DELE
--
-- ── POR QUE ISTO EXISTE ────────────────────────────────────────────────────
-- O WhatsApp só aceita texto livre dentro de 24 horas contadas da última
-- mensagem que a PESSOA mandou para o número. Fora dessa janela sai modelo
-- aprovado, e só.
--
-- Nossas quatro mensagens são todas fora da janela: a cliente marcou pelo link
-- do site e nunca escreveu para o WhatsApp do restaurante. Mandar texto livre volta
-- com o erro 131047 — não é configuração errada, é o desenho da plataforma.
--
-- Então o `corpo` continua sendo o texto bonito, com quebra de linha e emoji,
-- que o histórico do painel mostra e que é o registro do que foi dito. E, ao
-- lado dele, ficam gravados o NOME DO MODELO e as VARIÁVEIS na ordem — que é
-- o que de fato viaja para a Meta.
-- ---------------------------------------------------------------------------
alter table public.notificacoes
  add column if not exists modelo text;
alter table public.notificacoes
  add column if not exists variaveis jsonb;

/* Uma variável de modelo tem regras que a Meta recusa em silêncio no cadastro
   e com erro no envio: não pode ter quebra de linha, nem tabulação, nem quatro
   espaços seguidos, e não pode ser vazia.

   O travessão no lugar do vazio não é enfeite: parâmetro vazio derruba a
   mensagem inteira, e uma agenda sem profissional definido é um caso que
   acontece. */
create or replace function public.variavel_limpa(p_texto text, p_teto int default 900)
returns text language sql immutable set search_path = public as $$
  select case
    when t = '' then '—'
    when length(t) > p_teto then left(t, p_teto - 1) || '…'
    else t
  end
  from (select btrim(regexp_replace(coalesce(p_texto, ''), '\s+', ' ', 'g')) as t) x
$$;

/* O valor e a forma de pagamento como as DUAS ÚLTIMAS variáveis, nessa
   ordem, só nos modelos `*_valor`. Desligados, devolve lista vazia e as
   variáveis ficam exatamente as de antes — o modelo cadastrado hoje continua
   recebendo o número que espera. */
drop function if exists public.variavel_pagamento(jsonb);
create or replace function public.variaveis_pagamento(p_pecas jsonb)
returns jsonb language sql stable security definer set search_path = public as $$
  select case when public.mensagens_com_pagamento()
              then jsonb_build_array(public.variavel_limpa(p_pecas->>'valor'),
                                     public.variavel_limpa(p_pecas->>'pagamento'))
              else '[]'::jsonb end
$$;

/* Achata uma lista numa linha só, separada por " · " — variável de modelo
   não aceita quebra de linha.

   ⚠ O RESUMO DO DIA NÃO USA MAIS ISTO. Mandava o corpo inteiro achatado, e
   na tela do telefone virava um bloco ilegível que ainda repetia o "Bom dia"
   do modelo. Agora vão só quantos e o primeiro (veja `variaveis_resumo()`),
   e a lista fica no painel. A função continua aqui para quem já a chama
   num banco instalado. */
create or replace function public.variavel_lista(p_texto text, p_teto int default 900)
returns text language sql immutable set search_path = public as $$
  select public.variavel_limpa(
    regexp_replace(
      regexp_replace(coalesce(p_texto, ''), '[\r\n]+', ' · ', 'g'),
      '( · )+', ' · ', 'g'),
    p_teto)
$$;

/* O nome do modelo cadastrado na Meta, por tipo. Fixo de propósito: o número
   do WhatsApp é da plataforma, um só para todos os restaurantes, e portanto os
   modelos também são. Restaurante nenhum cadastra modelo próprio. */
/* ⚠ STABLE, e não mais IMMUTABLE: o nome depende do ajuste da plataforma.
   Com os modelos de pagamento ligados, os quatro que falam de UM agendamento
   viram o `*_valor` cadastrado ao lado (MODELOS.md), com a forma de
   pagamento como última variável. */
create or replace function public.modelo_de(p_tipo text)
returns text language sql stable set search_path = public as $$
  select case p_tipo
    when 'confirmacao' then 'pedihub_confirmacao'
    when 'lembrete'    then 'pedihub_lembrete'
    /* ⚠ NÃO é mais 'pedihub_novo1'. A Meta o reclassificou como MARKETING
       ("🔔 Novo agendamento… Confira na agenda" lido como chamada), e
       marketing ela segura para quem nunca falou com o número: o aviso saía
       como "enviado" e a profissional não recebia. O novo segue a forma da
       confirmação, que passou como Utilidade: endereçado à pessoa, sobre UM
       agendamento, com o local, e sem chamada para ação. */
    when 'novo'        then 'pedihub_aviso_profissional'
    /* ⚠ NEM 'pedihub_resumo' (a lista achatada numa linha só) NEM
       'pedihub_agenda_dia': este a Meta reclassificou como MARKETING — o
       "☀️ Bom dia!" de abertura e o "Toque no botão para ver…" foram lidos
       como chamada. O novo tem as MESMAS quatro variáveis, na mesma ordem, no
       formato de aviso de conta: "o resumo da sua agenda de hoje", sem
       chamada no texto. Nome novo porque nome de modelo apagado na Meta fica
       preso por semanas. */
    when 'resumo'      then 'pedihub_agenda_hoje'
    -- O lembrete para o restaurante (7c): quem atende e/ou o dono, antes do horário.
    when 'lembrete_equipe' then 'pedihub_lembrete_equipe'
  end
  || case when p_tipo in ('confirmacao', 'lembrete', 'novo', 'lembrete_equipe')
               and public.mensagens_com_pagamento()
          -- A confirmação se chama _valor1: o _pagamento dela a Meta passou
          -- para Marketing, e categoria não se troca depois (MODELOS.md). O
          -- "1" é o nome com que ela foi aprovada na Meta.
          then case when p_tipo = 'confirmacao' then '_valor1' else '_pagamento' end
          else '' end
$$;

/* As variáveis, NA ORDEM em que o modelo cadastrado as espera.

   ⚠ A ordem aqui e o texto cadastrado na Meta são um contrato. Modelo aprovado
   praticamente não se edita — para mudar uma vírgula você cria outro e espera
   nova aprovação. Trocar duas variáveis de lugar aqui, depois do cadastro, faz
   toda cliente receber a data no lugar do nome, e ninguém percebe pelo
   histórico, que mostra o `corpo` certo.

   O texto exato de cada modelo está em
   supabase/functions/enviar-notificacoes/MODELOS.md, e a suíte confere que os
   dois lados continuam combinando. */
create or replace function public.variaveis_agendamento(
  p_agendamento uuid, p_tipo text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare j jsonb;
begin
  j := public.pecas_agendamento(p_agendamento);
  if j is null then return null; end if;

  if p_tipo in ('confirmacao','lembrete') then
    -- {{1}} primeiro nome  {{2}} data  {{3}} hora  {{4}} serviço  {{5}} profissional
    -- {{6}} restaurante
    --
    -- ⚠ O RESTAURANTE VAI POR ÚLTIMO, E NÃO PODE FALTAR. O número que manda é do
    -- PediHub, um só para todos os restaurantes: a cliente vê "Pedihub" no topo
    -- da conversa. Sem o nome da casa no texto, ela recebe "seu horário está
    -- confirmado" sem saber onde — e quem frequenta dois restaurantes que usam o
    -- sistema não tem como distinguir um do outro. Por último para não mexer
    -- na posição das cinco que já existiam.
    -- (+ {{7}} valor e {{8}} forma de pagamento, só no `*_valor` — `variaveis_pagamento()`)
    return jsonb_build_array(
      public.variavel_limpa(j->>'primeiro'), public.variavel_limpa(j->>'data'),
      public.variavel_limpa(j->>'hora'),     public.variavel_limpa(j->>'servico'),
      public.variavel_limpa(j->>'prof'),     public.variavel_limpa(j->>'casa'))
      || public.variaveis_pagamento(j);

  elsif p_tipo = 'novo' then
    -- {{1}} primeiro nome de quem atende  {{2}} cliente (nome INTEIRO)
    -- {{3}} serviço  {{4}} data  {{5}} hora  {{6}} restaurante
    --
    -- O nome inteiro da cliente, e não só o primeiro: é ele que a
    -- profissional procura na agenda. E o restaurante, porque quem trabalha em duas
    -- casas que usam o sistema recebe os dois avisos do mesmo número.
    -- (+ {{7}} valor e {{8}} forma de pagamento, só no `*_valor` — `variaveis_pagamento()`)
    return jsonb_build_array(
      public.variavel_limpa(split_part(j->>'prof', ' ', 1)),
      public.variavel_limpa(j->>'cliente'), public.variavel_limpa(j->>'servico'),
      public.variavel_limpa(j->>'data'),    public.variavel_limpa(j->>'hora'),
      public.variavel_limpa(j->>'casa'))
      || public.variaveis_pagamento(j);
  end if;
  return null;
end $$;

/* O que já estava na fila nasceu com cinco variáveis, e o modelo cadastrado
   espera seis: sairia com erro 132000 ("number of parameters does not match").
   Refaz as pendentes. Rodar de novo não muda nada — quem já tem seis fica. */
update public.notificacoes n
   set variaveis = coalesce(public.variaveis_agendamento(n.agendamento_id, n.tipo), n.variaveis),
       corpo     = coalesce(public.texto_agendamento(n.agendamento_id, n.tipo), n.corpo)
 where n.status = 'pendente'
   and n.tipo in ('confirmacao','lembrete')
   and n.agendamento_id is not null
   and n.variaveis is not null
   and jsonb_array_length(n.variaveis) <> 6;

/* A sessão de pacote pago passou a dizer "R$ 0,00 — sessão do pacote" (ver
   `pecas_agendamento`). O que já está na fila com "(valor do pacote)" é
   refeito — o pacote a pagar sai igual, o pago sai com o texto novo. */
update public.notificacoes n
   set variaveis = coalesce(public.variaveis_agendamento(n.agendamento_id, n.tipo), n.variaveis),
       corpo     = coalesce(public.texto_agendamento(n.agendamento_id, n.tipo), n.corpo)
 where n.status = 'pendente'
   and n.agendamento_id is not null
   and n.corpo like '%(valor do pacote)%';

/* O resumo pendente com o modelo antigo (a lista numa linha só) não tem como
   sair: o nome mudou. Cancela, dizendo por quê — o de amanhã já nasce certo. */
update public.notificacoes
   set status = 'cancelado', motivo = 'modelo antigo do resumo do dia'
 where status = 'pendente' and tipo = 'resumo' and modelo = 'pedihub_resumo';

/* O 'pedihub_agenda_dia' tem as mesmas quatro variáveis do modelo de
   utilidade que o substitui: o que está na fila só troca de nome. */
update public.notificacoes
   set modelo = public.modelo_de('resumo')
 where status = 'pendente' and tipo = 'resumo' and modelo = 'pedihub_agenda_dia';

/* O aviso à profissional trocou de modelo (o de marketing para o de
   utilidade) e de variáveis (4 → 6). O que ainda está na fila é refeito:
   sairia com o nome velho, ou com o número errado de variáveis e erro 132000.
   Rodar de novo não muda nada — quem já está no modelo novo fica. */
update public.notificacoes n
   set modelo    = public.modelo_de('novo'),
       variaveis = coalesce(public.variaveis_agendamento(n.agendamento_id, 'novo'), n.variaveis),
       corpo     = coalesce(public.texto_agendamento(n.agendamento_id, 'novo'), n.corpo)
 where n.status = 'pendente' and n.tipo = 'novo' and n.agendamento_id is not null
   and n.modelo is distinct from public.modelo_de('novo');

-- ---------------------------------------------------------------------------
-- 5) O RESUMO DO DIA
--
-- Uma mensagem só, com vários atendimentos dentro — e por isso o consumo dela
-- é UM, naturalmente: é uma linha na fila. O item 18 do pedido sai de graça
-- da modelagem, sem contador especial.
--
-- `p_profissional` nulo quer dizer "o restaurante inteiro", que é o resumo do dono
-- com equipe. Preenchido, é o resumo de uma pessoa só.
--
-- O período (dia inteiro / manhã / tarde) recorta por hora NO FUSO DO RESTAURANTE.
-- ---------------------------------------------------------------------------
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

  -- A janela do período, em horas do restaurante. Os limites são configuráveis:
  -- restaurante que abre às 7h não tem "manhã das 8h".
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

  /* ⚠ O DONO QUE TRABALHA SOZINHO (item 6 do pedido).

     Um restaurante de uma pessoa não precisa de cabeçalho de equipe: "👤 Alessandro"
     sozinho em cima da própria lista é ruído que só existe porque o código não
     olhou. A pergunta é quantos profissionais ATIVOS a casa tem, e ela é
     respondida aqui, não num ajuste que alguém teria de lembrar de marcar. */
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

    if v_total = 0 then return null; end if;   -- dia vazio não vira mensagem
    return format('☀️ Bom dia%s!' || E'\n\nSua agenda de hoje' || E'\n%s'
                  || E'\n\nTotal: %s atendimento%s',
                  case when p_profissional is not null
                       then ', ' || split_part(v_quem, ' ', 1) else '' end,
                  v_corpo, v_total, case when v_total = 1 then '' else 's' end);
  end if;

  -- O dono com equipe: um bloco por profissional, e quem não tem ninguém
  -- marcado hoje simplesmente não aparece.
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

/* As variáveis do resumo que viaja para a Meta: quem recebe, o restaurante, quantos
   atendimentos e o primeiro horário. A lista inteira NÃO vai.

   ── POR QUE NÃO A LISTA ───────────────────────────────────────────────────
   Variável de modelo não aceita quebra de linha. A lista achatada saía como
   uma linha só — "☀️ Bom dia! · Agenda de hoje — Restaurante · 👤 Ana · 09:00 —
   Maria — Corte · …" —, repetindo o "Bom dia" e o restaurante que o próprio modelo
   já dizia, e virava um bloco ilegível em dia cheio. O dono escolheu o curto:
   quantos e o primeiro, e um botão "Ver agenda" no modelo que abre o painel,
   onde a lista é bonita. O `corpo` continua com a lista inteira, para o
   histórico.

   ⚠ A CONTA TEM DE BATER COM A DO `texto_resumo()`: mesma janela do período,
   mesmos status, mesmas pessoas. A suíte confere que o número daqui é o
   "Total" do corpo, linha por linha.

   {{1}} primeiro nome de quem recebe  {{2}} restaurante  {{3}} quantos
   {{4}} o primeiro: "09:00 com Maria (Corte)" */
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

  -- Profissional informado: a agenda dele. Nulo: a casa, que no texto_resumo
  -- é quem está ativo (um bloco por pessoa, ou a pessoa só).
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
    -- Sem nome, "equipe": um travessão em "Bom dia, —!" seria pior.
    public.variavel_limpa(coalesce(nullif(split_part(btrim(coalesce(p_quem, '')), ' ', 1), ''),
                                   'equipe')),
    public.variavel_limpa(v_casa),
    public.variavel_limpa(v_total::text),
    public.variavel_limpa(to_char(r.inicio at time zone v_fuso, 'HH24:MI')
                          || ' com ' || r.cliente || ' (' || r.servico || ')'));
end $$;

-- ---------------------------------------------------------------------------
-- 6) QUEM CRIA AS LINHAS
--
-- Um gatilho no agendamento. `on conflict do nothing` mais a chave única: o
-- mesmo agendamento nunca gera duas confirmações, nem que o gatilho rode duas
-- vezes.
--
-- ⚠ Nada é criado para horário que já passou. Marcar às 15h um atendimento
-- das 9h da manhã — coisa que a recepção faz o tempo todo para registrar o
-- que já aconteceu — não pode mandar "seu agendamento foi realizado" nem
-- lembrete nenhum.
-- ---------------------------------------------------------------------------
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

  /* ── Confirmação, agora ──────────────────────────────────────────────
     ⚠ SÓ QUANDO ESTÁ CONFIRMADO DE VERDADE.

     Antes bastava o status ser `pendente` ou `confirmado` — e como nada neste
     sistema criava um pendente, a distinção nunca apareceu. Com o 29 ela passa
     a existir: o restaurante que confirma à mão recebe o agendamento `pendente`, e
     mandar "Seu horário está confirmado" ali seria prometer, em nome do dono,
     uma coisa que ele ainda não decidiu.

     Quando ele confirmar, o gatilho do 29 chama esta mesma função de novo e a
     mensagem sai naquele momento. */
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

  /* ── Lembrete, na hora configurada ───────────────────────────────────
     Também espera a confirmação, e pelo mesmo motivo: lembrar a cliente de um
     horário que o restaurante ainda não aceitou é confirmá-lo por tabela. Quem
     recebe "seu horário é amanhã às 15h" não lê aquilo como "talvez".

     Se o dono recusar, o `tg_notificacao_agenda_mudou` logo abaixo cancela o
     que estiver pendente — mas o lembrete nem chega a ser marcado. */
  v_min := public.lembrete_minutos(new.salao_id);
  if v_tel_cli is not null and new.status = 'confirmado' and v_min > 0 then
    v_quando := new.inicio - make_interval(mins => v_min);
    -- Quem marca para daqui a uma hora com lembrete de duas não recebe
    -- lembrete: a hora dele já passou. Não é falha, é aritmética.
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

  -- ── Aviso para quem vai atender ─────────────────────────────────────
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

  -- ── Lembrete para o restaurante (7c) ──────────────────────────────────────
  -- Uma função só decide quem recebe e quando, para este gatilho, para o de
  -- remarcação e para a varredura do agendador falarem a mesma coisa.
  perform public.refazer_lembrete_equipe(new.id);

  return new;
end $$;

drop trigger if exists tg_notif_agendamento on public.agendamentos;
create trigger tg_notif_agendamento
  after insert on public.agendamentos
  for each row execute function public.tg_notificar_agendamento();

-- ---------------------------------------------------------------------------
-- 7) CANCELOU, MUDOU DE HORA
--
-- Os itens 11 e 12 do pedido, no mesmo gatilho porque são a mesma pergunta:
-- "o que está na fila ainda vale?".
--
-- Cancelado, faltou ou arquivado: o que ainda não saiu é cancelado. Mensagem
-- que já saiu não se desfaz — o histórico continua contando que ela saiu.
--
-- Mudou de hora: o lembrete é reagendado E REESCRITO. Sem reescrever o corpo,
-- a mensagem sairia na hora certa dizendo a hora errada, que é o pior dos
-- dois mundos.
-- ---------------------------------------------------------------------------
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
             -- Junto com o corpo, sempre. Atualizar um e esquecer o outro faz
             -- o histórico mostrar a hora nova e a cliente receber a velha.
             variaveis = coalesce(
               public.variaveis_agendamento(new.id, 'lembrete'), variaveis)
       where agendamento_id = new.id and tipo = 'lembrete' and status = 'pendente';
    else
      -- Remarcado para daqui a pouco: não há mais lembrete que caiba.
      update public.notificacoes
         set status = 'cancelado', motivo = 'remarcado para depois da hora do lembrete'
       where agendamento_id = new.id and tipo = 'lembrete' and status = 'pendente';
    end if;
  end if;

  /* O lembrete para o restaurante (7c) acompanha a hora E a pessoa: trocar a
     profissional de um horário já marcado tem de levar o lembrete para a
     nova, e não deixar a antiga ser avisada de um atendimento que não é
     mais dela. */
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

-- ---------------------------------------------------------------------------
-- 7b) O SERVIÇO CHEGA DEPOIS DO AGENDAMENTO
--
-- ⚠ MEDIDO, E ERA DEFEITO DE VERDADE.
--
-- O agendamento e os serviços dele são duas tabelas. Tanto o painel quanto o
-- `agendar()` do link inserem o agendamento PRIMEIRO e as linhas de serviço
-- depois — não dá para ser diferente, a chave estrangeira exige o pai antes
-- do filho.
--
-- Só que o gatilho da seção 6 dispara no insert do agendamento, quando
-- `agendamento_servicos` ainda está vazio. O `texto_agendamento()` não acha
-- serviço nenhum, cai no padrão, e a confirmação sai dizendo:
--
--     ✂️ Serviço: atendimento
--
-- em vez de "Corte". Toda confirmação e todo lembrete do sistema, sempre.
--
-- Quem pegou foi o teste, na primeira execução. A saída não é montar o texto
-- só na hora de enviar — o corpo gravado é o que faz o histórico dizer o que
-- de fato foi mandado. É reescrever o corpo quando o serviço chega, que é
-- também o que conserta trocar o serviço de um horário já marcado.
-- ---------------------------------------------------------------------------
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
  -- O do restaurante leva o nome de QUEM RECEBE, que mora na própria linha.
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

/* (A forma de pagamento mudou depois de marcado: o gatilho que reescreve as
   mensagens pendentes mora no 09_cliente, junto da coluna — ver lá.) */

/* ── LIGAR OS MODELOS COM PAGAMENTO (o admin) ──────────────────────────────
   Só a conta da plataforma, e só depois de os quatro `*_valor` estarem
   APROVADOS na Meta: ligado antes, toda confirmação e todo aviso sairiam
   para um modelo que não existe (132001) — e não chegariam.

   Ligar (ou desligar) também refaz o que ainda está na fila: a mensagem
   pendente sai pelo modelo que vale na hora de sair, com o número certo de
   variáveis. */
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
    -- As do pacote (45): lido direto da tabela, porque o 45 roda depois.
    'mensagensPacote', coalesce((select a.valor = 'true'::jsonb from public.plataforma_ajustes a
                                  where a.chave = 'mensagensPacote'), false));
end $$;

revoke all on function public.definir_mensagens_com_pagamento(boolean) from public, anon;
revoke all on function public.ajustes_da_plataforma() from public, anon;
grant execute on function public.definir_mensagens_com_pagamento(boolean) to authenticated;
grant execute on function public.ajustes_da_plataforma() to authenticated;
revoke all on function public.linha_pagamento(jsonb) from public, anon, authenticated;
-- Um sim ou não da plataforma: não é segredo, mas não há por que abrir à
-- internet sem login (portas.test.sql). Quem monta mensagem é o banco.
revoke all on function public.mensagens_com_pagamento() from public, anon;
grant execute on function public.mensagens_com_pagamento() to authenticated;
revoke all on function public.variaveis_pagamento(jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 7c) O LEMBRETE PARA O RESTAURANTE
--
-- "Precisamos colocar também para o dono do restaurante que tem um horário marcado
-- pra tal pessoa — lembrete. Que seja configurável."
--
-- O lembrete da seção 6 é da CLIENTE. Este é o do outro lado do balcão:
-- antes do atendimento, quem vai atender (ou o dono, ou os dois) recebe com
-- quem, o quê e a que horas.
--
-- ── O QUE O DONO ESCOLHE (cfg do restaurante) ────────────────────────────────────
--   notifLembreteEquipe      false   ⚠ DESLIGADO de fábrica: é mensagem nova,
--                                    custa e gasta a cota; ligar sozinho numa
--                                    publicação seria mandar o que ninguém pediu
--   notifLembreteEquipeMin   60      quantos minutos antes (o seu, separado do
--                                    da cliente)
--   notifLembreteEquipePara  'atende'  'atende', 'dono' ou 'ambos'
--
-- E cada pessoa pode desligar o seu em Equipe (`profissionais.notif_lembrete`).
--
-- ── ⚠ A CHAVE LEVA O DESTINO E A HORA ──────────────────────────────────────
-- 'lembrete_equipe:<agendamento>:<telefone>:<hora>'. Remarcou, trocou de
-- profissional, mudou o ajuste: o que não bate mais é cancelado, e o que deve
-- existir nasce com chave NOVA — a antiga, cancelada, continua ocupando a dela
-- na trava única. E refazer sem mudança nenhuma esbarra na própria chave: não
-- duplica.
-- ---------------------------------------------------------------------------

/* As variáveis, NA ORDEM do modelo `pedihub_lembrete_equipe`:
   {{1}} primeiro nome de QUEM RECEBE  {{2}} cliente (nome inteiro)
   {{3}} serviço  {{4}} quem atende  {{5}} data  {{6}} hora  {{7}} restaurante

   ⚠ O {{4}} existe porque quem recebe pode não ser quem atende: o dono
   recebendo o lembrete do horário da Bia precisa ler "Profissional: Bia". */
create or replace function public.variaveis_lembrete_equipe(
  p_agendamento uuid, p_destinatario uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare j jsonb; v_quem text;
begin
  j := public.pecas_agendamento(p_agendamento);
  if j is null then return null; end if;
  select coalesce(nullif(btrim(pr.apelido), ''), pr.nome) into v_quem
    from public.profissionais pr where pr.id = p_destinatario;
  -- (+ {{8}} valor e {{9}} forma de pagamento, só no `*_valor` — `variaveis_pagamento()`)
  return jsonb_build_array(
    public.variavel_limpa(coalesce(nullif(split_part(btrim(coalesce(v_quem, '')), ' ', 1), ''),
                                   'equipe')),
    public.variavel_limpa(j->>'cliente'), public.variavel_limpa(j->>'servico'),
    public.variavel_limpa(j->>'prof'),    public.variavel_limpa(j->>'data'),
    public.variavel_limpa(j->>'hora'),    public.variavel_limpa(j->>'casa'))
    || public.variaveis_pagamento(j);
end $$;

/* O mesmo, por extenso, para o histórico do painel. */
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
    -- A oitava e a nona (valor e pagamento) só existem com os modelos de
    -- pagamento ligados.
    case when jsonb_array_length(v) > 8
         then E'\n💰 Valor: ' || (v->>7) || E'\n💳 Pagamento: ' || (v->>8) else '' end);
end $$;

/* Põe na fila o que deve existir para este agendamento, e cancela o que não
   deve mais. Chamada na marcação, na confirmação, na remarcação, na troca de
   profissional e pela varredura do agendador. */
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

  /* Só horário CONFIRMADO, como o lembrete da cliente: pendente pode virar
     "não", e lembrar a equipe de um horário recusado é mandá-la esperar
     ninguém. Quando o dono confirma, o gatilho do 29 chama de novo. */
  if a.status = 'confirmado' and a.arquivado_em is null and a.inicio > now()
     and public.notif_liga(a.salao_id, 'notifLembreteEquipe', false) then
    v_min    := greatest(0, least(1440,
                  public.notif_num(a.salao_id, 'notifLembreteEquipeMin', 60)));
    v_quando := a.inicio - make_interval(mins => v_min);
    /* ⚠ A HORA DO LEMBRETE CHEGOU NÃO QUER DIZER "NÃO DEVE EXISTIR".
       Aqui estava `v_min > 0 and v_quando > now()`: na hora de sair, nenhum
       destinatário era montado, e o cancelamento logo abaixo tirava da fila
       o lembrete que ia sair. E a varredura (gerar_lembretes_equipe) roda
       ANTES de cada envio, para todo pendente — então o lembrete do restaurante
       era cancelado exatamente na hora dele, sempre. "Não chegou o lembrete
       do horário das 9h, só o resumo": o de 08:00 estava lá, cancelado.

       Agora quem recebe é montado com a hora chegada ou não; só o que é NOVO
       espera a hora ainda por vir. */
    v_chegou := v_quando <= now();

    if v_min > 0 then
      select coalesce(cfg->>'notifLembreteEquipePara', 'atende') into v_para
        from public.saloes where id = a.salao_id;
      if v_para not in ('atende', 'dono', 'ambos') then v_para := 'atende'; end if;

      -- Quem vai atender.
      if v_para in ('atende', 'ambos') then
        select pr.id, public.so_digitos(pr.telefone) into v_id, v_tel
          from public.profissionais pr
         where pr.id = a.profissional_id and pr.notif_lembrete;
        if v_tel is not null then
          v_ids := v_ids || v_id; v_tels := v_tels || v_tel;
        end if;
      end if;

      -- O dono: a ficha de profissional de quem tem o vínculo de dono (ou,
      -- sem dono com WhatsApp, de admin) — a mesma régua do resumo da casa.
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
        -- O dono que atende o próprio horário recebe UM lembrete, não dois.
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

  /* Sai da fila o que não vale mais: desligado, horário cancelado ou
     passado, outra pessoa recebendo, ou outra hora AINDA POR VIR. Com a hora
     do ajuste já chegada, o pendente de quem continua recebendo FICA — é o
     lembrete que vai sair agora, ou o de antes de o tempo mudar (tarde é
     melhor que nunca, a mesma regra do lembrete da cliente). */
  update public.notificacoes n
     set status = 'cancelado',
         motivo = 'o horário, quem atende ou o ajuste do lembrete mudou'
   where n.agendamento_id = a.id and n.tipo = 'lembrete_equipe'
     and n.status = 'pendente'
     and not (n.chave = any(v_chaves))
     and not (v_chegou and n.destino = any(v_tels));

  if v_chegou then
    /* O que o defeito acima cancelou na hora de sair, num horário que ainda
       vem: volta, e sai agora. Só a linha da hora e de quem recebe de hoje
       (a mesma chave) — a cancelada por outro motivo tem outra chave. */
    update public.notificacoes n
       set status = 'pendente', motivo = null, tentativas = 0, proxima_em = null,
           erro_codigo = null, erro_msg = null
     where n.agendamento_id = a.id and n.tipo = 'lembrete_equipe'
       and n.status = 'cancelado' and n.chave = any(v_chaves)
       and n.motivo = 'o horário, quem atende ou o ajuste do lembrete mudou';
    -- O de antes de o tempo mudar, ainda marcado para depois: sai agora, com
    -- o texto do horário de agora.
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
    /* ⚠ A MESMA CHAVE PODE VOLTAR. Trocou "quem recebe" de "quem atende"
       para "o dono" e depois para "os dois": o lembrete da profissional foi
       cancelado no meio do caminho e agora deve existir de novo — com a mesma
       chave, que a linha cancelada continua ocupando. `do nothing` deixava a
       profissional sem lembrete, calada. Revive SÓ o cancelado: o que já saiu
       (enviado, entregue, lido) não se manda duas vezes. */
    on conflict (salao_id, chave) do update
       set status = 'pendente', motivo = null, tentativas = 0, proxima_em = null,
           erro_codigo = null, erro_msg = null,
           corpo = excluded.corpo, variaveis = excluded.variaveis,
           profissional_id = excluded.profissional_id
     where public.notificacoes.status = 'cancelado';
  end loop;
end $$;

/* A varredura, de minuto em minuto (chamada pelo `gerar_resumos`, que o
   agendador já chama). Existe por um motivo só: AJUSTE MUDADO DEPOIS. O dono
   liga o lembrete hoje à noite e espera que os horários de amanhã — marcados
   na semana passada — sejam lembrados; nenhum gatilho de agendamento dispara
   por causa disso. E o inverso: desligou, o que estava na fila sai dela.

   Olha só as próximas 25 horas (o ajuste vai até 24h antes) e só o que ainda
   não tem lembrete vivo, mais o que está pendente — o resto não tem o que
   mudar. Devolve quantos agendamentos olhou. */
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

/* ── O LEMBRETE DA CLIENTE ACOMPANHA O AJUSTE ────────────────────────────
   "O lembrete chega uma hora antes" — com o restaurante em outro tempo. O lembrete
   da cliente era calculado UMA vez, quando o horário era marcado (ou
   remarcado): trocar "1 hora antes" por "24 horas antes" em Notificações não
   mexia em nenhum horário já marcado, e eles continuavam saindo 1 hora antes.
   Desligar também não tirava da fila o que já estava nela. O da equipe já
   tinha esta varredura; o da cliente, não.

   As regras, para um horário confirmado e ainda por vir:
     · lembrete desligado → o pendente sai da fila;
     · a hora nova ainda vem → o lembrete vai para ela (e o cancelado por
       ajuste volta), com o texto e as variáveis refeitos;
     · a hora nova já passou → o que estava marcado fica como está: tarde é
       melhor que nunca, e um lembrete novo para agora não nasce (a mesma
       regra de quem marca em cima da hora);
     · o que já saiu (enviando, enviado, entregue, lido, falhou) não se mexe. */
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

/* A varredura, junto da da equipe (de carona no `gerar_resumos`). Olha as
   próximas 25 horas — o ajuste vai até 24h antes, então todo horário entra
   aqui pelo menos uma hora antes do seu lembrete — e só o que está fora do
   lugar: desligado com pendente na fila, ou ligado com o lembrete longe da
   hora que o ajuste manda (e essa hora ainda por vir). Devolve quantos
   horários refez. */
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

-- ---------------------------------------------------------------------------
-- 8) O RESUMO ENTRA NA FILA
--
-- Chamada pelo agendador, de minuto em minuto. Para cada restaurante cujo horário
-- de resumo já chegou HOJE no fuso dele, cria a linha — uma por destinatário.
--
-- `p_agora` existe para o teste poder fixar o instante. Sem ele, esta função
-- só seria testável esperando dar oito da manhã.
--
-- A chave inclui o DIA, então rodar de minuto em minuto o dia inteiro cria
-- uma linha só: as outras 1.439 chamadas esbarram na chave única.
-- ---------------------------------------------------------------------------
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
  -- O lembrete para o restaurante (7c), de carona no agendador que já passa aqui
  -- de minuto em minuto: liga e desliga valem sem esperar novo agendamento.
  perform public.gerar_lembretes_equipe();
  -- E o da cliente: trocar "1 hora antes" por "24 horas antes" vale também
  -- para quem já estava marcado.
  perform public.gerar_lembretes_cliente();
  -- E o horário cujo sinal não chegou no prazo volta a ficar livre (09, 1e).
  perform public.liberar_sinais_vencidos();

  for s in select id, coalesce(fuso, 'America/Sao_Paulo') as fuso from public.saloes
            where status = 'ativo'
  loop
    if not public.notif_liga(s.id, 'notifResumo', false) then continue; end if;

    v_fuso := s.fuso;
    v_hoje := (p_agora at time zone v_fuso)::date;
    v_hora := public.notif_num(s.id, 'notifResumoHora', 8);

    -- Ainda não deu a hora no restaurante.
    if extract(hour from (p_agora at time zone v_fuso))::int < v_hora then
      continue;
    end if;

    v_periodo := coalesce(
      (select cfg->>'notifResumoPeriodo' from public.saloes where id = s.id), 'dia');
    if v_periodo not in ('dia','manha','tarde') then v_periodo := 'dia'; end if;

    -- ── O dono, com a visão que o tamanho da casa pede ────────────────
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

    /* ── Cada profissional, a agenda dele ──────────────────────────────
       Só quando a casa tem mais de um: com uma pessoa só, o resumo do dono
       ACIMA já é a agenda dela, e mandar os dois seria mandar a mesma lista
       duas vezes e cobrar duas mensagens. */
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
-- ⚠ O worker fala com o banco como `service_role`, e o `revoke ... from
-- public` acima tira o acesso dele junto. Sem este grant, o worker acorda
-- de minuto em minuto e leva 42501 em todas as chamadas — com a fila cheia.
grant execute on function public.gerar_resumos(timestamptz) to service_role;

/* ── ⚠ AS QUATRO QUE ESTAVAM ABERTAS ────────────────────────────────────────
   Estas funções são `security definer` de propósito: os gatilhos precisam
   passar por cima do RLS para montar a mensagem de um agendamento que ainda
   está nascendo. E nenhuma delas confere permissão, porque quem as chama já
   está no contexto certo.

   O que faltou foi isto aqui. No Postgres, função nova nasce EXECUTÁVEL POR
   TODO MUNDO — e uma `security definer` sem `revoke` é um buraco pronto.

   Ficaram abertas ao `anon` por uma fase inteira. O caminho era:

     página pública → vitrine(slug) devolve o id do restaurante
                    → texto_resumo(id, null, data)
                    → a agenda do dia inteira, com nome de cliente

   Sem login, com a chave publicável que está no config.js por desenho. Dava
   para varrer a agenda de qualquer restaurante do sistema, dia por dia.

   Nenhuma tela chama estas funções — só gatilhos e o `gerar_resumos`, que
   rodam como dono e continuam passando. O `tests/portas.test.sql` passou a
   cobrar isto sozinho, para não depender de eu lembrar da próxima vez. */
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

-- ###########################################################################
-- ## 22_cotas.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 22: as cotas do plano e o consumo de mensagem
--
-- ── O QUE JÁ EXISTIA, E POR QUE ESTE ARQUIVO NÃO REESCREVE NADA ───────────
-- O sistema já tinha o mecanismo certo: `planos.recursos` é um jsonb, e
-- `recurso_num()` / `recurso_bool()` leem uma chave dele. `max_profissionais`
-- já é aplicado por gatilho, e `agendamentos_mes` também. Nada disso muda.
--
-- O que faltava eram três cotas — cliente, serviço e mensagem — e um
-- contador de consumo. Entram como CHAVES NOVAS no mesmo jsonb, aplicadas
-- pelo mesmo padrão de gatilho. Nenhum número novo espalhado pelo código: a
-- lista está na seção 1 e em mais lugar nenhum.
--
-- ── UMA DIVERGÊNCIA QUE PRECISA FICAR ESCRITA ─────────────────────────────
-- O pedido descreve quatro planos — START, ESSENCIAL, PRO e MARKETING, de
-- R$ 0 a R$ 159,90. O sistema no ar tem SETE, de R$ 57 a R$ 297, com restaurante
-- assinando. Renomear e reprecificar plano de quem já paga é decisão
-- comercial, não técnica, e desfazer isso depois é bem mais caro do que
-- fazer.
--
-- Então este arquivo implementa a ESTRUTURA que o pedido descreve — cota
-- central, configurável, sem número solto — sobre os planos que existem. As
-- cotas foram mapeadas por tamanho: o grátis recebe as do START, e os pagos
-- recebem escala crescente até o Restaurante. Trocar qualquer uma é editar a
-- seção 1.
--
-- ── O QUE NÃO ENTRA AQUI ──────────────────────────────────────────────────
-- Nada apaga dado. O item 33 do pedido é regra deste arquivo: se o restaurante
-- descer de plano e ficar acima do teto, o que existe CONTINUA existindo — só
-- não dá para incluir mais. Nenhum gatilho deste arquivo faz delete.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) AS COTAS, NUM LUGAR SÓ
--
-- `max_clientes`, `max_servicos` e `mensagens_mes` entram no `recursos` de
-- cada plano. Ausente = sem teto, que é a convenção que `recurso_num()` já
-- usava para `agendamentos_mes`.
--
-- `mensagens_mes: 0` é diferente de ausente: zero quer dizer "este plano não
-- tem WhatsApp", e é o que o pedido pede para o START.
-- ---------------------------------------------------------------------------
update public.planos set recursos = recursos || jsonb_build_object(
    'max_clientes',   30, 'max_servicos',   5, 'mensagens_mes',   0,
    'agendamentos_mes', 20)
  where codigo = 'gratuito';

/* ── O GRÁTIS É SÓ PARA CONHECER, E O BÁSICO É O SISTEMA SEM MENSAGEM ──────
   Pedido do dono: "o plano grátis tem que ser bem limitado, mas bem limitado
   mesmo" — antes ele tinha o sistema inteiro menos a mensagem, e quem não
   precisa de lembrete nunca pagaria.

     Grátis     R$ 0      1 profissional, 20 horários/mês, 30 clientes,
                          5 serviços, sem produtos; agenda, clientes e o link
                          simples (sem personalizar, com o selo PediHub)
     Básico     R$ 49,90  1 profissional, o sistema inteiro, sem mensagens
                          automáticas (o botão manual do WhatsApp segue)
     Essencial  R$ 97     o Básico + 500 mensagens

   Os módulos travados no Grátis viram chaves de `recursos`, conferidas pelo
   banco (`exigir_recurso`, logo abaixo): caixa (com comanda), relatorios, loja
   (produtos no link), pacotes, cupons, aparencia. Nada se apaga: quem desce
   para o Grátis guarda tudo, só não lança coisa nova no que travou. */
/* A TRAVA DE MÓDULO POR PLANO. O Grátis é só para conhecer (agenda, clientes
   e o link simples); caixa, relatórios, produtos, pacotes, cupons e a
   aparência do link são do Básico para cima (logo abaixo). Quem recusa é o
   banco — num gatilho ou no começo da função —, nunca só a tela: o console
   do navegador não passa por aba escondida. Chave ausente no plano = não. */
create or replace function public.exigir_recurso(p_salao uuid, p_chave text, p_nome text)
returns void language plpgsql stable set search_path = public as $$
begin
  if not coalesce(public.recurso_bool(p_salao, p_chave), false) then
    raise exception '% está disponível a partir do plano Básico.', p_nome
      using errcode = 'check_violation';
  end if;
end $$;

/* OS DIAS DE TESTE, NO DIA DO RESTAURANTE. O prazo do teste grátis passou a ser
   contado no fuso do restaurante (criar_salao, 03): depois das 21h em Brasília o
   servidor já está no dia seguinte, e a conta pelo `current_date` dele dava
   um dia a menos. A vista é refeita AQUI, num módulo, e não só no 03: é este
   arquivo que entra também no caminho de quem atualiza (98_modulos). */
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

/* O PLANO, PARA A EQUIPE. A assinatura só o gestor lê (preço e vencimento são
   conta do dono). Sem ela, a tela da recepção e da profissional achava que o
   restaurante estava no Grátis e trancava o caixa de quem paga o Básico. Isto
   devolve SÓ o código do plano em vigor — nada de preço, nada de data — e só
   para quem é da equipe daquele restaurante. */
create or replace function public.plano_do_salao(p_salao uuid)
returns text language sql stable security definer set search_path = public as $$
  select case when public.e_equipe(p_salao) then public.plano_efetivo(p_salao) end
$$;
revoke all on function public.plano_do_salao(uuid) from public, anon;
grant execute on function public.plano_do_salao(uuid) to authenticated;

insert into public.planos (codigo, nome, max_profissionais, preco_mes, ordem, recursos)
values ('basico', 'Básico', 1, 49.90, 2, '{}'::jsonb)
on conflict (codigo) do update set nome = excluded.nome;
-- preço é decisão comercial: não reseta. O NOME volta sempre — colado uma vez
-- com os acentos trocados, só assim o "Básico" se conserta colando de novo.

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

/* ── A FRANQUIA DE MENSAGENS, REVISTA PELO USO DE VERDADE ─────────────────
   Cada atendimento gasta duas mensagens da cliente (confirmação e lembrete).
   Com 300, um profissional sozinho que atende 6 por dia acabava a franquia no
   fim do mês — e o lembrete é justamente o que ele paga para ter. A conta
   nova cobre ~300–350 por profissional, que é o que a cliente gasta:

     Teste grátis   100   (7 dias; custo máximo ~R$ 5 por teste)
     Essencial      500   Dupla   800   Time  1.100
     Equipe       2.000   Restaurante 3.600

   A ~R$ 0,05 por mensagem, a franquia usada inteira fica entre 26% e 36% da
   mensalidade — e quase ninguém usa inteira. Quando chega ao fim, as do restaurante
   param antes (seção 2b), e as últimas ficam para a cliente. */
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

-- ---------------------------------------------------------------------------
-- 1b) A ESCADA DE PREÇO, RECALCULADA PELO CUSTO REAL
--
-- ── O DEFEITO QUE ESTAVA NA TABELA ────────────────────────────────────────
-- A franquia de mensagem subia mais rápido que o preço, então a margem PIORAVA
-- conforme o cliente crescia — o contrário do que uma escada de planos deve
-- fazer. Com a mensagem de utilidade a R$ 0,045 no Brasil:
--
--                    antes                        depois
--   Individual  R$  57 / 300 msgs = 31,6% de custo    R$  97 / 300 = 13,9%
--   Duo         R$  87 / 600      = 41,4%             R$ 157 / 500 = 14,3%
--   Time        R$ 127 /1000      = 47,2%             R$ 197 / 700 = 16,0%
--   Equipe      R$ 187 /1500      = 48,1%  ←pior      R$ 297 /1200 = 18,2%
--   Restaurante       R$ 297 /2000      = 40,4%             R$ 497 /2200 = 19,9%
--
-- O Equipe entregava quase METADE da mensalidade em WhatsApp. E o Restaurante dava
-- 20 vagas por R$ 297 — R$ 14,85 por profissional, o cliente maior sendo o
-- pior negócio.
--
-- ── POR QUE COM `where preco_mes = <o valor antigo>` ──────────────────────
-- O `insert ... on conflict` do 01_schema NÃO atualiza `preco_mes`, e isso é
-- deliberado: preço é decisão comercial e não pode ser resetado por recolagem.
-- Esta migração respeita a mesma regra. Ela casa pelo preço ANTIGO, então roda
-- uma vez; se amanhã você mudar um preço à mão, recolar isto não desfaz.
-- ---------------------------------------------------------------------------

/* ⚠ Reduzir vaga de plano em uso deixaria restaurante acima do teto. O Restaurante vai de
   20 para 12 vagas, e o Equipe de 5 para 6 (esse só cresce, é seguro).

   Nenhum gatilho deste projeto desativa profissional — quem está acima do teto
   continua trabalhando, só não cadastra mais. Ainda assim, cortar vaga de
   alguém que está usando é decisão comercial, não migração: esta trava recusa
   a mudança inteira em vez de fazer isso em silêncio. */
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
    /* ⚠ `||` e não literais colados. Concatenação implícita ('a' 'b') só vale
       com quebra de linha entre eles — e este arquivo tem que sobreviver a ser
       colado NUMA LINHA SÓ, que é como ele chega quando alguém copia no
       celular. O teste de colagem pegou isto na primeira execução. */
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

-- ---------------------------------------------------------------------------
-- 2) O CONSUMO DO MÊS
--
-- Conta o que SAIU, não o que foi criado. Uma mensagem parada na fila porque
-- a conta da Meta ainda não existe não gasta cota de ninguém — e no dia em
-- que passar a sair, aí sim conta.
--
-- O mês é o do RESTAURANTE. Sem isso, um envio das 22h do dia 31 em São Paulo
-- cairia no mês seguinte, porque o servidor fala UTC. É o mesmo cuidado do
-- `checar_limite_agendamentos`, e o mesmo defeito que já apareceu duas vezes
-- neste projeto.
--
-- ⚠ O resumo do dia conta UM, com dez atendimentos dentro — e conta um porque
-- é uma linha, não porque exista um contador especial para ele.
-- ---------------------------------------------------------------------------
/* ⚠ E A CAMPANHA CONTA TAMBÉM (2c). Mensagem de campanha sai pelo mesmo
   número e é paga do mesmo jeito; uma franquia que não a contasse seria uma
   franquia com porta dos fundos. Hoje nenhuma sai (nenhum plano libera),
   então o número não muda — mas no dia em que liberar, já conta. */
/* ── O MÊS DA FRANQUIA É O DA ASSINATURA ──────────────────────────────────
   "Conta a partir do dia da assinatura." Antes o contador zerava todo dia 1º:
   quem assinava no dia 20 tinha as 500 por dez dias, e outras 500 no dia 1º.
   Agora o mês vai do dia da assinatura ao mesmo dia do mês seguinte.

   A âncora é o `vence_em`: o pagamento o leva para o mesmo dia do mês
   seguinte (13_cobranca), então o dia dele É o dia da assinatura. Pagar
   adiantado não zera nada — o vencimento só anda um mês, e o dia fica.
   Pagar atrasado recomeça de hoje, e a franquia também.

     · assinatura ativa com vencimento → do dia do vencimento, mês a mês;
     · teste grátis → o teste inteiro num ciclo só, até o dia seguinte ao
       fim dele (as 100 são do teste, e o último dia não ganha outras 100);
     · o resto (Grátis, sem vencimento) → o mês do calendário, como antes.

   Dia 31 em mês curto vira o último dia do mês: os dois limites saem da
   MESMA âncora (âncora menos k meses), então um ciclo termina exatamente
   onde o seguinte começa. Devolve o começo e o fim, no fuso do restaurante.
   `p_hoje` existe para o teste poder fixar o dia. */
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

/* O teto do plano. Null = sem teto; zero = plano sem WhatsApp. Os dois são
   estados legítimos e diferentes, e quem lê precisa distinguir. */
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

-- Nem quem tem conta chama estas três: o uso e o teto de UM restaurante são dele,
-- e conta qualquer um cria. Quem lê é o `uso_do_plano()`, que confere o
-- gestor, e o worker (service_role). Ver o 57_plano_fechado.sql.
revoke all on function public.mensagens_no_mes(uuid) from public, anon, authenticated;
revoke all on function public.teto_mensagens(uuid)   from public, anon, authenticated;
revoke all on function public.pode_enviar(uuid)      from public, anon, authenticated;
grant execute on function public.mensagens_no_mes(uuid) to service_role;
grant execute on function public.teto_mensagens(uuid)   to service_role;
grant execute on function public.pode_enviar(uuid)      to service_role;

-- ---------------------------------------------------------------------------
-- 2b) A RESERVA DA CLIENTE
--
-- Quando a franquia está no fim, nem toda mensagem vale o mesmo. A cliente
-- que não recebe o lembrete é a que falta; o restaurante tem a agenda aberta no
-- celular. Então as mensagens PARA O RESTAURANTE — aviso de horário novo, lembrete
-- para o restaurante, resumo do dia — usam até 90% da franquia, e os últimos 10%
-- ficam só para a confirmação e o lembrete da cliente.
--
-- No teto, para tudo, como antes: a franquia é o que o plano paga, e passar
-- dela é custo que ninguém cobriu.
--
-- Tipo que não seja da cliente cai na regra do restaurante, inclusive um que ainda
-- não existe: errar para o lado de gastar menos.
-- ---------------------------------------------------------------------------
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

-- Só o worker (service_role) e o `uso_do_plano()` (security definer) leem.
revoke all on function public.teto_mensagens_salao(uuid)   from public, anon, authenticated;
revoke all on function public.pode_enviar_tipo(uuid, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2c) A CAMPANHA NÃO PASSA POR FORA DO LIMITE
--
-- As campanhas (promoção, aniversário — 10_campanhas) tinham fila própria, e
-- o `fila_proxima()` não perguntava por cota nenhuma: um restaurante no Grátis,
-- pelo console do navegador, montava uma campanha para a clientela inteira
-- e ela sairia pelo número do PediHub, sem limite e sem contar no mês —
-- e mensagem de promoção é a mais cara (~R$ 0,35) e a que mais arrisca o
-- número, que é um só para todos os restaurantes. Não há tela de campanha hoje;
-- a porta estava aberta pelo banco.
--
-- Agora: campanha só sai se o PLANO tiver `campanhas_whatsapp` ligado (nenhum
-- tem — ausente é não), e ainda assim dentro da franquia, pela regra das
-- mensagens do restaurante (para nos 90%, a reserva fica para a cliente). Quem
-- confere é o banco, no `iniciar_campanha()` e no `fila_proxima()` — a tela
-- não decide nada.
-- ---------------------------------------------------------------------------
create or replace function public.campanha_liberada(p_salao uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.recurso_bool(p_salao, 'campanhas_whatsapp')
     and public.pode_enviar_tipo(p_salao, 'campanha')
$$;
revoke all on function public.campanha_liberada(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3) OS TETOS DE CADASTRO
--
-- Mesmo padrão do `max_profissionais` que já existia: gatilho `before insert`,
-- que sai na primeira linha quando o plano não tem teto.
--
-- ⚠ Só no INSERT. Editar uma ficha que já existe não pode ser bloqueado por
-- cota — senão o restaurante que desceu de plano fica sem conseguir corrigir o
-- telefone da própria cliente, que é castigo sem propósito.
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 4) O QUE A TELA "MEU PLANO" MOSTRA
--
-- Um jsonb só, pelo mesmo motivo do `painel_hoje()`: quatro perguntas em
-- quatro chamadas seriam quatro idas ao servidor para montar uma tela.
--
-- Devolve usado e teto de cada coisa. Teto null vira null no jsonb — a tela
-- desenha "sem limite" em vez de uma barra que nunca enche.
-- ---------------------------------------------------------------------------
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
      -- até onde vão as do restaurante; o resto é a reserva da cliente (22, 2b)
      'tetoSalao', public.teto_mensagens_salao(p_salao)));
end $$;

revoke all on function public.uso_do_plano(uuid) from public, anon;
grant execute on function public.uso_do_plano(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 5) A FILA, DO LADO DO WORKER
--
-- ⚠ TUDO NESTA SEÇÃO É SÓ PARA `service_role`.
--
-- Estas funções contornam o RLS de propósito: o worker não é dono de restaurante
-- nenhum e precisa atender todos. Se alguma aparecer concedida a
-- `authenticated`, dá para varrer o telefone de qualquer restaurante da plataforma.
-- ---------------------------------------------------------------------------

/* Pega o próximo da fila e marca 'enviando' NA MESMA transação.

   `for update skip locked` é o que torna isto seguro com mais de um worker:
   quem chega depois pula a linha travada em vez de esperar por ela, e a
   mesma mensagem nunca é entregue duas vezes.

   Três filtros que não são detalhe:

     · hora chegada — `quando <= now()`;
     · não venceu — mensagem parada há mais de seis horas NÃO sai. "Seu
       horário é daqui a duas horas", entregue no dia seguinte, é pior que
       silêncio;
     · o restaurante pode enviar — cota do plano, conferida AQUI, no servidor. A
       tela também mostra, mas quem recusa é esta linha. Conferida POR TIPO:
       perto do fim, as do restaurante param antes e as da cliente seguem (2b).

   E um quarto, que as seis horas não pegavam: a mensagem de um horário que
   JÁ COMEÇOU não sai. Um lembrete das 12h para as 14h, parado pela
   franquia, ainda estava "dentro do prazo" às 17h — e sairia, se um
   `falhou` devolvesse crédito, três horas depois do atendimento. */
/* ⚠ O tipo de retorno mudou: entrou `modelo` e `variaveis`. Postgres não troca
   assinatura de função que devolve tabela com `create or replace` — tem que
   derrubar antes. */
drop function if exists public.notificacao_proxima(int);
create or replace function public.notificacao_proxima(p_lote int default 1)
returns table (id uuid, salao_id uuid, destino text, corpo text, tipo text,
               modelo text, variaveis jsonb)
language plpgsql security definer set search_path = public as $$
begin
  -- Primeiro, aposenta o que venceu: sai da fila sem sair para ninguém.
  update public.notificacoes
     set status = 'cancelado', motivo = 'venceu antes de ser enviada'
   where status = 'pendente' and quando < now() - interval '6 hours';

  -- E o que é de um horário que já começou. O resumo não tem agendamento
  -- (fala do dia inteiro) e por isso não entra aqui. Os tipos vão escritos
  -- para que uma mensagem futura de DEPOIS do atendimento não caia nisto.
  update public.notificacoes n
     set status = 'cancelado', motivo = 'o horário já passou'
    from public.agendamentos a
   where n.status = 'pendente'
     and n.tipo in ('confirmacao', 'lembrete', 'novo', 'lembrete_equipe')
     and n.agendamento_id = a.id
     and a.inicio <= now();

  /* ⚠ A MENSAGEM QUE FICOU "ENVIANDO" E NINGUÉM RESPONDEU.

     O worker marca 'enviando' aqui e só depois manda e devolve o resultado.
     Se ele cair no meio — o teto de tempo da plataforma, a rede na hora de
     gravar o resultado —, a linha ficava 'enviando' PARA SEMPRE: não saía,
     não era cancelada pelos filtros de cima (que só olham 'pendente') e o
     histórico do painel dizia "enviando" eternamente. Achado pelo caça-bug.

     Por isso a tomada abaixo deixa um PRAZO em `proxima_em` (dez minutos,
     muito acima dos segundos de um envio), e aqui o que passou do prazo vira
     'falhou' — e não volta para a fila. A mensagem pode ter chegado: o envio
     começou, só a resposta se perdeu. Repetir arriscaria a cliente receber
     duas vezes; marcar 'enviado' seria afirmar o que não se sabe. Então
     'falhou', com o motivo escrito, e sem `enviado_em` — não gasta franquia.

     A linha antiga, presa antes deste prazo existir, tem `proxima_em` nulo:
     ela cai pela hora marcada, uma hora depois. */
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
       /* ⚠ O SERVIÇO AINDA NÃO CHEGOU. O painel grava o agendamento e os
          serviços dele em duas chamadas, uma logo depois da outra. Tomada
          entre as duas, a confirmação saía com "Serviço: atendimento" e o
          valor sem os itens. Espera até um minuto pelos serviços — com a
          fila passando a cada 15 segundos, cair nesse intervalo deixou de
          ser raro. Agendamento que nunca terá serviço sai depois do minuto. */
       and not (n.agendamento_id is not null
                and n.quando > now() - interval '1 minute'
                and not exists (select 1 from public.agendamento_servicos s
                                 where s.agendamento_id = n.agendamento_id))
     order by n.quando
     limit greatest(1, p_lote)
     for update skip locked)
  update public.notificacoes n
     set status = 'enviando', tentativas = n.tentativas + 1,
         proxima_em = now() + interval '10 minutes'   -- o prazo de cima
    from alvo
   where n.id = alvo.id
  returning n.id, n.salao_id, n.destino, n.corpo, n.tipo,
            n.modelo, n.variaveis;
end $$;

/* O worker devolve o que aconteceu. `enviado_em` só é carimbado no sucesso —
   é dele que sai o consumo do mês, e carimbar no erro faria a falha custar
   cota.

   Três tentativas, com espera crescente. Depois disso a mensagem é dada por
   perdida: retentar para sempre é como uma fila entope. */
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

/* O webhook de status da Meta casa pelo `wam_id`. Três avisos entram por aqui:

     delivered → entregue
     read      → lido
     failed    → falhou

   ── POR QUE O `failed` VALE MAIS DO QUE PARECE ─────────────────────────────
   Os dois primeiros são informação. O terceiro é correção.

   `failed` é a Meta dizendo que ACEITOU a mensagem — devolveu `wam_id`, e por
   isso a linha já está 'enviado' e já custou cota — e depois não conseguiu
   entregar: número que não tem WhatsApp, bloqueio, aparelho que nunca voltou.
   Sem tratá-lo, a linha diz "enviado" para sempre, e o restaurante continua achando
   que avisou.

   E a cota volta sozinha: `mensagens_no_mes()` conta só enviado/entregue/
   lido, então sair para 'falhou' devolve o crédito sem nenhuma conta a mais.
   Mensagem que não chegou não pode custar.

   `sent` chega junto e é ignorado de propósito: o worker já escreveu
   'enviado' quando a API respondeu OK, e é ele quem sabe a hora certa. */
drop function if exists public.notificacao_status(text, text);
create or replace function public.notificacao_status(
  p_wam_id text, p_status text,
  p_codigo text default null, p_msg text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  /* Só cai para 'falhou' quem ainda está em 'enviado'. Depois de entregue ou
     lido, um `failed` atrasado é ruído: a mensagem chegou, e alguém leu. */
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
     -- Nunca para trás: 'lido' não volta a ser 'entregue' se o webhook
     -- chegar fora de ordem, o que a Meta não garante.
     and status in ('enviado','entregue')
     and (p_status = 'lido' or status = 'enviado');
end $$;

revoke all on function public.notificacao_proxima(int)
  from public, anon, authenticated;
revoke all on function public.notificacao_resultado(uuid, boolean, text, text, text)
  from public, anon, authenticated;
revoke all on function public.notificacao_status(text, text, text, text)
  from public, anon, authenticated;

/* ⚠ E de volta para quem precisa. O worker e o webhook falam como
   `service_role`, e o `revoke ... from public` acima tira o acesso dele
   junto — ser função de borda não dá privilégio nenhum: `service_role`
   contorna o RLS, não a permissão de EXECUTE. */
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

-- ###########################################################################
-- ## 23_assinatura_cartao.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 23: assinatura no cartão, que se renova sozinha
--
-- ── O PROBLEMA QUE ISTO RESOLVE ───────────────────────────────────────────
-- Pix não renova. Todo mês o dono do restaurante precisa lembrar, abrir o painel,
-- gerar um Pix e pagar. Uma parte simplesmente não faz — e essa parte não sai
-- por insatisfação, sai por atrito. É a pior forma de perder cliente, porque
-- não aparece em lugar nenhum: some.
--
-- As duas funções do fim do 13_cobranca.sql (`assinaturas_a_vencer`,
-- `vencer_cobrancas`) existem para correr atrás desse esquecimento. Elas são
-- o reconhecimento do problema em código.
--
-- ── O DESENHO, E POR QUE ESTE E NÃO O OUTRO ───────────────────────────────
-- Assinaturas do Mercado Pago (pré-aprovação), NÃO tokenização de cartão.
--
-- O dono autoriza uma vez, numa página do próprio Mercado Pago. Nenhum dado
-- de cartão encosta no PediHub: não há formulário de cartão no nosso HTML,
-- não há número de cartão passando pelo nosso servidor, e não há nós
-- respondendo se algo vazar. O que volta para cá é um identificador.
--
-- De quebra, quem lida com cartão vencido, cartão trocado, tentativa que
-- falhou e nova tentativa é o Mercado Pago. Essa lista inteira é código que
-- não existe aqui.
--
-- ── O QUE ESTE ARQUIVO REAPROVEITA ────────────────────────────────────────
-- Quase tudo. Uma cobrança recorrente é só mais um pagamento:
--
--   registrar_pagamento()   idempotente pelo mp_id único, confere o valor,
--                           estende vence_em em um mês, e soma ao saldo de
--                           quem paga antes de vencer
--   cobrancas               uma linha por pagamento, com `metodo`
--   webhook-mp              o HMAC e a releitura na API já valem igual
--
-- ── ⚠ O BURACO QUE A AUDITORIA ACHOU ──────────────────────────────────────
-- Na SEGUNDA cobrança do cartão, o Mercado Pago avisa um pagamento que não
-- tem cobrança nossa: `abrir_cobranca()` só roda quando alguém clica, e
-- ninguém clica no mês 2.
--
-- `registrar_pagamento()` responderia `cobranca_desconhecida` e a assinatura
-- NÃO renovaria. O mês 1 funcionaria e o mês 2 falharia em silêncio — defeito
-- que só aparece trinta dias depois, com o restaurante achando que está em dia.
--
-- É por isso que existe `registrar_recorrencia()` aqui: ela CRIA a linha do
-- mês a partir da pré-aprovação e só então entrega para o caminho que já
-- funciona. A idempotência continua vindo do `mp_id` único, não de lógica
-- nova.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O CARTÃO ENTRA NO DOMÍNIO
-- ---------------------------------------------------------------------------

/* `metodo` era um check de dois valores. Boleto continua aceito de propósito
   — saiu da VENDA, não do histórico, e cobrança antiga precisa continuar
   sendo lida. Ver a nota no abrir_cobranca(). */
alter table public.cobrancas drop constraint if exists cobrancas_metodo_check;
alter table public.cobrancas
  add constraint cobrancas_metodo_check
  check (metodo in ('pix','boleto','cartao'));

/* ── ⚠ A COBRANÇA DE CARTÃO NÃO OCUPA A VAGA DA PENDENTE ──────────────────
   O `ux_cobranca_aberta` garante UMA cobrança pendente por restaurante. O motivo
   dele está escrito no 13_cobranca.sql, e é sobre o dono CLICANDO: sem o
   índice, cada clique em "Assinar" abria um Pix novo, e ele ficava com seis
   na mão sem saber qual valia.

   Cobrança de cartão não é clicada — é o registro de uma tentativa
   automática. E o teste mostrou o estrago de deixá-la disputar a mesma vaga:
   uma recorrência recusada fica `pendente`, e a cobrança do MÊS SEGUINTE bate
   no índice, a função estoura, o webhook devolve 500, o Mercado Pago reenvia
   para sempre — e a assinatura nunca mais renova.

   Um mês falhando travaria todos os seguintes. O índice passa a valer só para
   o que o dono pode pagar na mão; a de cartão morre sozinha pelo
   `vencer_cobrancas()`. */
drop index if exists public.ux_cobranca_aberta;
create unique index if not exists ux_cobranca_aberta
  on public.cobrancas(salao_id)
  where (status = 'pendente' and metodo <> 'cartao');

/* E pelo mesmo motivo ela não aparece como "pague isto" no painel: não tem
   Pix para copiar nem boleto para abrir, e mostrar uma cobrança que o dono
   não tem como pagar é pedir para ele ligar perguntando o que fazer. */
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

/* O vínculo com a assinatura recorrente lá no Mercado Pago.

   Fica em `assinaturas` e não em `cobrancas` porque é UM por restaurante e dura
   enquanto o cartão durar — cobranças são muitas, uma por mês. */
alter table public.assinaturas
  add column if not exists mp_preapproval text;
alter table public.assinaturas
  add column if not exists cartao_desde timestamptz;

/* Único: uma pré-aprovação pertence a um restaurante só. Sem isto, um aviso
   recorrente casaria com dois restaurantes e estenderia o plano do errado. */
create unique index if not exists ux_assinatura_preapproval
  on public.assinaturas(mp_preapproval)
  where mp_preapproval is not null;

-- ---------------------------------------------------------------------------
-- 2) PEDIR, LIGAR E DESLIGAR O CARTÃO
--
-- Três momentos, e vale reparar em qual deles NÃO liga nada:
--
--   preparar_cartao   o dono clicou. Confere permissão e devolve à borda o
--                     preço e o e-mail do pagador. Não escreve nada.
--   ligar_cartao      o Mercado Pago confirmou a autorização. Só o webhook.
--   cancelar_cartao   o dono desistiu da renovação automática.
-- ---------------------------------------------------------------------------

/* ⚠ POR QUE ISTO EXISTE EM VEZ DE A BORDA MONTAR O PEDIDO SOZINHA.
   Ela precisa de três coisas para falar com o Mercado Pago: se esta pessoa
   pode assinar por este restaurante, quanto custa o plano, e para qual e-mail
   endereçar a assinatura. As três moram no banco, e as três já têm dono aqui.

   O preço em especial: `transaction_amount` da pré-aprovação é o valor que
   vai ser debitado todo mês, para sempre. Se ele viesse do navegador, o
   checkout seria um formulário onde o cliente escolhe a própria mensalidade —
   e desta vez de forma recorrente. É a mesma regra do `abrir_cobranca()`.

   Ela é `stable` e não escreve: quem escreve é o webhook, depois. */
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
  -- Com o preço especial do restaurante, se houver (13_cobranca, 1b), e os módulos
  -- adicionais dele (46_adicionais): a mensalidade do cartão nasce aqui e se
  -- repete todo mês.
  if v_preco is not null then v_preco := public.valor_da_mensalidade(p_salao, p_plano); end if;
  if v_preco is null then
    raise exception 'Plano não encontrado.' using errcode = 'check_violation';
  end if;
  if v_preco <= 0 then
    raise exception 'Este plano não é pago.' using errcode = 'check_violation';
  end if;

  /* ⚠ E SEM LINHA EM `assinaturas` NÃO SE CRIA PRÉ-APROVAÇÃO NENHUMA.

     Esta é a metade que PREVINE; o `returning` do `ligar_cartao` é a metade
     que denuncia. Sem ela, um restaurante sem assinatura passava por aqui, a borda
     criava a pré-aprovação no Mercado Pago, e o cartão do dono começava a ser
     debitado todo mês — sem linha nenhuma para o `registrar_recorrencia`
     encontrar depois. Cobrança de verdade, renovação nenhuma.

     A conferência é pela LINHA, não pela coluna: `mp_preapproval` nulo é o
     estado legítimo de quem ainda não pôs cartão. */
  select mp_preapproval into v_pre
    from public.assinaturas where salao_id = p_salao;
  if not found then
    raise exception 'Este restaurante não tem assinatura para renovar.'
      using errcode = 'check_violation';
  end if;

  v_pag := public.dados_do_pagador(p_salao);

  /* `jaLigado` é o que faz a borda recusar em vez de criar uma segunda
     pré-aprovação. Duas ativas no mesmo restaurante é cobrança dobrada todo mês, e
     o dono só descobre na fatura. Trocar de plano no cartão é cancelar e
     assinar de novo — dois cliques, e nenhum deles cobra em duplicidade. */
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

  /* ⚠ Uma pré-aprovação já usada por OUTRO restaurante é sinal de id trocado no
     caminho, não de renovação. Recusa em vez de mover plano alheio. */
  select salao_id into v_dono from public.assinaturas
   where mp_preapproval = p_preapproval;
  if v_dono is not null and v_dono <> p_salao then
    return jsonb_build_object('ok', false, 'motivo', 'preapproval_de_outro');
  end if;

  /* ⚠ E o restaurante que JÁ TEM uma pré-aprovação não troca por outra por baixo.

     Sobrescrever aqui seria o pior desfecho silencioso do módulo: as duas
     continuam ativas no Mercado Pago, as duas debitam todo mês, e a gente
     perde o identificador da primeira — que é justamente o que a borda
     precisa para cancelá-la. O dono descobre na fatura, e ninguém consegue
     desligar a cobrança que sobrou.

     O mesmo aviso chegando de novo NÃO cai aqui: o Mercado Pago reenvia com o
     mesmo id, e id igual passa direto para o update, que é idempotente. Só id
     DIFERENTE é recusado — e isso a borda já impede antes, no
     `preparar_cartao`. Se chegar mesmo assim, é anomalia, e anomalia tem que
     aparecer no log em vez de virar cobrança dobrada. */
  select mp_preapproval into v_atual from public.assinaturas
   where salao_id = p_salao;
  if v_atual is not null and v_atual <> p_preapproval then
    return jsonb_build_object('ok', false, 'motivo', 'ja_tem_outro');
  end if;

  /* ⚠ E O `returning` NÃO É ENFEITE: sem ele, esta função respondia
     `{"ok": true}` depois de atualizar ZERO linhas.

     Um restaurante sem linha em `assinaturas` fazia o UPDATE não achar nada, e a
     função jurava ter ligado. O webhook gravava sucesso no log, o Mercado Pago
     passava a debitar o cartão todo mês, e o `registrar_recorrencia` nunca
     achava esse restaurante — respondia `preapproval_desconhecida` para sempre. O
     dono pagava e o plano vencia assim mesmo, sem nada no sistema explicando.

     "Não deveria acontecer" não é mecanismo. Quando acontecer, a função tem
     que dizer, e é este `returning` que faz ela dizer. */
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

/* ⚠ O IDENTIFICADOR DA PRÉ-APROVAÇÃO, PARA A BORDA PODER CANCELAR NA FONTE.

   Cancelar só aqui no banco não cancela nada: quem debita o cartão todo mês é
   o Mercado Pago, e ele não lê a nossa tabela. Um `cancelar_cartao()` sozinho
   daria o pior desfecho possível — o painel dizendo "renovação desligada" e a
   fatura do dono continuando a vir, todo mês, sem nada no sistema explicando.

   Então a ordem é: a borda LÊ o id aqui, cancela lá, e só depois chama o
   `cancelar_cartao()`. Efeito externo primeiro, estado local depois. Se o
   Mercado Pago recusar, nada mudou deste lado e o dono pode tentar de novo —
   não há o que desfazer.

   Ela é separada do `meu_cartao()` de propósito: aquele é a tela do dono e
   NÃO devolve o identificador. Este devolve, e por isso está fechado para o
   navegador. Um `p_quem` inventado no console viraria o id que move a
   assinatura de qualquer restaurante. */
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

/* Desligar. O plano NÃO cai na hora: o dono pagou o mês, e o mês é dele.
   Cancelar aqui só interrompe a renovação — `vence_em` continua valendo, e
   quando chegar lá a assinatura vence como qualquer outra. */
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

  /* Mesmo `returning` do `ligar_cartao`, pelo mesmo motivo — e aqui o estrago
     é ainda mais direto: a borda só limpa o nosso lado DEPOIS de o Mercado
     Pago confirmar o cancelamento, e confia neste retorno para dizer ao dono
     que desligou. Um `ok` sem linha tocada seria a tela afirmando o oposto do
     que o banco sabe. */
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

/* ⚠ E QUANDO O CANCELAMENTO VEM DO OUTRO LADO.

   O dono pode cancelar a assinatura dentro da conta dele no Mercado Pago, sem
   passar pelo nosso painel. E o Mercado Pago cancela sozinho depois de
   tentativas demais num cartão que não passa.

   Nos dois casos o débito para e ninguém nos avisa por dentro. Se o
   `mp_preapproval` continuasse preenchido, o `assinaturas_a_vencer()` seguiria
   pulando este restaurante — "está no cartão, renova sozinho" — e ele venceria em
   silêncio, sem cobrança, sem lembrete e sem ninguém entender por quê. É
   exatamente o silêncio que aquelas funções existem para quebrar.

   Por isso esta é chamada pelo webhook, com o id que veio da API deles, e NÃO
   pede `p_quem`: não há pessoa nenhuma nesse caminho. A permissão dela é ser
   inalcançável de fora — só `service_role`, e só por um identificador que o
   Mercado Pago devolveu. */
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
    -- Aviso de uma assinatura que não é deste sistema, ou repetido depois de
    -- já termos desligado. A borda responde 200 assim mesmo.
    return jsonb_build_object('ok', true, 'motivo', 'nada_a_desligar');
  end if;

  return jsonb_build_object('ok', true, 'salao', v_salao);
end $$;

-- ---------------------------------------------------------------------------
-- 3) A COBRANÇA DO MÊS
--
-- ⚠ Esta é a função que o buraco da auditoria exigiu. Ver o cabeçalho.
--
-- O Mercado Pago manda um pagamento por mês, cada um com id próprio, e nenhum
-- deles tem cobrança nossa esperando. Aqui a linha nasce — com o preço lido
-- do PLANO, nunca do aviso — e o resto é o caminho que já existia.
-- ---------------------------------------------------------------------------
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
    -- Aviso de uma assinatura que não é deste sistema. A borda responde 200
    -- assim mesmo: 4xx faz o Mercado Pago reenviar para sempre.
    return jsonb_build_object('ok', false, 'motivo', 'preapproval_desconhecida');
  end if;

  /* Já registrado? O mesmo aviso chega várias vezes por desenho. A trava é o
     `mp_id` único da tabela, e conferir aqui evita até criar a linha. */
  if exists (select 1 from public.cobrancas where mp_id = p_mp_id) then
    return jsonb_build_object('ok', true, 'motivo', 'ja_registrada');
  end if;

  -- O mesmo preço que a pré-aprovação nasceu (13_cobranca, 1b): sem isso o
  -- restaurante de preço especial teria a 2ª mensalidade recusada por divergir.
  if coalesce(public.preco_do_plano(a.salao_id, a.plano), 0) <= 0 then
    return jsonb_build_object('ok', false, 'motivo', 'plano_sem_preco');
  end if;
  -- E com os módulos adicionais: a composição que bate com o que o Mercado
  -- Pago cobrou (46_adicionais, `itens_que_batem`).
  v_itens := public.itens_que_batem(a.salao_id, a.plano, p_valor);
  v_preco := public.soma_dos_itens(v_itens);

  /* ⚠ A linha nasce com o preço do PLANO, e o `registrar_pagamento` logo
     abaixo compara com o que veio da API do Mercado Pago. Se divergirem, ele
     recusa — é a mesma trava que impede pagar R$ 57 e levar o plano de
     R$ 497, agora valendo também para a recorrência. */
  insert into public.cobrancas
    (salao_id, plano, valor, metodo, status, vence_em, mp_id, mp_status, itens)
  values (a.salao_id, a.plano, v_preco, 'cartao', 'pendente',
          now() + interval '7 days', p_mp_id, p_status, v_itens);

  -- E daqui em diante é o caminho de sempre: ele confere o valor, marca a
  -- cobrança como paga e estende `vence_em` em um mês.
  return public.registrar_pagamento(p_mp_id, p_valor, p_status);
end $$;

-- ---------------------------------------------------------------------------
-- 4) QUEM ESTÁ NO CARTÃO NÃO É COBRADO POR PIX
--
-- Sem isto, o dono que acabou de pôr o cartão receberia, cinco dias antes do
-- vencimento, um aviso pedindo para gerar um Pix — de uma conta que vai ser
-- debitada sozinha. Ele pagaria duas vezes, e a culpa seria nossa.
-- ---------------------------------------------------------------------------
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
     -- O cartão renova sozinho. Quem está nele não tem o que fazer.
     and a.mp_preapproval is null
     /* ⚠ E a cobrança de CARTÃO não conta como "já tem uma pendente".
        Este é o terceiro lugar do projeto que precisa da mesma distinção — o
        índice de cobrança aberta e o `minha_cobranca` são os outros dois. A
        regra é sempre a mesma: pendente que o dono PODE PAGAR na mão suprime
        a cobrança; tentativa automática de cartão, não.
        Sem isto, um restaurante que saiu do cartão com uma recorrência recusada
        atrás ficava invisível na lista de renovação — e vencia sem ninguém
        avisar, que é exatamente o silêncio que estas funções existem para
        quebrar. */
     and not exists (
       select 1 from public.cobrancas c
        where c.salao_id = a.salao_id and c.status = 'pendente'
          and c.metodo <> 'cartao'
          and c.vence_em > now())
   order by a.vence_em;
$$;

-- ---------------------------------------------------------------------------
-- 5) O QUE A TELA PRECISA SABER
--
-- Só leitura, e só do próprio restaurante. O `mp_preapproval` NÃO sai daqui: é o
-- identificador que move dinheiro no Mercado Pago, e a tela não precisa dele
-- para nada — só precisa saber que existe.
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 6) QUEM PODE CHAMAR O QUÊ
--
-- `ligar_cartao` e `registrar_recorrencia` movem assinatura: só a borda.
-- `cancelar_cartao` e `preparar_cartao` conferem o `p_quem` por dentro, mas
-- quem chama continua sendo a borda — o painel não fala com o banco sobre
-- dinheiro. E `preparar_cartao`, que nem escreve, fica igualmente fechada:
-- ela devolve o e-mail do dono, e um `p_quem` inventado no navegador viraria
-- uma consulta de e-mail de qualquer restaurante pelo id.
--
-- ⚠ E o `grant ... to service_role` ao lado de cada revoke. Sem ele, o
-- `revoke ... from public` tranca a porta com o carteiro do lado de fora, e
-- o produto responde 42501 em produção sem nenhum teste reprovar. Já
-- aconteceu neste projeto, com oito funções. O `bordas.test.sql` cobra.
-- ---------------------------------------------------------------------------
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

-- A tela lê a sua própria situação; a função já confere `e_gestor`.
revoke all on function public.meu_cartao(uuid) from public, anon;
grant execute on function public.meu_cartao(uuid) to authenticated, service_role;

comment on function public.registrar_recorrencia(text, text, numeric, text) is
  'A cobrança mensal do cartão: cria a linha do mês e entrega ao registrar_pagamento.';
comment on function public.meu_cartao(uuid) is
  'Se o restaurante está no cartão e quando é a próxima. Não devolve o id da pré-aprovação.';

-- ###########################################################################
-- ## 24_produtos.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 24: produtos que o restaurante vende
--
-- ── O QUE ESTE ARQUIVO DESTRAVA ───────────────────────────────────────────
-- A tabela `public.produtos` existe desde o 01_schema, a comanda já vende
-- produto, e a escada do 16_comissao já calcula comissão sobre produto.
--
-- Só que NÃO HAVIA TELA PARA CADASTRAR UM. O painel lê `bd.produtos` em três
-- lugares e o seletor de produtos da comanda está sempre vazio, porque não
-- existe por onde criar. Metade de uma função construída, e morta na água.
--
-- Este módulo é a metade que faltava: as colunas que a tela precisa, o teto
-- por plano no mesmo mecanismo das outras cotas, e o produto entrando na tela
-- "Meu Plano" ao lado de clientes e serviços.
--
-- ── ⚠ `venda_online` NASCE FALSO, E ISSO É DECISÃO ────────────────────────
-- Em `servicos` o equivalente (`aceita_online`) nasce TRUE, e está certo: um
-- serviço é cadastrado para ser marcado.
--
-- Produto é outra coisa. Os que já existirem foram cadastrados para o caixa
-- interno, e publicá-los sozinho na internet seria o SISTEMA tomando uma
-- decisão que é do dono — inclusive sobre coisas que ele pode não querer
-- anunciar, ou cujo preço de vitrine é outro. Quem liga, liga na mão.
--
-- ── O QUE NÃO ESTÁ AQUI ───────────────────────────────────────────────────
-- A loja na página da cliente é a fase seguinte, e ela tem uma asserção que
-- vale dinheiro: `custo` e `comissao_pct` NÃO podem sair na vitrine. `custo` é
-- quanto o dono paga pelo produto; publicar isso entrega a margem dele a
-- qualquer concorrente que abra a página. Quando a `vitrine()` passar a
-- devolver produtos, vai nomear campo por campo, nunca a linha inteira.
--
-- E o `estoque` continua DECORATIVO: nada no sistema o diminui, nem a comanda.
-- Ele serve, por enquanto, para o dono se organizar. Fazer a comanda dar baixa
-- é trabalho separado, útil sozinho, e é o que transforma esse número em
-- verdade.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) AS COLUNAS QUE A TELA PRECISA
-- ---------------------------------------------------------------------------

/* A foto é o que faz a cliente escolher — mesmo papel que `servicos.foto`, e
   mesmo formato: a URL pública do balde `salao`, com a chave
   `<salao_id>/produto-<produto_id>.jpg`.

   Não precisa de policy nova: a do 04_imagens confere apenas a PRIMEIRA pasta
   do caminho (o uuid do restaurante), então qualquer nome de arquivo dentro dela já
   está coberto. */
alter table public.produtos add column if not exists foto text;

/* "Shampoo" não vende; "shampoo sem sal, 300ml, para cabelo com química"
   vende. Anulável: restaurante pequeno começa sem escrever nada. */
alter table public.produtos add column if not exists descricao text;

/* A categoria: "Tratamento de cabelo", "Perfumaria". Texto livre, como a dos
   serviços — o painel sugere as que o restaurante já usa, para a mesma não sair
   escrita de dois jeitos. Na loja do link vira a fileira de filtros embaixo
   da busca. Anulável: produto sem categoria aparece em "Todos".

   ⚠ Tem que nascer AQUI, antes do 25: a `vitrine()` é função SQL, que
   resolve as colunas na hora em que é criada — sem a coluna, ela não instala. */
alter table public.produtos add column if not exists categoria text;

alter table public.produtos
  add column if not exists venda_online boolean not null default false;

/* A busca da tela e do RLS é sempre por restaurante. Sem índice, cada leitura varre
   a tabela inteira da plataforma — o que num banco compartilhado por muitos
   restaurantes deixa de ser detalhe assim que o primeiro catálogo cresce. */
create index if not exists ix_produto_salao
  on public.produtos(salao_id) where ativo;

comment on column public.produtos.venda_online is
  'Se aparece na loja da página pública. Nasce falso de propósito.';

-- ---------------------------------------------------------------------------
-- 2) O TETO POR PLANO
--
-- Mesmo mecanismo de `max_clientes` e `max_servicos`: uma chave no
-- `planos.recursos`, lida por `recurso_num()`. Ausente quer dizer sem teto, e
-- é a convenção que este projeto já usa.
--
-- Os números acompanham os de serviço. Catálogo não custa nada ao sistema —
-- o teto existe para o plano Grátis não virar hospedagem de catálogo, não
-- para espremer quem paga.
-- ---------------------------------------------------------------------------
-- O Grátis não tem produto nenhum (22_cotas: o Grátis é só para conhecer).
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

/* Só no INSERT, como os outros tetos deste projeto. Cobrar no UPDATE deixaria
   um restaurante que baixou de plano sem conseguir sequer CORRIGIR o preço do que
   já cadastrou — o teto passaria a punir quem está tentando se ajustar. */
drop trigger if exists tg_limite_produtos on public.produtos;
create trigger tg_limite_produtos before insert on public.produtos
  for each row execute function public.checar_limite_produtos();

-- ---------------------------------------------------------------------------
-- 3) PRODUTOS NA TELA "MEU PLANO"
--
-- A função inteira é reescrita porque ela devolve um jsonb montado à mão e
-- ganhou uma chave. Sem isto o dono bate no teto sem nunca ter visto uma barra
-- se encher — que é o pior jeito de descobrir um limite.
-- ---------------------------------------------------------------------------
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
      -- até onde vão as do restaurante; o resto é a reserva da cliente (22, 2b)
      'tetoSalao', public.teto_mensagens_salao(p_salao),
      -- o dia em que a franquia renova: o mês conta da assinatura (22). No
      -- teste grátis não renova nada (vira o Grátis, sem mensagem), e
      -- "renova em" seria promessa.
      'renovaEm', (select (c.fim at time zone coalesce(s.fuso, 'America/Sao_Paulo'))::date
                     from public.ciclo_mensagens(p_salao) c, public.saloes s
                    where s.id = p_salao
                      and not exists (select 1 from public.assinaturas a
                                       where a.salao_id = p_salao and a.status = 'trial'))));
end $$;

revoke all on function public.uso_do_plano(uuid) from public, anon;
grant execute on function public.uso_do_plano(uuid) to authenticated;

/* O gatilho roda como dono, e é o que o `portas.test.sql` cobra de TODO
   gatilho deste projeto: sem `security definer` ele rodaria como quem fez o
   INSERT, e exigiria que a própria dona do restaurante tivesse permissão de executar
   `recurso_num()`. Já aconteceu aqui, com o `comanda_numera`, e quebrou abrir
   comanda em produção. */
revoke all on function public.checar_limite_produtos() from public, anon, authenticated;

-- ###########################################################################
-- ## 25_loja.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 25: a loja na página da cliente
--
-- A cliente vê os produtos que o dono marcou, põe no carrinho, e manda o
-- pedido pelo WhatsApp DELA. Não há checkout, não há pagamento na página, e
-- não há pedido gravado: quem fecha a venda é a conversa.
--
-- ── POR QUE O CARRINHO NÃO PASSA PELA NOSSA API DO WHATSAPP ───────────────
-- Porque o link `wa.me` abre o WhatsApp da PRÓPRIA cliente. Isso custa zero,
-- não depende de modelo aprovado nem da verificação da Meta, e — o que mais
-- importa — é ela quem escreve primeiro. Isso abre a janela de 24 horas, e o
-- dono pode responder à vontade: negociar, combinar entrega, mandar o Pix.
--
-- Pela nossa API seria uma mensagem de negócio para o dono: custo por envio,
-- modelo aprovado, e ele SEM PODER RESPONDER pelo mesmo caminho.
--
-- ── ⚠ E UMA COISA QUE NÃO DÁ PARA IMPEDIR ────────────────────────────────
-- A mensagem é montada na tela e entregue ao WhatsApp da cliente, onde ela
-- pode editar o texto antes de enviar. O preço que chega ao dono NÃO é
-- vinculante; quem confere é ele, ao montar a comanda.
--
-- Isso não é defeito a consertar: é a consequência de o pedido ser uma
-- conversa. É, também, mais um motivo para isto não ser um checkout — num
-- checkout o preço teria que valer, e aqui ele não tem como valer.
--
-- Este arquivo só reescreve a `vitrine()`. Ela é uma função SQL monolítica:
-- não há como acrescentar uma chave sem reapresentá-la inteira — e por isso
-- ela foi RECORTADA do 06_vitrine.sql por script, não redigitada. Cópia
-- inteira à mão é onde se perde uma linha sem ninguém notar, e o
-- `loja.test.sql` cobra que nenhuma chave antiga sumiu.
-- ===========================================================================

/* ── ⚠ UMA COLUNA QUE NÃO É DESTE MÓDULO, E MESMO ASSIM MORA AQUI ──────────
   `servicos.dias` é do 31_dias_servico.sql — é lá que a regra vive, com a
   explicação inteira. Só a DECLARAÇÃO precisa vir antes, e é por um motivo do
   Postgres, não de arquitetura: `create or replace function` de função SQL
   COMPILA o corpo na hora. A `vitrine()` logo abaixo lê `v.dias`, então sem a
   coluna já existente ela nem chega a ser criada — o install para com
   "column v.dias does not exist".

   Declarar no 31 não resolve: nas DUAS montagens (00_tudo e 98_modulos) o 25
   roda antes do 31. Aconteceu exatamente assim, e o banco recusou o arquivo
   inteiro.

   `if not exists` deixa a linha inofensiva: num banco que já tem a coluna ela
   não faz nada, e o 31 não a declara de novo para não haver duas verdades
   sobre o mesmo tipo. */
alter table public.servicos
  add column if not exists dias smallint[];

/* ── ⚠ E A TABELA DAS REGRAS DE PREÇO, PELA MESMÍSSIMA RAZÃO ──────────────
   A `vitrine()` logo abaixo lê `precos_regras` para montar o "a partir de" e
   a lista de regras que a página usa. Corpo de função SQL compila na hora:
   sem a tabela já existente, a `vitrine()` nem chega a ser criada e o install
   inteiro para com "relation public.precos_regras does not exist".

   Aconteceu exatamente assim — nos dois pacotes, e também na colagem em linha
   única. Declarar só no 33 não resolve: nas duas montagens o 25 roda antes.

   O dono da funcionalidade continua sendo o 33: é lá que estão o RLS, as
   policies, os grants, a escada de preço e o gatilho. Aqui fica só o que a
   `vitrine()` precisa enxergar para compilar. */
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

/* Pelo mesmo motivo, a do 32_produto_cadastro.sql: o preço pode ficar
   escondido da cliente sem o produto sumir da loja. Padrão `true`, que é o
   que a loja sempre fez — nenhum produto que já existe muda de comportamento. */
alter table public.produtos
  add column if not exists preco_visivel boolean not null default true;

create or replace function public.vitrine(p_slug text)
returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'salao', jsonb_build_object(
      'id', s.id, 'slug', s.slug, 'nome', s.nome, 'tipo', s.tipo,
      -- "Feito com PediHub" no rodapé do link simples (Grátis, 22_cotas).
      'selo', not coalesce(public.recurso_bool(s.id, 'aparencia'), false),
      'logo', s.logo, 'capa', s.capa,
      'telefone', s.telefone, 'whatsapp', s.whatsapp,
      'endereco', s.endereco, 'fuso', s.fuso,
      -- A tela precisa saber até quando desenhar o calendário. Sai daqui
      -- pronto, já com o limite aplicado, para a tela não ter que repetir a
      -- regra — e não ter como discordar dela.
      'diasLiberados', public.dias_liberados(s.id),

      /* ── A APARÊNCIA QUE O RESTAURANTE ESCOLHEU ──────────────────────────────
         Só as três chaves visuais, nomeadas uma a uma — nunca o `cfg`
         inteiro. `cfg` é jsonb e vai crescer; devolvê-lo por atacado
         significa publicar para qualquer visitante toda configuração que
         alguém puser lá no futuro, sem ninguém decidir isso. Chave nova só
         aparece aqui se for escrita aqui, de propósito.

         Nulo quer dizer "não escolheu", e a tela usa o padrão dela — assim
         restaurante antigo, criado antes disto existir, continua bonito sem
         precisar de migração. */
      'cor',  c.cfg->>'cor',
      'tema', c.cfg->>'tema',
      /* ── ⚠ AS QUATRO PENEIRAS, E POR QUE NENHUMA USA `::` DIRETO ──────
         `'abacaxi'::boolean` e `'abacaxi'::int` LEVANTAM no Postgres — não
         devolvem nulo. Dentro da `vitrine()` isso não é "o ajuste não pega":
         é a função inteira caindo, e ela é a ÚNICA porta da página da
         cliente. A casa sai do ar por um caractere, com o link que o restaurante
         mandou no WhatsApp.

         Medido, uma chave por vez, num banco de verdade: as quatro derrubavam
         a `vitrine()`. Eram as últimas — o `loja` e o `usaServicos` já tinham
         sido peneirados; estas ficaram para trás porque eu consertei a que
         estava mexendo e não varri o resto.

         ⚠ E O LADO SEGURO NÃO É O MESMO NOS QUATRO.

         `brilho` nasce LIGADO: lixo deixa ligado, que é o visual de hoje.
         `precoNaCapa` nasce DESLIGADO, e a peneira é invertida — só publica
         preço quem escreveu exatamente que quer. Lixo aqui não pode revelar
         valor que o dono não mandou mostrar; é o único dos quatro em que o
         erro custa dinheiro.
         `capaFoco` e `veu` são números sem padrão: lixo vira nulo, e a página
         usa o que ela já usava quando a chave não existia. */
      'precoNaCapa', lower(btrim(coalesce(c.cfg->>'precoNaCapa', 'false')))
                       in ('true', 't', '1', 'yes', 'sim'),
      -- A imagem de fundo da página, que o dono anexa em Identidade visual.
      -- Mora no `cfg` e não numa coluna própria de propósito: `cfg` é jsonb
      -- e já existe, então nenhum restaurante precisa de migração de tabela.
      'fundo', c.cfg->>'fundo',
      -- O brilho do botão principal. Ausente quer dizer LIGADO: é o padrão, e
      -- assim restaurante criado antes disto existir já nasce com ele.
      'brilho', lower(btrim(coalesce(c.cfg->>'brilho', 'true')))
                  not in ('false', 'f', '0', 'no', 'nao', 'não'),
      -- A letra do nome na capa. Nulo = a tela decide pelo tipo do negócio.
      'letra', c.cfg->>'letra',
      /* De onde sai o slide da capa: 'servicos' (as fotos dos serviços) ou
         'galeria' (as mídias que o dono subiu). E a galeria em si — uma
         lista de {url, tipo, legenda}. Vem nomeada, como todo o resto: o
         `cfg` inteiro nunca é devolvido. */
      'slideDe', c.cfg->>'slideDe',
      'galeria', coalesce(c.cfg->'galeria', '[]'::jsonb),
      -- Enquadramento da foto de capa (0 = topo à vista, 100 = pé) e quanto
      -- da imagem de fundo aparece por baixo do véu. Nulo = o padrão da tela.
      'capaFoco', case when c.cfg->>'capaFoco' ~ '^[0-9]+$'
                       then (c.cfg->>'capaFoco')::int end,
      'veu', case when c.cfg->>'veu' ~ '^[0-9]+$'
                  then (c.cfg->>'veu')::int end,
      /* Quanto os cartões fecham sobre a foto de fundo: 'auto', 'vidro' ou
         'fechado'. Nulo = 'auto', que é o que a tela faz sozinha — então
         restaurante criado antes disto não precisa de migração nenhuma.

         ⚠ Precisa ESTAR AQUI para existir. O `cfg` inteiro nunca é
         devolvido, cada chave é nomeada uma a uma, e ajuste que não aparece
         nesta lista fica preso no painel: o dono escolhe, o painel grava, a
         prévia obedece, e a página da cliente nunca fica sabendo. */
      'cartoes', c.cfg->>'cartoes',

      /* A FORMA do cartão de serviço: `reta` (o de sempre) ou
         `elegante`. Ausente vale `reta`, então restaurante criado antes
         disto existir não muda de aparência e não há migração.

         ⚠ É outro eixo, e não um valor de `cartoes`. Aquele decide o
         quanto o cartão FECHA sobre a foto de capa; este decide a
         forma. Juntar os dois tornaria impossível pedir moldura
         elegante com fundo de vidro. */
      'moldura', coalesce(c.cfg->>'moldura', 'reta'),

      /* ── ⚠ OS DOIS MÓDULOS DA CASA ────────────────────────────────────
         `usaServicos` e `loja` dizem com o que o estabelecimento trabalha:
         agenda, loja, ou as duas. Os dois nascem LIGADOS — é o que todo restaurante
         já é hoje, e nenhum deles muda de comportamento por causa destas
         linhas.

         `loja` já existia e já peneirava a lista de produtos lá embaixo. Era
         meio interruptor: o banco o respeitava, nenhuma tela o ligava, e a
         página da cliente nem o lia. Agora ele é a outra metade de um par, e
         a capa se monta a partir dos dois. Ausente = ligada, porque os
         PRODUTOS já nascem fechados um a um — exigir dois "sim" faria o dono
         marcar o produto e não entender por que nada apareceu.

         ⚠ E O NOME É `usaServicos`, NÃO `servicos`. A vitrine já devolve uma
         chave `servicos` — é a LISTA. Duas coisas diferentes com o mesmo nome
         no mesmo objeto é o tipo de colisão que compila, roda, e entrega a
         lista onde alguém esperava um sim/não.

         ⚠ E A PENEIRA É DE TEXTO, NÃO `::boolean`. Estava `(...)::boolean`
         aqui — copiado sem pensar quando o `loja` nasceu, e sem consequência
         enquanto NENHUMA TELA escrevia a chave: o `cfg` só continha o que o
         painel punha, e o painel não punha nada. A partir de agora o dono
         liga e desliga isto, e `'abacaxi'::boolean` LEVANTA no Postgres — não
         devolve nulo. Um `cfg` com lixo derrubaria a `vitrine()` inteira, que
         é a única porta da página da cliente: a casa toda sairia do ar por um
         caractere.

         É a mesma armadilha do `antecedenciaMin` com `'abc'::int` no 14, e a
         mesma resposta do `usa_comanda()` no 29 — a terceira vez que ela
         aparece neste projeto. Só desliga quem escreveu exatamente que quer
         desligar; qualquer outra coisa deixa ligado, que é o lado seguro.

         (Inline, e não uma chamada ao `usa_comanda()`: esta é uma função SQL,
         que compila o corpo na hora, e o 29 roda DEPOIS do 25 nos dois
         pacotes. Chamar dali seria a mesma pedra do `v.dias` lá em cima.) */
      'loja', lower(btrim(coalesce(c.cfg->>'loja', 'true')))
                not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'usaServicos', lower(btrim(coalesce(c.cfg->>'usaServicos', 'true')))
                       not in ('false', 'f', '0', 'no', 'nao', 'não'),

      /* ── OS SERVIÇOS QUE APARECEM NA CAPA ─────────────────────────────
         Lista de ids que o dono marcou como destaque. Um restaurante com vinte
         serviços não cabe numa primeira dobra de celular: sem escolha, a
         capa vira um catálogo que ninguém rola até o fim, e o serviço que
         paga a conta fica embaixo do que ninguém pede.

         ⚠ VAZIO NÃO QUER DIZER "NENHUM", quer dizer "não escolhi" — e aí a
         capa decide sozinha (os primeiros, com foto na frente). Tratar vazio
         como "esconda tudo" deixaria sem vitrine todo restaurante que já existe, no
         dia da atualização, sem ninguém ter pedido.

         Fica no `cfg`, e não numa coluna de `servicos`, porque é uma decisão
         da CAPA: qual é a vitrine desta casa. Em `servicos.destaque` ela
         viraria uma propriedade do serviço, e a mesma pergunta voltaria no
         dia em que a capa quisesse ORDEM — que o id numa lista já dá de
         graça, e uma coluna booleana não dá. */
      'destaques', coalesce(c.cfg->'destaques', '[]'::jsonb),

      /* ── DE QUANTO EM QUANTO TEMPO O LINK OFERECE HORÁRIO ─────────────
         15, 30 ou 60 minutos. Ausente vale 15, que é o que a agenda sempre
         fez — restaurante que já usa o sistema não pode acordar com a lista de
         horários diferente sem ter pedido.

         ⚠ ISTO É APARÊNCIA, NÃO DISPONIBILIDADE. A `horarios_livres()`
         continua calculando de 15 em 15, e é ela que decide o que EXISTE.
         Este número só RALEIA a lista que a cliente vê: um encaixe de 08:15
         lançado no balcão continua valendo, e a recepção continua podendo
         marcar em qualquer minuto.

         ⚠ E O CAST PASSA POR UMA PENEIRA DE TEXTO, de propósito.
         `(c.cfg->>'passoHorarios')::int` com lixo dentro — "abc", ou uma
         string vazia gravada por engano — não devolve nulo: ele LEVANTA
         ERRO, e a `vitrine()` inteira morre junto. Quer dizer: a página da
         cliente deixaria de abrir por causa de um valor torto numa chave de
         aparência. É armadilha velha conhecida deste projeto, e a saída é
         sempre a mesma — comparar como texto antes de converter. */
      'passoHorarios', case
        when c.cfg->>'passoHorarios' in ('15','30','60')
          then (c.cfg->>'passoHorarios')::int else 15 end,
      /* O restaurante pede senha para marcar ("Exigir senha", Meu negócio)?
         Ausente = não: todo restaurante que já existe segue como sempre. Booleano
         pela peneira de texto, como o `fitaBrilho` abaixo. */
      'exigeSenha', lower(btrim(coalesce(c.cfg->>'exigeSenha', 'false')))
                      in ('true', 't', '1', 'sim', 'yes'),

      /* ── A CAMADA DE PERSONALIZAÇÃO POR ESTABELECIMENTO ────────────────
         Cinco chaves, e as cinco AUSENTES no restaurante que nunca mexeu — que é
         o estado de todo restaurante que já existe. Ausente aqui não é "vazio": é
         "faça como sempre fez", e a página da cliente trata assim.

         ⚠ `cores` É UM OBJETO COM BURACOS, DE PROPÓSITO. Cada cor que o dono
         NÃO escolheu fica de fora, e a tela a calcula a partir da principal,
         como faz desde sempre — medindo contraste para decidir a letra. Se
         gravássemos as nove sempre, a conta de hoje congelaria dentro do
         restaurante, e melhorar o cálculo depois não chegaria em ninguém.

         `modo` ausente vale `atual`: o visual de hoje, sem nada novo ligado.
         É o que garante que ninguém acorde com a página diferente. */
      'cores',     coalesce(c.cfg->'cores', '{}'::jsonb),
      'modo',      coalesce(c.cfg->>'modo', 'atual'),
      'logoForma', coalesce(c.cfg->>'logoForma', 'circular'),
      -- A espessura do anel em volta da logo. `media` é o que a página fazia
      -- antes desta escolha existir, então restaurante que nunca mexeu não muda.
      'logoBorda', coalesce(c.cfg->>'logoBorda', 'media'),
      -- A forma da caixa do carrossel. `panoramico` é o 16/8 de antes.
      'slideForma', coalesce(c.cfg->>'slideForma', 'panoramico'),
      /* ── A FITA DO CARRINHO, EM METAL ─────────────────────────────────
         Cinco chaves, e as cinco AUSENTES no restaurante que nunca mexeu. Ausente
         não quer dizer "desligado": quer dizer "o metal de fábrica", que é o
         mesmo do botão de agendar.

         ⚠ `fitaBrilho` SAI COMO BOOLEANO, com a peneira de letra. Não é
         capricho: é a mesma armadilha do `loja` logo acima, e aqui ela morde
         mais fácil porque esta chave é gravada por um botão de dois estados
         — se alguém um dia gravar a string "nao" em vez de `false`, um
         `::boolean` derruba a `vitrine()` inteira. */
      'fitaMetal',  coalesce(c.cfg->>'fitaMetal', 'media'),
      'fitaBrilho', lower(btrim(coalesce(c.cfg->>'fitaBrilho', 'true')))
                      not in ('false', 'f', '0', 'no', 'nao', 'não'),
      'fitaTempo',  coalesce(c.cfg->>'fitaTempo', 'media'),
      /* Sem coalesce: nulo é "não escolhi", e a página herda a cor do botão.
         Um padrão aqui seria uma cor cravada no banco. */
      'fitaCor',    c.cfg->>'fitaCor',
      'fitaBorda',  coalesce(c.cfg->>'fitaBorda', 'reta'),
      'fundoTipo', coalesce(c.cfg->>'fundoTipo', 'cor'),
      'gradiente', c.cfg->>'gradiente'
    )
    /* ── HORÁRIOS, PAGAMENTOS E A APRESENTAÇÃO ──────────────────────────────
       Num SEGUNDO jsonb_build_object, somado ao primeiro com `||`. Função no
       Postgres aceita no máximo 100 argumentos, e o objeto de cima já passa
       de 70 — mais uma rodada de chaves ali e a vitrine() inteira deixaria
       de compilar, levando junto a página de todos os restaurantes.

       Nenhum cast: o que não for objeto vira nulo, e a página peneira de novo
       (funcionamento.js). `::jsonb` ou `::int` em texto do dono já derrubou a
       vitrine inteira neste projeto, mais de uma vez. */
    || jsonb_build_object(
      'funcionamento', case when jsonb_typeof(c.cfg->'funcionamento') = 'object'
                            then c.cfg->'funcionamento' end,
      'pagamentos',    case when jsonb_typeof(c.cfg->'pagamentos') = 'object'
                            then c.cfg->'pagamentos' end,
      'sobre',     nullif(left(btrim(coalesce(c.cfg->>'sobre', '')), 600), ''),
      'instagram', nullif(left(regexp_replace(coalesce(c.cfg->>'instagram', ''),
                                              '[^A-Za-z0-9._]', '', 'g'), 30), ''),
      /* Onde a foto de capa encontra o fundo. Só `reta` sai daqui; ausente
         (nulo) é o arco de sempre, então restaurante que nunca escolheu não muda. */
      'capaForma', case when c.cfg->>'capaForma' = 'reta' then 'reta' end,
      /* O estilo dos atalhos (Pagamentos, Horários, Informações). Só objeto
         passa, sem cast nenhum: os números são peneirados na página. Nulo é
         o cartão com borda de sempre. */
      'atalhos', case when jsonb_typeof(c.cfg->'atalhos') = 'object'
                      then c.cfg->'atalhos' end,
      /* O acabamento do botão de baixo ("Agendar horário" fixo no pé):
         metal e faixa de luz. Só objeto passa, como os atalhos; a página
         peneira os valores (aplicarRodape). Nulo é o botão liso de sempre. */
      'rodape', case when jsonb_typeof(c.cfg->'rodape') = 'object'
                     then c.cfg->'rodape' end,
      /* O botão "Ver produtos" igual ao Agendar horário. Só 'metal' sai;
         nulo é o discreto de sempre. */
      'botaoProdutos', case when c.cfg->>'botaoProdutos' = 'metal' then 'metal' end,
      /* ── COM UMA PESSOA SÓ NO SERVIÇO, PULAR O "COM QUEM?" ──────────────
         O dono escolhe em Meu restaurante. Nasce DESLIGADO: a tela aparece, com
         a única pessoa já marcada — é o que o link faz hoje. A peneira é de
         texto, como a do `precoNaCapa`: `'abacaxi'::boolean` LEVANTARIA e
         derrubaria a `vitrine()` inteira; aqui lixo só mostra a tela. */
      'pularComQuem', lower(btrim(coalesce(c.cfg->>'pularComQuem', 'false')))
                        in ('true', 't', '1', 'yes', 'sim'),
      /* ── A ABERTURA COM O LOGO ─────────────────────────────────────────
         O dono escolhe em Aparência → Abertura. Só objeto passa, sem cast
         nenhum — como os atalhos: o efeito, o tempo e o fundo são peneirados
         na página (`lerIntro`), e lixo vira "sem abertura". Nulo é o link
         de sempre, que abre direto na página. */
      'intro', case when jsonb_typeof(c.cfg->'intro') = 'object'
                    then c.cfg->'intro' end
    ),

    /* ── ⚠ A LOJA, E OS DOIS CAMPOS QUE NÃO PODEM SAIR DAQUI ──────────────
       `custo` é quanto o DONO paga pelo produto. Publicar isso entrega a
       margem dele a qualquer concorrente que abra a página — e a página é
       pública por construção, sem login nenhum. `comissao_pct` é o acerto
       dele com a equipe, que também não é assunto de quem compra.

       Por isso cada campo é NOMEADO, um a um, e nunca `to_jsonb(p)`. Foi
       exatamente assim que três vazamentos apareceram na varredura de
       segurança deste projeto: função `security definer` devolvendo mais do
       que devia, sem ninguém ter decidido isso.

       ⚠ E REPARE NO QUE NÃO GOVERNA A LISTA: `estoque`.

       Seria natural esconder o que está com estoque zero. A coluna nasce ZERO
       e usá-la aqui marcaria como esgotado todo produto recém-cadastrado — e
       o dono passaria a tarde tentando entender por que a loja dele, cheia de
       produto, aparece vazia para a cliente.

       ── ⚠ E POR QUE ISSO NÃO MUDOU COM O MÓDULO 26 ─────────────────────
       Este comentário dizia "NADA no sistema movimenta o estoque — nem a
       comanda", e prometia que o "esgotado" entraria aqui no dia em que a
       comanda desse baixa. O 26_estoque.sql passou a dar, e a frase virou
       mentira. A CONCLUSÃO, porém, continua a mesma — e é por isso que a
       correção é do texto e não do código.

       Dar baixa não é o mesmo que saber quanto tem. O 26 só SUBTRAI: ninguém
       preenche a contagem inicial por ele. Restaurante que cadastra produto sem
       digitar quantidade continua com zero em tudo, e esconder por estoque
       continuaria escondendo a loja inteira de quem mais precisa dela.

       O "esgotado" entra no dia em que o estoque for verdade — o que depende
       de o dono ter contado, não de o sistema ter subtraído.

       Até lá, quem decide o que aparece é o `venda_online`, que é um clique
       consciente. E o pedido vai pelo WhatsApp justamente para a dona poder
       responder "essa cor acabou" — a mensagem termina em "pode confirmar o
       que tem disponível?" por este motivo. */
    'produtos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', pr.id, 'nome', pr.nome, 'marca', pr.marca,
               'descricao', pr.descricao, 'foto', pr.foto,
               -- A categoria vira o filtro embaixo da busca da loja.
               'categoria', nullif(btrim(pr.categoria), ''),
               /* ⚠ NULO, e não o preço com uma marca do lado. Mandar o valor
                  e pedir para a tela não mostrar é publicar o preço mesmo
                  assim: ele viaja pela rede e fica visível a quem abrir o
                  inspetor. Preço escondido tem que sair escondido daqui. */
               'preco', case when pr.preco_visivel then pr.preco else null end)
             order by pr.nome)
        from public.produtos pr
       where pr.salao_id = s.id and pr.ativo and pr.venda_online
         and lower(btrim(coalesce(c.cfg->>'loja', 'true')))
               not in ('false', 'f', '0', 'no', 'nao', 'não')), '[]'::jsonb),

    /* ── ⚠ `dias` PRECISA VIR JUNTO, E NÃO É ENFEITE ─────────────────────
       Quem RECUSA é o banco (`porque_nao_agenda`, no 31). Sem esta chave a
       página da cliente saberia que a segunda-feira não tem horário e não
       saberia POR QUÊ — e a faixa de dias marcaria o dia como "cheio", que é
       mentira: o restaurante está vazio, o serviço é que não é feito ali.

       "Cheio" manda a pessoa esperar uma vaga que nunca vai abrir. Com os
       dias na mão, a tela diz o que é e ela troca de dia num toque.

       Nulo ou vazio = todos os dias, igual ao banco. Serviço que já existe
       vem com nulo, e a tela não muda nada para ele. */
    'servicos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', v.id, 'nome', v.nome, 'categoria', v.categoria,
               'descricao', v.descricao, 'duracaoMin', v.duracao_min,
               'preco', v.preco, 'foto', v.foto,
               'dias', case when v.dias is null or cardinality(v.dias) = 0
                            then null else to_jsonb(v.dias) end,

               /* ── ⚠ O PREÇO DE VERDADE, E POR QUE ELE PRECISOU VIR ───────
                  Aqui saía só `v.preco`, o do catálogo. E o `agendar()` cobra
                  a escada: regra, preço do par, catálogo. MEDIDO na bancada,
                  com o corte a R$ 90 no catálogo e R$ 130 com a profissional:

                      a vitrine mostrava ......... R$  90
                      o agendar() marcava por .... R$ 130

                  Quarenta reais de surpresa no balcão — e a tela não estava
                  errada por descuido: ela nunca soube que existia um segundo
                  preço. Esta é a pior das divergências de dinheiro do
                  projeto, porque é a única que a CLIENTE paga.

                  `precoPorProf` são só os pares que DIFEREM do catálogo: um
                  restaurante onde todo mundo cobra igual não carrega nada a mais.

                  `regras` já vêm NA ORDEM EM QUE GANHAM. A página pega a
                  primeira que casar e pronto — sem repetir em JavaScript a
                  conta de especificidade do 33, que é onde um espelho desses
                  diverge do original com o tempo.

                  `precoMin` é o menor que pode acontecer na janela aberta da
                  agenda, contando pares e regras. É o "a partir de" da capa,
                  onde ainda não há dia nem profissional escolhidos. */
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
               /* ⚠ A CONTA VEM ESCRITA AQUI, e não por uma chamada ao
                  `preco_minimo_do_servico()` do 33. Mesma pedra da tabela
                  logo acima: o corpo desta função compila agora, e o 33 só
                  roda daqui a oito arquivos. A função lá continua existindo
                  para quem precisar dela de fora; esta é a cópia que a
                  vitrine precisa enxergar sem depender da ordem. */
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
         /* ⚠ O MÓDULO PENEIRA A LISTA AQUI, e não só na tela. Deixar a lista
            sair e pedir para a página não desenhar seria publicar o catálogo
            de um restaurante que decidiu não trabalhar com serviços — visível a
            quem abrisse o inspetor. É a mesma trava que a loja já tinha, e
            pela mesma razão. */
         and lower(btrim(coalesce(c.cfg->>'usaServicos', 'true')))
               not in ('false', 'f', '0', 'no', 'nao', 'não')), '[]'::jsonb),

    'profissionais', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'nome', coalesce(p.apelido, p.nome),
               'foto', p.foto,
               -- Lista vazia = faz tudo. É como um restaurante pequeno começa, e a
               -- tela já trata assim.
               'servicos', (select coalesce(jsonb_agg(sp.servico_id), '[]'::jsonb)
                              from public.servicos_profissionais sp
                             where sp.profissional_id = p.id))
             order by p.criado_em, p.id)
        from public.profissionais p
       where p.salao_id = s.id and p.ativo and p.aceita_online
         -- A cota do plano vale aqui também: profissional fora da cota não
         -- pode aparecer como opção, senão a cliente escolhe e leva um erro
         -- do gatilho na cara ao confirmar.
         and public.profissional_na_cota(p.id)), '[]'::jsonb)
  )
  from public.saloes s
  /* ⚠ O `cfg` QUE O LINK ENXERGA É O DO PLANO (22_cotas). No Grátis o link
     é o simples: as chaves de aparência saem (cada uma cai no padrão, como
     num restaurante recém-criado) e a loja desliga. Feito aqui, no banco, e não
     na página da cliente: a página obedece o que vem, e o dono não manda no
     navegador de quem visita. Personalizar continua guardado — volta tudo
     no dia em que ele assinar. */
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

-- ###########################################################################
-- ## 26_estoque.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 26: a comanda dá baixa no estoque
--
-- ── O QUE ESTAVA ERRADO ───────────────────────────────────────────────────
-- `produtos.estoque` existe desde o 01_schema e NADA no sistema o movimentava.
-- O dono digitava 12, vendia seis, e o sistema continuava dizendo 12 — para
-- sempre. Um número que só envelhece é pior que nenhum número: o dono confia
-- nele uma vez, erra a compra, e nunca mais olha.
--
-- Era também o que impedia a loja de mostrar "esgotado": a coluna não tinha
-- como ser verdade.
--
-- ── O MOMENTO DA BAIXA: FECHAR, E NÃO LANÇAR ──────────────────────────────
-- A tentação é dar baixa quando o item entra na comanda. Não dá certo:
-- comanda aberta e esquecida — que acontece todo dia — seguraria estoque que
-- ninguém vendeu, e o número voltaria a mentir, agora para menos.
--
-- Fechar é quando a venda é real: a conta foi paga (o `tg_fechar_comanda`
-- exige), e o dinheiro entrou no mês. Reabrir devolve.
--
-- E a simetria é garantida por travas que já existem: enquanto a comanda está
-- fechada, `tg_item_travado` não deixa item entrar, sair nem mudar. Então o
-- que foi baixado no fechamento é exatamente o que volta na reabertura — não
-- há como divergir.
--
-- O estorno não precisa de tratamento próprio: o 17_caixa EXIGE que a comanda
-- seja reaberta antes de estornar, e a reabertura já devolve.
--
-- ── ⚠ A BAIXA NUNCA RECUSA O FECHAMENTO ───────────────────────────────────
-- Vender mais do que o cadastro diz ter deixa o estoque NEGATIVO, e está
-- certo assim.
--
-- Recusar seria o sistema travando uma venda que já aconteceu: a cliente está
-- no balcão com o vidro na mão, o dinheiro na mesa, e o PediHub dizendo não
-- por causa de um número que ninguém atualizou desde março. O restaurante não
-- desfaz a venda — ele xinga o sistema, e com razão.
--
-- Negativo é informação: quer dizer "você vendeu mais do que tinha
-- registrado". É exatamente o que o dono precisa ver para arrumar a contagem.
-- ===========================================================================

create or replace function public.tg_comanda_estoque()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_sinal int;
begin
  /* ⚠ AS DUAS CONDIÇÕES SÃO A TRAVA, E CADA METADE CARREGA PESO.

     `after update of status` dispara sempre que a coluna aparece no SET —
     mesmo gravando o mesmo valor. E o painel grava a comanda inteira ao
     salvar. Então "fechada" por cima de "fechada" acontece o tempo todo.

     O que impede a baixa dobrada é o `old.status <> 'fechada'` da primeira
     linha: na segunda gravação o estado antigo JÁ é 'fechada', nenhum dos
     dois ramos casa, e a função sai sem tocar em nada.

     Simplificar para `if new.status = 'fechada'` parece inofensivo e é o
     defeito: cada gravação repetida passaria a tirar do estoque de novo, e o
     número desceria sozinho, sem venda nenhuma. É essa a mutação que o
     `estoque.test.sql` reprova.

     (Havia aqui uma guarda `if new.status is not distinct from old.status`.
     Ela não travava nada — o if/elsif abaixo já cobria o caso — e foi
     removida: duas coisas que parecem fazer o mesmo trabalho deixam ninguém
     sabendo qual é a que importa.) */
  if old.status <> 'fechada' and new.status = 'fechada' then
    v_sinal := -1;                       -- vendeu: sai do estoque
  elsif old.status = 'fechada' and new.status <> 'fechada' then
    v_sinal := 1;                        -- reabriu ou cancelou: volta
  else
    return null;                         -- aberta -> cancelada: nunca baixou
  end if;

  /* `produto_id is not null` porque o cadastro pode ter sido apagado depois
     (`on delete set null` no 01_schema). O item continua na comanda, com
     descrição e preço, e é o certo — o histórico não pode sumir. Só não há
     mais estoque para mexer.

     E é somado por produto: a mesma pomada lançada em duas linhas da comanda
     é uma baixa só, com a soma das quantidades. */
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

/* AFTER, e não BEFORE: o `tg_fechar_comanda` roda antes e pode RECUSAR o
   fechamento (conta não paga, comanda vazia). Baixar estoque antes dele
   decidir seria mexer no cadastro por causa de uma venda que não aconteceu. */
drop trigger if exists tg_comanda_estoque on public.comandas;
create trigger tg_comanda_estoque
  after update of status on public.comandas
  for each row execute function public.tg_comanda_estoque();

revoke all on function public.tg_comanda_estoque() from public, anon, authenticated;

comment on function public.tg_comanda_estoque() is
  'Baixa o estoque ao fechar a comanda e devolve ao reabrir. Nunca recusa o fechamento.';

-- ###########################################################################
-- ## 27_pacotes.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 27: pacotes de serviço
--
-- O dono cria "Pacote Unha em Dia": 4 manutenções, vale 90 dias, de segunda a
-- quarta. Vincula a Maria. A Maria, LOGADA no link, marca manutenção e vê
-- R$ 0,00 — porque ela já pagou o pacote.
--
-- ── ⚠ POR QUE SÓ LOGADA, E ISSO NÃO É RIGOR À TOA ─────────────────────────
-- O sistema identifica a cliente de dois jeitos. Com conta, `auth.uid()` é
-- prova: senha é algo que só ela sabe. Sem conta, a ficha é achada PELO
-- TELEFONE — e o `ficha_do_cliente()` no 05_agenda.sql já diz, com todas as
-- letras, que sem SMS não existe prova de que o número seja de quem digitou.
--
-- Enquanto o benefício era só "cair na ficha certa", errar custava um telefone
-- trocado. Com pacote, passaria a custar ATENDIMENTO DE GRAÇA: quem soubesse o
-- número da Maria marcaria no lugar dela sem pagar.
--
-- Por isso o desconto exige `perfil_id = auth.uid()`. Não é a tela que decide:
-- é esta função, no banco, e quem chamar por fora leva o preço cheio.
--
-- ── O QUE ESTE MÓDULO NÃO FAZ: CONTADOR ───────────────────────────────────
-- Não existe coluna `sessoes_usadas`. As sessões gastas são CONTADAS a partir
-- dos agendamentos que apontam para o pacote.
--
-- Contador guardado precisa ser incrementado ao marcar, decrementado ao
-- cancelar, e não pode ser mexido duas vezes por um UPDATE que grave o mesmo
-- status de novo. É a mesma armadilha do estoque no 26, e lá ela exigiu uma
-- trava explícita e um teste de mutação para não baixar em dobro.
--
-- Contando, nada disso existe: cancelar muda o status, a conta muda junto, e
-- não há estado para divergir. Custa um `count(*)` num índice.
--
-- ── E A VALIDADE, E OS DIAS ───────────────────────────────────────────────
-- Validade porque pacote vendido há dois anos que continua valendo é prejuízo
-- esquecido. Dias porque é assim que o pacote enche segunda e terça: "vale de
-- segunda a quarta" é a regra que faz o desconto trabalhar pelo restaurante.
--
-- ── FORA DOS DIAS: DUAS POSTURAS, E O RESTAURANTE ESCOLHE ───────────────────────
-- Fora dos dias o BENEFÍCIO nunca vale — isso não é opcional. O que é opcional
-- é o que acontece em seguida, e mora na coluna `so_nos_dias`:
--
--   false (padrão) · a cliente marca do mesmo jeito, pelo preço cheio. A tela
--                    diz POR QUE está cobrando, em vez de mostrar o número
--                    maior em silêncio.
--   true           · o link RECUSA, com os dias escritos dentro da recusa.
--
-- O padrão é `false` de propósito: é exatamente o comportamento que já existia,
-- então a coluna nova não muda nada para nenhum pacote já vendido. Bloquear por
-- omissão transformaria um desconto num castigo, e faria isso nas costas de
-- quem comprou.
--
-- ⚠ E O QUE O BLOQUEIO NÃO É: ele não fecha a porta do restaurante, só a do LINK.
-- A recepção marca pelo painel em qualquer dia, cobrando — o painel grava na
-- tabela direto, e nenhuma regra da agenda online passa por lá. Conferido no
-- banco, não suposto: só `agendar()` e `horarios_livres()` chamam
-- `porque_nao_agenda()`, e nenhum dos seis gatilhos de `agendamentos` chama.
-- É essa a saída para "quero atender fora dos dias, pagando": quem decide a
-- exceção é gente do restaurante, com a pessoa na frente — igual ao encaixe.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O pacote que o restaurante oferece
-- ---------------------------------------------------------------------------
create table if not exists public.pacotes (
  id            uuid primary key default gen_random_uuid(),
  salao_id      uuid not null references public.saloes(id) on delete cascade,
  nome          text not null,
  descricao     text,
  -- Quanto o restaurante cobra pelo pacote. Não é cobrado aqui: a venda é uma
  -- comanda comum, como qualquer outra. Este número serve para o dono lembrar
  -- quanto combinou e para a tela mostrar.
  preco         numeric(10,2) not null default 0,
  sessoes       int not null,
  validade_dias int not null default 90,
  /* Os dias da semana em que o benefício vale, no padrão do Postgres:
     0 = domingo … 6 = sábado. É o MESMO de `jornadas.dia_semana`, de
     propósito — dois jeitos de numerar dia da semana no mesmo banco é um
     erro esperando a primeira pessoa distraída. */
  dias          smallint[] not null default '{0,1,2,3,4,5,6}',
  /* Fora dos dias: recusa (true) ou cobra o preço cheio (false). Ver o
     cabeçalho — o padrão é o comportamento que já existia. */
  so_nos_dias   boolean not null default false,
  ativo         boolean not null default true,
  criado_em     timestamptz not null default now(),
  constraint pacotes_sessoes_check   check (sessoes between 1 and 365),
  constraint pacotes_validade_check  check (validade_dias between 1 and 3650),
  constraint pacotes_preco_check     check (preco >= 0),
  /* `<@` é "está contido em", e é a forma que o Postgres aceita aqui: uma
     restrição CHECK não pode conter subconsulta, então o `not exists (select
     ... from unnest(dias))` que eu tinha escrito derrubava a instalação
     inteira com "cannot use subquery in check constraint".

     Contenção diz a mesma coisa sem subconsulta: todo número da lista tem que
     ser um dos sete dias. E `array_length` garante que a lista não é vazia —
     pacote sem dia nenhum nunca valeria, e seria um pacote invisível que o
     dono não entenderia por que não funciona. */
  constraint pacotes_dias_check      check (
    array_length(dias, 1) between 1 and 7
    and dias <@ array[0,1,2,3,4,5,6]::smallint[])
);
create index if not exists ix_pacote_salao on public.pacotes(salao_id) where ativo;

/* ⚠ O `create table if not exists` acima NÃO acrescenta coluna em tabela que
   já existe — ele não faz nada e segue em frente, calado. Quem já colou o 27
   antes desta versão tem a tabela SEM `so_nos_dias`, e sem esta linha o painel
   gravaria a coluna num banco que não a tem. */
alter table public.pacotes
  add column if not exists so_nos_dias boolean not null default false;

-- Quais serviços o pacote cobre. Sem nenhuma linha o pacote não cobre nada —
-- e é o certo: pacote que cobre "tudo" por omissão viraria desconto geral no
-- dia em que alguém cadastrasse um serviço caro sem reparar.
create table if not exists public.pacote_servicos (
  /* ⚠ O `id` NÃO É ENFEITE, e custou um bug para eu lembrar.

     A chave de verdade é o par (pacote, serviço) — é ela que impede a mesma
     linha duas vezes. Mas o `dados.js` sincroniza por `id`: sem a coluna, ele
     recusa a gravação inteira do painel com "1 linha(s) sem id no retrato
     atual", e o pacote nascia SEM SERVIÇO NENHUM, dizendo na própria tela que
     não valia para nada.

     Os testes de banco não pegaram porque inserem direto, sem passar pelo
     caminho da tela. Só apareceu quando abri o painel e cliquei em Salvar.

     `servicos_profissionais` já tinha passado por isto e ganhou um `ux_sp_id`
     pelo mesmo motivo — aqui é a mesma solução, de propósito. */
  id         uuid not null default gen_random_uuid(),
  pacote_id  uuid not null references public.pacotes(id)  on delete cascade,
  servico_id uuid not null references public.servicos(id) on delete cascade,
  primary key (pacote_id, servico_id)
);
create unique index if not exists ux_pacserv_id on public.pacote_servicos(id);

-- ---------------------------------------------------------------------------
-- 2) O pacote que a CLIENTE comprou
--
-- `sessoes` e `vence_em` são COPIADOS na venda, não lidos do pacote na hora de
-- usar. O dono pode mudar o pacote amanhã — subir de 4 para 6 sessões, mudar a
-- validade — e quem comprou ontem comprou o de ontem. Ler do pacote faria a
-- mudança valer para trás, em silêncio, para todo mundo.
-- ---------------------------------------------------------------------------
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

-- O agendamento aponta para o pacote que o cobriu. É desta coluna que sai a
-- contagem de sessões gastas — e é ela que faz cancelar devolver a sessão sem
-- ninguém escrever código para isso.
alter table public.agendamentos
  add column if not exists pacote_cliente_id uuid
    references public.pacote_clientes(id) on delete set null;
create index if not exists ix_agend_pacote
  on public.agendamentos(pacote_cliente_id)
  where pacote_cliente_id is not null;

-- ---------------------------------------------------------------------------
-- 3) Quantas sessões ainda cabem
--
-- Contado, nunca guardado. Os mesmos status que o resto do sistema considera
-- vivos — cancelado devolve a sessão porque deixa de contar, e não porque
-- alguém lembrou de decrementar.
--
-- E a FALTA também gasta: "quando a cliente falta, a sessão do pacote deve
-- ser descontada? Sim." O horário ficou guardado para ela e ninguém mais
-- pôde usar. Cancelar continua devolvendo — e, se o restaurante quiser perdoar
-- uma falta, é só mudar o status para cancelado em vez de "faltou".
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 4) ⚠ O CORAÇÃO: qual pacote desta cliente cobre estes serviços, neste dia
--
-- Devolve o `pacote_clientes.id` ou NULL. Cinco condições, e nenhuma é
-- dispensável:
--
--   · o pacote é DELA (e a identidade é conferida por quem chama, ver abaixo)
--   · não foi cancelado e não venceu
--   · o dia da semana está na lista do pacote
--   · o pacote cobre TODOS os serviços pedidos — cobrir só metade e dar tudo
--     de graça seria um desconto que ninguém decidiu
--   · ainda há sessão
--
-- ⚠ A IDENTIDADE NÃO É CONFERIDA AQUI, E É DE PROPÓSITO. Esta função responde
-- sobre uma ficha; quem garante que a ficha é de quem está pedindo é o
-- `agendar()`, que exige `perfil_id = auth.uid()`. Misturar as duas coisas
-- faria o painel — que legitimamente marca pela cliente, no balcão — não
-- conseguir usar o pacote dela.
-- ---------------------------------------------------------------------------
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

  -- O dia é o do RESTAURANTE, não o de quem está olhando. Uma cliente em Portugal
  -- marcando às 3h da manhã dela para um restaurante de Porto Alegre tem que cair no
  -- dia que é lá — senão o pacote de segunda vale no domingo.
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
     -- Cobre TODOS os serviços pedidos: nenhum de fora.
     and not exists (
       select 1 from unnest(p_servicos) as pedido(id)
        where not exists (
          select 1 from public.pacote_servicos ps
           where ps.pacote_id = p.id and ps.servico_id = pedido.id))
     and public.pacote_sessoes_restantes(pc.id) > 0
   -- O que vence primeiro é usado primeiro: sobra menos sessão perdida.
   order by pc.vence_em, pc.criado_em
   limit 1;

  return v_id;
end $$;

-- ---------------------------------------------------------------------------
-- 4b) Os dias escritos como gente escreve
--
-- "seg, ter, qua" cabe num rótulo de tela, mas não numa frase que a cliente lê
-- quando é recusada. `{1,2,3}` vira "segunda, terça e quarta" — com o "e"
-- antes do último, porque é assim que a frase soa lida em voz alta, e uma
-- recusa é exatamente o momento em que o texto não pode parecer de máquina.
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 4c) ⚠ O BLOQUEIO: esta cliente tem pacote que PROÍBE marcar neste dia?
--
-- Devolve a frase da recusa, ou NULL quando não há nada a barrar. É o espelho
-- do `pacote_que_cobre()`, com três diferenças que são o ponto todo:
--
--   · exige `so_nos_dias` — sem a coluna ligada, esta função nunca barra nada
--   · o dia da semana tem que estar FORA da lista (`not ... = any`)
--   · devolve texto, não uuid, porque recusa sem motivo escrito é a mesma
--     coisa que horário que some: a Maria abre o link na quinta, não vê nada,
--     e conclui que o restaurante fechou
--
-- E o resto é igual de propósito: o pacote precisa estar vivo, não vencido,
-- com sessão sobrando e cobrindo TODOS os serviços pedidos. Um pacote sem
-- sessão não bloqueia nada — ele acabou, e acabado ele não manda mais na
-- agenda de ninguém. Um pacote que cobre só metade do pedido também não: ela
-- está marcando outra coisa junto, e isso é uma marcação comum.
--
-- ⚠ A IDENTIDADE, DE NOVO, NÃO É CONFERIDA AQUI — mesmo motivo do
-- `pacote_que_cobre()`: quem exige `perfil_id = auth.uid()` é o `agendar()`.
-- A consequência é honesta e precisa estar escrita: SEM LOGIN o bloqueio não
-- pega, porque sem login o sistema não sabe que é a Maria. Ela marcaria a
-- quinta pagando o preço cheio — que é justamente o que o restaurante queria que
-- acontecesse fora dos dias. O bloqueio protege a SESSÃO do pacote, não a
-- agenda do restaurante; quem fecha a agenda de verdade é a jornada.
-- ---------------------------------------------------------------------------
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

  -- O dia é o do RESTAURANTE, pelo mesmo motivo do `pacote_que_cobre()`.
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

  /* A frase diz as três coisas que a pessoa precisa para resolver sozinha:
     qual pacote, quais dias, e o que fazer agora. Sem a última ela fica
     parada na tela — e "não pode" sem saída é o que faz a cliente desistir. */
  return format(
    'Seu pacote %s vale %s. Para marcar fora desses dias, chame o restaurante no '
    || 'WhatsApp — dá para atender pagando.',
    v_nome, public.dias_por_extenso(v_dias));
end $$;

/* O que a CLIENTE LOGADA vê sobre os próprios pacotes, naquele restaurante.

   Só os dela: o `where c.perfil_id = auth.uid()` é o filtro, e sem login
   `auth.uid()` é NULL e a lista sai vazia. É esta função que a página usa
   para mostrar R$ 0,00 na lista de serviços — e ela nunca devolve pacote de
   outra pessoa, mesmo que o navegador peça. */
/* ⚠ O `drop` NÃO É LIMPEZA — é obrigação.

   `create or replace` não troca o tipo de retorno de uma função: acrescentar
   `so_nos_dias` à tabela devolvida faz o Postgres recusar com "cannot change
   return type of existing function". Quem já colou o 27 antes desta versão
   tem a função antiga instalada, e sem este `drop` a instalação inteira
   pararia aqui.

   E como `drop` leva os `grant` junto, os dois estão na seção 7 no fim deste
   arquivo, que roda DEPOIS — é lá que a função volta a ser chamável. */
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

-- ---------------------------------------------------------------------------
-- 5) Vender o pacote para uma cliente
--
-- Copia sessões e validade do pacote NAQUELE momento, e é por isso que a
-- venda é uma função e não um insert da tela: a tela mandaria os números, e
-- número que vem do navegador é número que alguém edita.
-- ---------------------------------------------------------------------------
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
  -- Vender pacote é do Básico para cima (22_cotas, exigir_recurso).
  perform public.exigir_recurso(v_salao, 'pacotes', 'Vender pacote');

  -- A ficha tem que ser DESTE restaurante. Sem isto, um gestor venderia pacote do
  -- restaurante dele para a cliente de outro restaurante — e o benefício viajaria junto.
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

  /* Cancelar NÃO apaga: marca. Os agendamentos que já usaram sessões continuam
     apontando para cá, e apagar a linha os deixaria órfãos — o histórico do
     restaurante diria que aquele atendimento foi de graça sem dizer por quê. */
  update public.pacote_clientes set cancelado_em = now()
   where id = p_id and cancelado_em is null;
  /* As sessões que ainda VÃO acontecer saem da agenda (43_pacote_agenda.sql:
     com a agenda fixa, o pacote já nasce com as terças marcadas). Ficando,
     a agenda mostraria "pacote (já pago)" para quem saiu do pacote, e o
     horário continuaria ocupado. O que já aconteceu fica, como sempre. */
  update public.agendamentos
     set status = 'cancelado', cancelado_motivo = 'pacote cancelado'
   where pacote_cliente_id = p_id
     and status in ('pendente', 'confirmado')
     and inicio > now();
end $$;

-- ---------------------------------------------------------------------------
-- 6) RLS
--
-- Os pacotes do restaurante são cadastro: a equipe lê, o gestor escreve. As vendas
-- também. O que a CLIENTE alcança é só o `meus_pacotes()`, que é
-- `security definer` e filtra por `auth.uid()` — a tabela em si ela não lê.
-- ---------------------------------------------------------------------------
alter table public.pacotes          enable row level security;
alter table public.pacote_servicos  enable row level security;
alter table public.pacote_clientes  enable row level security;

-- Criar pacote é do Básico para cima (22_cotas, exigir_recurso).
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

/* ⚠ RLS NÃO É PERMISSÃO — É FILTRO.

   Com as policies escritas e sem estes `grant`, o painel levava
   "permission denied for table pacotes" na primeira gravação. Postgres precisa
   das duas coisas: o GRANT abre a porta, a POLICY decide quem passa. Uma sem a
   outra é porta trancada ou porta escancarada — aqui foi a primeira, e o
   sintoma apareceu no teste antes de aparecer no painel.

   Só `authenticated`: `anon` não tem nada a fazer nestas tabelas. O que a
   cliente alcança é o `meus_pacotes()`, que é `security definer` e filtra por
   `auth.uid()`. */
grant select, insert, update, delete on public.pacotes         to authenticated;
grant select, insert, update, delete on public.pacote_servicos to authenticated;
grant select, insert, update, delete on public.pacote_clientes to authenticated;

-- ---------------------------------------------------------------------------
-- 7) Quem pode chamar
--
-- `meus_pacotes` vai para `authenticated` e NÃO para `anon`: sem login não há
-- pacote nenhum a mostrar, e deixar aberta seria oferecer a `anon` uma função
-- que só sabe responder vazio — com o risco de um dia alguém afrouxar o filtro
-- e não reparar que a porta estava aberta.
-- ---------------------------------------------------------------------------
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

-- ###########################################################################
-- ## 28_sem_comanda.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 28: o restaurante que não quer comanda nem caixa
--
-- "Não quero trabalhar com comanda e nem caixa. Abre, coloca os serviços e já
--  começa a trabalhar."
--
-- É um pedido comum, e é legítimo: manicure sozinha, barbeiro de cadeira
-- única, quem atende em casa. Para essa gente a comanda é papelada de um
-- movimento que ela já sabe de cor, e o caixa é conferir uma gaveta que só ela
-- abre.
--
-- ── ⚠ O QUE ESTAVA POR BAIXO DO PEDIDO ────────────────────────────────────
-- Comanda e caixa JÁ eram opcionais: nada obriga a abrir nenhum dos dois, e um
-- pagamento sem caixa aberto simplesmente fica sem gaveta (ver
-- `tg_pagamento_caixa` no 17). O pedido parecia ser só de tela.
--
-- Não era. TODO o dinheiro deste sistema nasce da comanda: o `relatorio()` do
-- 12 soma `comandas_totais` de comanda FECHADA, a comissão do 16 mora em
-- `comanda_itens`, e a baixa de estoque do 26 sai do item. Um restaurante que nunca
-- abrisse comanda teria o mês inteiro zerado — sem erro nenhum na tela, só o
-- número errado, que é a pior forma de errar.
--
-- ── A DECISÃO: UM CAMINHO DE DINHEIRO, DUAS TELAS ─────────────────────────
-- A saída NÃO foi fazer o relatório somar agendamento quando não há comanda.
-- Isso criaria duas verdades sobre faturamento — duas contas para manter
-- iguais para sempre, e a segunda nasceria errada no primeiro recurso que
-- alguém acrescentasse só de um lado.
--
-- Em vez disso, quando o interruptor está DESLIGADO o atendimento concluído
-- vira comanda sozinho: com os serviços do próprio agendamento, o pagamento
-- pelo total, e fechada na hora. Relatório, comissão e estoque continuam
-- lendo exatamente o que sempre leram. A palavra "comanda" é que some da
-- tela — a contabilidade não some.
--
-- ── E POR QUE NO GATILHO, E NÃO NO PAINEL ─────────────────────────────────
-- Porque "o que não está no gatilho não vale" — a lição que o 15 já tinha
-- pago. Concluir um atendimento acontece em mais de um lugar: a agenda da
-- recepção, a tela de quem atende, e um dia uma automação. Regra de dinheiro
-- escrita na tela é regra que o outro caminho não chama.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O INTERRUPTOR
--
-- ⚠ O PADRÃO É LIGADO, e isso não é detalhe: a chave não existe em nenhum
-- restaurante de hoje, e se a ausência valesse "desligado" todos eles passariam a
-- gerar comanda automática amanhã, por cima das comandas de verdade que eles
-- abrem à mão.
--
-- ⚠ E A PENEIRA É DE TEXTO, não `::boolean`. `'abacaxi'::boolean` LEVANTA no
-- Postgres — não devolve nulo — e um `cfg` com lixo derrubaria a conclusão de
-- todo atendimento do restaurante. É a mesma armadilha que o `antecedenciaMin` do
-- 14 já tinha custado, com `'abc'::int`.
--
-- Só desliga quem escreveu exatamente que quer desligar. Qualquer outra coisa
-- — chave ausente, vazia, escrita errada — deixa ligado, que é o lado seguro:
-- um erro de digitação nunca apaga a comanda de ninguém.
-- ---------------------------------------------------------------------------
/* ⚠ E O PLANO MANDA ANTES DO INTERRUPTOR: no Grátis não há caixa nem
   comanda (22_cotas), e o restaurante trabalha como o "sem comanda" daqui — o
   atendimento concluído vira comanda sozinho, e o dinheiro do dia não se
   perde. Ligar o interruptor no Grátis não liga nada. */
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

-- ---------------------------------------------------------------------------
-- 2) "NÃO INFORMADO": A FORMA DE PAGAMENTO QUE FALTAVA
--
-- A comanda só fecha paga por inteiro — `tg_fechar_comanda` no 15 recusa com
-- "Ainda faltam R$ x". Então a comanda automática precisa de um pagamento, e
-- nenhuma das formas existentes servia.
--
-- Pôr 'dinheiro' seria mentira com consequência: no dia em que esse restaurante
-- resolvesse abrir o caixa, a gaveta passaria a esperar um dinheiro que nunca
-- entrou nela. 'cortesia' seria pior ainda — diria que o atendimento foi de
-- graça, e o faturamento sumiria.
--
-- `nao_informado` diz a verdade inteira: a cliente pagou, e o restaurante escolheu
-- não controlar por onde. É um fato sobre o RESTAURANTE, não sobre a venda.
--
-- ⚠ A restrição é derrubada PELO NOME QUE ELA TEM, descoberto na hora. O
-- `01_schema.sql` a cria embutida na coluna, e o nome gerado pelo Postgres não
-- é promessa de ninguém. Acrescentar uma segunda restrição sem tirar a
-- primeira deixaria a antiga barrando 'nao_informado' — e o sintoma seria a
-- conclusão do atendimento falhando, longe daqui.
-- ---------------------------------------------------------------------------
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
                   -- O fiado parcelado (47_crediario): só nasce pela venda no
                   -- crediário, nunca digitado na comanda.
                   'crediario'));

-- ---------------------------------------------------------------------------
-- 3) QUEM FOI O SISTEMA, E QUEM FOI GENTE
--
-- Sem esta coluna não há como desfazer: apagar "a comanda deste agendamento"
-- apagaria também a que a recepção montou à mão antes de o interruptor ser
-- desligado — com desconto, com itens acrescentados, com pagamento em duas
-- formas. Ninguém saberia por que sumiu.
--
-- Serve também para a tela: uma comanda automática não tem por que ser
-- editada, porque ela é o espelho do atendimento.
-- ---------------------------------------------------------------------------
alter table public.comandas
  add column if not exists automatica boolean not null default false;

comment on column public.comandas.automatica is
  'Nasceu sozinha ao concluir o atendimento, num restaurante sem comanda. Desmarcar o atendimento a apaga.';

-- ---------------------------------------------------------------------------
-- 4) ⚠ O GATILHO: CONCLUIR VIRA DINHEIRO
--
-- Cinco recusas antes de criar qualquer coisa, e nenhuma é dispensável:
--
--   · o restaurante usa comanda  → a tela dele faz isso, e melhor: com desconto,
--                            produto, forma de pagamento
--   · já existe comanda    → a recepção montou à mão. Uma segunda cobraria o
--                            atendimento duas vezes, e o índice único do 15
--                            derrubaria a conclusão inteira
--   · sem ficha de cliente → comanda sem cliente não existe no schema
--   · total zero           → ⚠ NÃO É CASO RARO: é o pacote. Uma manutenção
--                            coberta pelo pacote vale R$ 0,00, e
--                            `tg_fechar_comanda` recusa comanda sem itens com
--                            "Comanda sem itens não pode ser fechada" — a
--                            conclusão do atendimento morreria com essa frase,
--                            que não tem nada a ver com o que a pessoa fez.
--                            E está certo não criar: não houve dinheiro
--                            nenhum, a sessão do pacote é que foi gasta
--   · o serviço sumiu      → `left join`, para um serviço apagado do cadastro
--                            não levar o atendimento junto
--
-- A comissão NÃO é copiada daqui: o `tg_item_comissao` do 16 resolve a taxa
-- pelo cadastro, com a escada do profissional e do serviço. Mandar a de
-- `agendamento_servicos` seria congelar a taxa do dia da MARCAÇÃO, e o 16
-- existe justamente para isso não acontecer.
--
-- `aberta_por` fica nulo de propósito. Não foi ninguém: foi o sistema. Pôr o
-- nome de quem clicou seria dizer que aquela pessoa abriu uma comanda que ela
-- nunca viu.
-- ---------------------------------------------------------------------------
create or replace function public.tg_agendamento_sem_comanda()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_comanda uuid;
  v_total   numeric(10,2);
begin
  /* ── DESFAZER ────────────────────────────────────────────────────────────
     Vem primeiro porque é o caso que mais dói se faltar: a recepção conclui
     por engano, corrige, e o dinheiro de um atendimento que não houve fica no
     relatório do mês. Só apaga o que o sistema criou. */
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
  /* Sessão de PACOTE não é dinheiro de hoje: a cliente pagou adiantado, e o
     `agendar()` já gravou o valor zero. Mas a linha do serviço guarda o preço
     cheio (é sobre ele que a escada de preço e a comissão olham), e somar
     essas linhas fazia a sessão virar uma comanda fechada de preço cheio —
     faturamento em dobro e comissão de um serviço que não entrou no caixa. */
  if new.pacote_cliente_id is not null then return new; end if;
  if exists (select 1 from public.comandas c
              where c.agendamento_id = new.id) then return new; end if;

  select round(coalesce(sum(s.preco), 0), 2) into v_total
    from public.agendamento_servicos s
   where s.agendamento_id = new.id;

  /* O cupom (34_cupons.sql): o item fica com o preço cheio — é sobre ele que
     a comissão sai —, e a comanda leva o desconto, como a recepção faria. */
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

/* ⚠ AFTER, e não BEFORE.

   Os itens são lidos de `agendamento_servicos`, que aponta para o
   agendamento. Num BEFORE a linha ainda não está gravada no estado que o
   resto do gatilho enxerga, e o `insert` da comanda referenciaria um
   agendamento que, para ele, ainda não terminou de existir. */
drop trigger if exists tg_agend_sem_comanda on public.agendamentos;
create trigger tg_agend_sem_comanda
  after update of status on public.agendamentos
  for each row execute function public.tg_agendamento_sem_comanda();

-- ---------------------------------------------------------------------------
-- 5) Quem pode perguntar
--
-- `usa_comanda()` responde sobre CONFIGURAÇÃO — e sobre o PLANO, desde que
-- o Grátis ficou sem caixa: aberta a quem tem conta, dizia de qualquer restaurante
-- se ele paga ou não. A tela não a chama (ela faz a mesma peneira com o que
-- já carregou); quem chama é o gatilho da comanda automática e a vitrine,
-- os dois `security definer`. Fechada a todos. Ver o 57_plano_fechado.sql.
-- ---------------------------------------------------------------------------
revoke all on function public.usa_comanda(uuid) from public, anon, authenticated;
grant execute on function public.usa_comanda(uuid) to service_role;

-- ###########################################################################
-- ## 29_confirmacao.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 29: o restaurante confirma, ou o link confirma sozinho
--
-- "O cliente receberá uma mensagem de confirmação. Isso é configurável: ou o
--  dono confirma, ou a confirmação é automática assim que o cliente marca."
--
-- ── COMO ERA ──────────────────────────────────────────────────────────────
-- O `agendar()` gravava `'confirmado'` escrito à mão. O status `'pendente'`
-- existia no schema desde o começo e era tratado em todo lugar — `ha_choque`
-- conta ele, o `porque_nao_agenda` conta ele, a cota conta ele — mas NADA
-- NESTE SISTEMA CRIAVA UM. Era uma porta pronta que ninguém abria.
--
-- ── ⚠ E POR QUE NÃO BASTAVA TROCAR A PALAVRA ──────────────────────────────
-- Trocar `'confirmado'` por `'pendente'` no `agendar()` mandaria, no mesmo
-- instante, um WhatsApp dizendo "Seu horário está confirmado" — de um horário
-- que o dono ainda não olhou.
--
-- O `tg_notificar_agendamento()` do 21 dispara no INSERT e aceita os dois
-- status. Então a mudança de verdade é nas duas pontas ao mesmo tempo:
--
--   · o 21 passa a exigir `confirmado` para a confirmação E para o lembrete
--   · este módulo acrescenta o gatilho que falta: quando o horário VIRA
--     confirmado, a mensagem sai naquele momento
--
-- Sem o segundo, o restaurante confirmaria e a cliente nunca saberia.
--
-- ── O QUE CONTINUA SAINDO NA HORA ─────────────────────────────────────────
-- O aviso para quem vai atender (`tipo = 'novo'`). É ele que avisa o dono de
-- que tem coisa esperando resposta — segurá-lo até a confirmação seria pedir
-- que ele confirmasse algo que ninguém contou que existe.
--
-- ── O HORÁRIO FICA SEGURO ENQUANTO ESPERA ─────────────────────────────────
-- `ha_choque()` no 14 já conta `'pendente'`, então a cadeira fica reservada
-- enquanto o dono decide. Se não contasse, duas pessoas marcariam o mesmo
-- horário durante a espera — e uma delas ouviria "não" depois de já ter
-- combinado o dia.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O INTERRUPTOR
--
-- ⚠ O PADRÃO É AUTOMÁTICO, que é como o sistema sempre funcionou. Se a
-- ausência da chave valesse "o dono confirma", todo restaurante que já usa o link
-- acordaria amanhã com a agenda cheia de pendências que ninguém pediu — e
-- clientes esperando uma resposta que o dono não sabe que deve dar.
--
-- A peneira é de texto pelo mesmo motivo do 28: `'abacaxi'::boolean` LEVANTA
-- no Postgres, e um cast desprotegido aqui derrubaria TODA marcação do restaurante.
-- ---------------------------------------------------------------------------
/* ⚠ `security definer`, e a falta dele reprovou a seção 7 do teste.

   A função lê `public.saloes`, e a RLS dessa tabela é para gente com vínculo.
   Rodando como quem chama, `anon` levava `permission denied for table saloes`
   — e quem abre o link da cliente é exatamente `anon`.

   O efeito na tela seria mudo: a chamada falha, o `catch` da página engole, e
   ela cai no padrão "confirma sozinho". A cliente de um restaurante que confirma à
   mão leria "Pronto, está confirmado" de um horário pendente.

   Não abre nada: a resposta é um sim ou não sobre a política de um restaurante cujo
   link é público de propósito, e o `p_salao` é o mesmo id que está na URL. */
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

-- ---------------------------------------------------------------------------
-- 2) ⚠ A MENSAGEM QUE ESPERAVA O DONO
--
-- Reaproveita a MESMA função do 21, e isso não é economia de linhas: é a
-- garantia de que a confirmação que sai depois é idêntica à que sai na hora.
-- Uma segunda função escrita aqui divergiria da primeira no dia em que alguém
-- mexesse em só uma delas — e ninguém perceberia, porque as duas "funcionam".
--
-- Os três `insert` de lá terminam em `on conflict (salao_id, chave) do
-- nothing`, então rodar de novo não duplica nada. Confirmar duas vezes, ou
-- confirmar um horário que já tinha saído confirmado, não manda dois
-- WhatsApps.
--
-- O `when` faz o trabalho de decidir: só na TRANSIÇÃO para confirmado. Posto
-- na condição do gatilho, e não dentro da função, porque a função é do 21 e
-- não deve saber que este módulo existe.
-- ---------------------------------------------------------------------------
drop trigger if exists tg_notif_agend_confirmado on public.agendamentos;
create trigger tg_notif_agend_confirmado
  after update of status on public.agendamentos
  for each row
  when (new.status = 'confirmado' and old.status is distinct from 'confirmado')
  execute function public.tg_notificar_agendamento();

-- ---------------------------------------------------------------------------
-- 3) Quem pode perguntar
--
-- ⚠ `anon` TAMBÉM, e aqui é diferente do 28. A página da cliente precisa saber
-- ANTES de ela confirmar se o horário vai ficar pendente — é o que decide
-- entre "Pronto, está confirmado" e "Você receberá uma mensagem de
-- confirmação". E quem abre o link não tem conta.
--
-- Não vaza nada: a resposta é um sim ou não sobre a política de um restaurante cujo
-- link é público de propósito.
-- ---------------------------------------------------------------------------
revoke all on function public.confirma_automatico(uuid) from public;
grant execute on function public.confirma_automatico(uuid) to anon, authenticated;

-- ###########################################################################
-- ## 30_painel.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 30: os números do dashboard
--
-- Uma chamada só devolve tudo o que os cartões do dashboard desenham. A tela
-- não soma nada: escolhe o que mostrar e desenha o que veio.
--
-- ── POR QUE ISTO É UMA FUNÇÃO E NÃO DOZE CHAMADAS DE `relatorio()` ────────
-- O cartão do faturamento anual precisa de doze meses. Pelo `relatorio()`
-- seriam doze idas ao banco para abrir uma tela — num celular em rede de
-- restaurante, é a tela que demora tanto que ninguém abre duas vezes.
--
-- ── ⚠ E POR QUE O FATURAMENTO É CONTADO EXATAMENTE COMO LÁ ───────────────
-- Comanda FECHADA, pelo `fechada_em`, somada pela vista `comandas_totais`.
-- É a mesma definição do `relatorio()` e do Caixa, e isso não é detalhe: este
-- projeto já teve dois faturamentos discordando na mesma tela, e a conclusão
-- do dono — com razão — é parar de confiar no sistema inteiro.
--
-- Vale nos dois modos do restaurante. Com comanda, é a comanda que a recepção
-- fecha; sem comanda, o gatilho `tg_agend_sem_comanda` cria uma comanda
-- fechada quando o atendimento vira "concluído". Os dois caminhos terminam
-- na mesma linha, então uma consulta só serve para os dois.
--
-- ── ⚠ O FUSO É O DO RESTAURANTE, NUNCA O DE QUEM OLHA ──────────────────────────
-- Um dono viajando leria o mês começando às 20h do dia 31. Já custou caro
-- neste projeto mais de uma vez: toda data que o banco compara está no fuso
-- do restaurante.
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

    /* ── O QUE ESTÁ ESPERANDO O DONO ──────────────────────────────────────
       Agendamento pendente é cliente que pediu horário e ainda não teve
       resposta. É o número mais urgente do dashboard: cada unidade aqui é
       alguém esperando, e esperando é como se perde a marcação para o restaurante
       da esquina.

       Só do dia de hoje para a frente: pendente de semana passada já não é
       tarefa, é histórico, e misturar os dois faria o número nunca zerar. */
    'pendentes', (
      select count(*) from public.agendamentos a
       where a.salao_id = p_salao and a.status = 'pendente'
         and (a.inicio at time zone v_fuso)::date >= v_hoje),

    -- Quem vem hoje e ainda não foi atendido. O número que responde "posso
    -- sair para almoçar?".
    'hojeRestam', (
      select count(*) from public.agendamentos a
       where a.salao_id = p_salao
         and a.status in ('pendente','confirmado','em_atendimento')
         and (a.inicio at time zone v_fuso)::date = v_hoje),

    /* ── O QUE MAIS VENDE, NOS ÚLTIMOS 90 DIAS ────────────────────────────
       Noventa e não trinta: restaurante tem serviço de intervalo longo — luzes,
       progressiva — que em trinta dias aparece uma vez e some do ranking,
       embora seja o que paga o mês.

       Sai do ITEM, e não da comanda: uma cliente que fez corte e escova
       conta para os dois. */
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

    -- As clientes que mais gastaram no mesmo período. É com quem o restaurante
    -- fala primeiro quando abre uma agenda ou lança um pacote.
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

-- ###########################################################################
-- ## 31_dias_servico.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 31: o serviço que só é feito em certos dias
--
-- "Escova só de quinta a sábado." Pedido de quem tem serviço longo que só cabe
-- em dia de movimento fraco, e de quem tem profissional que vem dois dias por
-- semana fazer uma coisa específica.
--
-- ── O QUE JÁ EXISTIA, E POR QUE NÃO SERVIA ────────────────────────────────
-- A restrição de dia só existia DENTRO do pacote (`pacotes.so_nos_dias`, no
-- 27). Aquela é outra pergunta: ela diz em que dias a SESSÃO DO PACOTE pode
-- ser usada, vale só para quem tem o pacote, e o restaurante continua vendendo o
-- mesmo serviço a preço cheio nos outros dias. Esta aqui é sobre o serviço em
-- si, para todo mundo.
--
-- ── ⚠ ONDE A REGRA MORA, E POR QUE ─────────────────────────────────────────
-- No `porque_nao_agenda()`, que é a ÚNICA porta da política da agenda online.
-- Três coisas saem de graça por morar ali:
--
--   · o `horarios_livres()` a respeita sozinho — ele começa perguntando a esta
--     função e desiste quando ela responde. Então o dia deixa de oferecer
--     horário sem nenhuma linha a mais;
--   · o `agendar()` também pergunta antes de gravar, então a recusa é do
--     BANCO. Ninguém marca a segunda-feira mexendo no navegador;
--   · e a RECEPÇÃO continua livre. O painel grava na tabela direto, sem passar
--     por aqui. É a mesma divisão de sempre neste projeto: o link é uma
--     peneira de política, a recepção é a dona da agenda. Se a cliente ligar
--     pedindo escova na segunda e a dona quiser fazer, ela marca.
--
-- ── ⚠ NULO E VAZIO QUEREM DIZER A MESMA COISA AQUI, DE PROPÓSITO ──────────
-- Em quase todo o resto deste projeto ausente e vazio são estados diferentes,
-- e confundi-los já causou defeito três vezes. Aqui eles são o MESMO estado —
-- "todos os dias" — e é decisão, não descuido:
--
--   · nulo é o serviço que nunca foi tocado. Todo serviço que já existe nasce
--     assim no dia em que esta coluna aparece, e nenhum deles pode mudar de
--     comportamento;
--   · vazio seria "nenhum dia". Um serviço que não pode ser marcado em dia
--     nenhum não é uma configuração, é um serviço DESLIGADO — e para isso já
--     existe o `ativo`, que diz a mesma coisa num lugar onde o dono procura.
--
-- Lido como "nenhum dia", o vazio faria o serviço sumir do link sem aviso, e o
-- dono passaria a tarde procurando o defeito numa tela que está funcionando.
-- A tela do painel também se recusa a salvar zero dias; esta linha é a
-- segunda tranca, para o caso de o valor chegar por outro caminho.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) A coluna — ⚠ DECLARADA NO 25_loja.sql, e não aqui
--
-- `servicos.dias` é `smallint[]` no padrão do Postgres: 0 = domingo. O mesmo
-- formato de `pacotes.dias`, de propósito — duas grafias para a mesma ideia
-- dentro do mesmo banco é convite para erro de fuso disfarçado de erro de
-- índice.
--
-- Ela é desta funcionalidade, mas a linha `alter table` está no 25_loja.sql,
-- logo acima da `vitrine()`. Motivo do Postgres, não de arquitetura: a
-- `vitrine()` é função SQL, o `create or replace` COMPILA o corpo na hora, e
-- ela lê `v.dias`. Nas duas montagens o 25 roda antes do 31, então declarar
-- aqui faria o install inteiro parar com "column v.dias does not exist".
-- Aconteceu, e é o tipo de erro que só aparece na instalação do zero.
--
-- Aqui fica só o `comment`, que é onde um DBA vai procurar o significado.
-- ---------------------------------------------------------------------------
comment on column public.servicos.dias is
  'Dias da semana em que o LINK oferece este serviço (0=domingo). NULL ou vazio = todos os dias. A recepção nunca é limitada por isto.';

-- ---------------------------------------------------------------------------
-- 2) Qual serviço do pedido não cabe neste dia?
--
-- Devolve a frase pronta, ou NULL quando não há nada a barrar. Texto e não
-- booleano pelo mesmo motivo do `pacote_fora_do_dia()`: recusa sem motivo
-- escrito é igual a horário que some. A cliente abre a segunda-feira, não vê
-- nada, e conclui que o restaurante fechou.
--
-- ⚠ BASTA UM SERVIÇO DO PEDIDO ESTAR FORA. Ela escolheu corte + escova para o
-- mesmo horário; se a escova não é feita na segunda, o par não cabe na
-- segunda. Barrar só quando TODOS estão fora deixaria passar a marcação de um
-- combinado que o restaurante não consegue cumprir — e o problema só apareceria com
-- a cliente sentada na cadeira.
--
-- A frase nomeia o serviço porque ela pode ter escolhido três: sem o nome, a
-- pessoa não sabe qual tirar do carrinho para resolver.
-- ---------------------------------------------------------------------------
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

  /* ⚠ O DIA SAI DA DATA, E NÃO DE `now()`. Quem chama já converteu o instante
     para a data DO RESTAURANTE — é o `porque_nao_agenda()` e o `agendar()`, os dois
     pelo fuso do restaurante. Recalcular aqui com o fuso do servidor poria a
     quinta-feira de alguém na quarta, e seria um daqueles defeitos que só
     aparecem depois das 21h. */
  v_dia := extract(dow from p_data)::smallint;

  select s.nome, s.dias into v_nome, v_dias
    from public.servicos s
   where s.id = any(p_servicos)
     and s.dias is not null
     and cardinality(s.dias) > 0        -- vazio é "todos", ver o cabeçalho
     and not (v_dia = any(s.dias))
   order by s.nome
   limit 1;

  if v_nome is null then return null; end if;

  /* A frase diz as três coisas que resolvem sozinhas: o que não cabe, quando
     cabe, e o que fazer agora. Sem a última ela fica sabendo que não pode e
     não sabe o que fazer — que é o mesmo que não ter resposta. */
  /* ⚠ SEM CONCORDÂNCIA DE GÊNERO NA FRASE. Aqui estava "%s é feito só %s", e
     saía "Escova é feito só quinta" — o nome do serviço é texto livre do dono,
     e metade deles é feminino. Não dá para adivinhar o gênero, e errar a
     concordância numa recusa é o tipo de detalhe que faz a página parecer
     descuidada exatamente no momento em que ela está negando alguma coisa.

     Dois-pontos resolvem sem adivinhar nada. */
  return format(
    '%s: só %s. Escolha um desses dias, tire este serviço do pedido, '
    || 'ou chame o restaurante no WhatsApp.',
    v_nome, public.dias_por_extenso(v_dias));
end $$;

comment on function public.servico_fora_do_dia(uuid[], date) is
  'Frase de recusa quando algum serviço do pedido não é feito no dia da semana pedido. NULL quando não há nada a barrar. Só o link usa: a recepção marca por fora.';

/* ⚠ SEM GRANT NENHUM, e não `to anon, authenticated`.

   Eu tinha liberado as duas para o anon por reflexo — "é o link que usa, o
   link é anônimo". Errado: quem o link chama é a `porque_nao_agenda()` e o
   `entrar_na_fila()`, e as duas são `security definer`. Enquanto elas rodam,
   quem executa é o DONO da função, não a cliente — então a ajudante não
   precisa estar aberta a ninguém.

   Quem apontou foi o `portas.test.sql`, que cobra justificativa de toda
   `security definer` aberta ao anon. E ele só chegou a rodar porque o
   `tests/rodar.sh` passou a instalar o módulo 31 — antes ele parava no 29, e
   estas duas funções nunca existiram no banco de teste. Um guarda que não
   enxerga metade da casa não é um guarda.

   Aberta ao anon, `servico_fora_do_dia` é uma consulta sobre serviços de
   QUALQUER restaurante, com o id no parâmetro: um id adivinhado devolve o nome do
   serviço na frase de recusa. Pouco, mas é mais do que zero, e de graça. */
revoke all on function public.servico_fora_do_dia(uuid[], date) from public;

-- ---------------------------------------------------------------------------
-- 2b) A MESMA PERGUNTA, PARA UM PERÍODO INTEIRO
--
-- A lista de espera não pede um dia: pede uma JANELA ("de 27 a 30, qualquer
-- turno"). A pergunta certa ali é outra — existe ALGUM dia dessa janela em
-- que o restaurante faz tudo o que ela pediu?
--
-- ── ⚠ POR QUE ISTO PRECISOU EXISTIR ───────────────────────────────────────
-- Sem ela, o mesmo link RECUSAVA marcar escova na segunda, com a frase certa,
-- e ACEITAVA a cliente na fila de espera de domingo a quarta — uma janela em
-- que a escova não é feita em dia nenhum.
--
-- É a pior forma de falhar que este projeto conhece: nada dá erro, a cliente
-- recebe um "pronto, a gente te avisa", e espera um telefonema que não pode
-- acontecer. Do lado do restaurante também não aparece nada — a fila tem um pedido
-- impossível no meio dos possíveis.
--
-- ⚠ E BASTA UM DIA PARA ACEITAR. Se a janela pega uma quinta, a fila é
-- legítima: o restaurante vai oferecer a quinta. Recusar uma janela por ela conter
-- dias ruins seria recusar quase todas — quase toda janela de uma semana tem
-- pelo menos um dia de fora.
-- ---------------------------------------------------------------------------
create or replace function public.servico_fora_do_periodo(
  p_servicos uuid[], p_de date, p_ate date)
returns text language plpgsql stable security definer set search_path = public as $$
declare v_dia date;
begin
  if p_servicos is null or cardinality(p_servicos) = 0
     or p_de is null or p_ate is null or p_ate < p_de then
    return null;
  end if;

  /* Sai no primeiro dia que serve. A janela é limitada pelo `dias_liberados`
     de quem chama, então isto roda dezenas de vezes, não milhares — e para na
     primeira quinta-feira que aparecer. */
  for v_dia in select d::date from generate_series(p_de, p_ate, interval '1 day') d
  loop
    if public.servico_fora_do_dia(p_servicos, v_dia) is null then
      return null;
    end if;
  end loop;

  -- Nenhum dia serve: a frase é a mesma da recusa de marcar, para a cliente
  -- não receber duas explicações diferentes do mesmo motivo.
  return public.servico_fora_do_dia(p_servicos, p_de);
end $$;

comment on function public.servico_fora_do_periodo(uuid[], date, date) is
  'Frase de recusa quando NENHUM dia do período serve para os serviços pedidos. NULL quando pelo menos um serve. Usada pela lista de espera.';

-- Sem grant, pelo mesmo motivo da irmã: quem a chama é o `entrar_na_fila()`,
-- que é `security definer` e roda como dono.
revoke all on function public.servico_fora_do_periodo(uuid[], date, date) from public;

-- ---------------------------------------------------------------------------
-- 3) A POLÍTICA DA AGENDA ONLINE, COM O DIA DO SERVIÇO NO MEIO
--
-- ⚠ VAI INTEIRA, E NÃO UM REMENDO. `create or replace function` não sabe
-- acrescentar linha: o corpo que estiver aqui é o corpo que vale. Esta é cópia
-- fiel da versão do 19_teto_online.sql com UM bloco a mais — e, como este
-- arquivo tem número maior, é esta que passa a valer.
--
-- ⚠ E É POR ISSO QUE REINSTALAR UM MÓDULO SOZINHO NUM BANCO JÁ MONTADO
-- ESTRAGA COISA. Rodar o 19 por cima de um banco com o 31 devolve a versão
-- sem esta regra, sem erro nenhum, porque é tudo `create or replace`. Para
-- mexer no SQL, monte do zero. Está escrito no `tests/bancada/subir.sh` com o
-- caso concreto que custou uma hora.
--
-- ── ONDE O BLOCO NOVO ENTRA, E POR QUE AÍ ─────────────────────────────────
-- Depois das duas conferências de data e antes dos dois limites do fim.
--
--   · depois de "essa data já passou" e de "a agenda está liberada até": uma
--     data de ontem é problema maior, e dizer "escova é feita só às quintas"
--     sobre uma quinta-feira do mês passado seria uma resposta certa para a
--     pergunta errada;
--   · antes dos limites do balcão e da rajada, que são os únicos que a pessoa
--     NÃO tem como resolver. Mandá-la ao WhatsApp antes de avisar que bastava
--     trocar de dia é mandá-la embora à toa.
-- ---------------------------------------------------------------------------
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

  -- ── O DIA DA SEMANA DO SERVIÇO ─────────────────────────────────────────
  -- Serviço sem dias marcados não passa por aqui: a função devolve NULL e
  -- nada muda para ele. É o caso de todo serviço que já existe.
  v_motivo := public.servico_fora_do_dia(p_servicos, p_data);
  if v_motivo is not null then
    return v_motivo;
  end if;

  /* ── A RESERVA DO BALCÃO ───────────────────────────────────────────────
     A conta é em minutos e inclui o que está sendo pedido AGORA: sem isso a
     última marcação sempre passaria, e a reserva vazaria um atendimento
     inteiro — logo o maior deles, porque é o que mais demora a caber. */
  v_jornada := public.minutos_de_jornada(p_profissional, p_data);
  if v_jornada > 0 then
    v_online := public.minutos_online_no_dia(p_profissional, p_data);
    v_pedido := public.duracao_dos_servicos(p_profissional, p_servicos);
    if (v_online + v_pedido) * 100 > v_jornada * public.teto_online_pct(v_salao) then
      return 'Este dia já está quase todo marcado. '
          || 'Chame o restaurante no WhatsApp que a gente encaixa você.';
    end if;
  end if;

  /* ── O FREIO DE RAJADA ─────────────────────────────────────────────────
     Nenhuma das duas frases fala em limite, cota ou teto, e é decisão: quem
     lê isto na esmagadora maioria das vezes é uma cliente de verdade num
     restaurante movimentado, e ela precisa de um caminho, não da explicação de um
     mecanismo. O caminho é o WhatsApp, onde tem gente.

     E para quem está do outro lado tentando encher a agenda, a frase também
     não entrega nada: não diz qual é o número nem quanto falta. */
  if public.rajada_online(v_salao) >= public.teto_online_rajada(v_salao) then
    return 'A marcação pela internet está congestionada agora. '
        || 'Tente daqui a pouco, ou chame o restaurante no WhatsApp.';
  end if;

  return null;
end $$;

-- ###########################################################################
-- ## 32_produto_cadastro.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 32: o que faltava no cadastro de produto
--
-- Três coisas, vindas da comparação com os prints que o dono mandou:
--
--   1. o PREÇO pode ficar escondido da cliente sem esconder o produto;
--   2. cada PROFISSIONAL pode ter comissão própria naquele produto;
--   3. o estoque passa a ter HISTÓRICO — quem mexeu, quando, e por quê.
--
-- A coluna `preco_visivel` é declarada no 25_loja.sql, junto com
-- `servicos.dias` e pelo mesmo motivo do Postgres: a `vitrine()` é função SQL,
-- o `create or replace` compila o corpo na hora, e nas duas montagens o 25
-- roda antes deste arquivo. O comentário completo está lá.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O PREÇO ESCONDIDO — e por que não é o mesmo que esconder o produto
--
-- `venda_online` já decide se o produto APARECE na loja. Este é outro eixo: o
-- produto aparece, com foto e nome, e o valor sai por WhatsApp.
--
-- Não é firula de vitrine. Produto de revenda com preço tabelado pelo
-- fabricante, produto que o restaurante vende mais caro que a farmácia da esquina,
-- e produto cujo preço muda toda semana — nos três casos o dono quer mostrar
-- que tem, e não quer publicar quanto custa.
--
-- ⚠ PADRÃO `true`, e é o que faz esta linha não mudar nada. Todo produto que
-- já existe passa a ter `preco_visivel = true`, que é exatamente o que a loja
-- faz hoje. Ninguém acorda com a loja diferente.
-- ---------------------------------------------------------------------------
comment on column public.produtos.preco_visivel is
  'O preço aparece na loja do link? Padrão true — o que a loja sempre fez. False mostra o produto sem o valor, e a cliente pergunta no WhatsApp.';

-- ---------------------------------------------------------------------------
-- 2) COMISSÃO DO PRODUTO POR PROFISSIONAL
--
-- Espelho de `servicos_profissionais`, e de propósito: a mesma ideia com duas
-- formas diferentes dentro do mesmo banco é convite para erro.
--
-- ⚠ `id` PRÓPRIO, E NÃO SÓ A CHAVE DO PAR. É a mesma lição que
-- `servicos_profissionais` aprendeu doendo: o `Dados.subir()` compara os
-- retratos por `id`, e linha sem ele vira a chave `undefined` — duas viram a
-- mesma, a segunda sobrescreve a primeira, e sobe UMA. Sem erro nenhum. O
-- dono cadastraria a comissão de cinco pessoas e o banco ficaria com uma.
-- ---------------------------------------------------------------------------
create table if not exists public.produtos_profissionais (
  id             uuid primary key default gen_random_uuid(),
  produto_id     uuid not null references public.produtos(id) on delete cascade,
  profissional_id uuid not null references public.profissionais(id) on delete cascade,
  /* Anuláveis, e é o ponto: nulo quer dizer "este degrau não fala em
     comissão, herda de baixo". Zero quer dizer "fala, e é zero". A diferença
     é o que permite escrever "a Ana ganha 20% em tudo, menos neste produto,
     onde não ganha nada". */
  comissao_pct   numeric(5,2) check (comissao_pct between 0 and 100),
  comissao_fixa  numeric(10,2) check (comissao_fixa >= 0),
  unique (produto_id, profissional_id)
);

comment on table public.produtos_profissionais is
  'Exceção de comissão de um produto para um profissional. Linha ausente = usa a comissão do produto. Espelho de servicos_profissionais.';

alter table public.produtos_profissionais enable row level security;

/* As mesmas duas policies de `servicos_profissionais`, pelo mesmo desenho:
   quem tem acesso ao restaurante LÊ, quem é gestão ESCREVE.

   ⚠ E separadas por verbo, nunca `for all` numa só. Policy `for all` vale
   também para SELECT, e o Postgres soma as permissivas com OU: uma policy de
   escrita da gestão ao lado de uma de leitura restrita anula a restrição. É
   um dos dois defeitos que os testes deste projeto pegaram antes de existir
   tela, e está no README. */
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

-- ---------------------------------------------------------------------------
-- 2b) A ESCADA DA COMISSÃO, COM O DEGRAU DO PRODUTO NO PAR
--
-- ⚠ VAI INTEIRA. `create or replace function` não acrescenta linha: o corpo
-- que estiver aqui é o que vale. Esta é cópia fiel da versão do
-- 16_comissao.sql com o ramo do produto no degrau 1.
--
-- ⚠ E ESTA FUNÇÃO DECIDE DINHEIRO. O que ela devolve é congelado dentro da
-- comanda pelo gatilho — quer dizer que um erro aqui não aparece na tela: ele
-- aparece no acerto do mês, semanas depois, quando a profissional conferir o
-- que recebeu. Por isso o degrau novo é o PRIMEIRO e não muda mais nada:
-- produto sem linha no par cai exatamente onde caía antes.
--
-- A ordem dos quatro degraus continua a mesma, e ela é a regra do negócio:
--   1. o par     — "a Ana ganha 30% nesta pomada"
--   2. o catálogo— "esta pomada paga 15% para quem vender"
--   3. a pessoa  — "a Ana ganha 20% em tudo"
--   4. zero      — ninguém disse nada
-- ---------------------------------------------------------------------------
create or replace function public.comissao_de(
  p_tipo text, p_servico uuid, p_produto uuid, p_profissional uuid,
  out pct numeric, out fixa numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  -- 1) o par
  if p_tipo = 'servico' and p_servico is not null and p_profissional is not null then
    select sp.comissao_pct, sp.comissao_fixa into pct, fixa
      from public.servicos_profissionais sp
     where sp.servico_id = p_servico and sp.profissional_id = p_profissional
       and (sp.comissao_pct is not null or sp.comissao_fixa is not null);
    if found then
      return;
    end if;
  elsif p_tipo = 'produto' and p_produto is not null and p_profissional is not null then
    /* O degrau novo. A mesma exigência do ramo do serviço: a linha só vale se
       DISSER alguma coisa. Uma linha com os dois campos nulos existe para
       nada — e, se valesse, pararia a escada aqui e devolveria nulo, que é
       zero por outro caminho. A pessoa perderia a comissão do produto e
       ninguém saberia por quê. */
    select pp.comissao_pct, pp.comissao_fixa into pct, fixa
      from public.produtos_profissionais pp
     where pp.produto_id = p_produto and pp.profissional_id = p_profissional
       and (pp.comissao_pct is not null or pp.comissao_fixa is not null);
    if found then
      return;
    end if;
  end if;

  -- 2) o catálogo
  if p_tipo = 'servico' and p_servico is not null then
    select sv.comissao_pct, sv.comissao_fixa into pct, fixa
      from public.servicos sv
     where sv.id = p_servico
       and (sv.comissao_pct is not null or sv.comissao_fixa is not null);
    if found then
      return;
    end if;
  elsif p_tipo = 'produto' and p_produto is not null then
    -- Produto sempre diz alguma coisa: `comissao_pct` é not null aqui.
    select pd.comissao_pct, pd.comissao_fixa into pct, fixa
      from public.produtos pd
     where pd.id = p_produto;
    if found then
      return;
    end if;
  end if;

  -- 3) a pessoa
  if p_profissional is not null then
    select pr.comissao_pct, pr.comissao_fixa into pct, fixa
      from public.profissionais pr
     where pr.id = p_profissional;
    if found then
      return;
    end if;
  end if;

  -- 4) ninguém disse nada
  pct := 0; fixa := 0;
end $$;

comment on function public.comissao_de(text, uuid, uuid, uuid) is
  'A escada: par, catálogo, pessoa, zero. Vale para serviço e para produto. Não aceita taxa por parâmetro.';

revoke all on function public.comissao_de(text, uuid, uuid, uuid)
  from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3) O HISTÓRICO DO ESTOQUE
--
-- `produtos.estoque` diz quanto TEM. Não diz como chegou ali, e é a segunda
-- pergunta que todo dono faz quando o número não bate com a prateleira:
-- "quem mexeu nisso?".
--
-- ── ⚠ UM LUGAR SÓ ESCREVE, E É O QUE EVITA CONTAR DUAS VEZES ──────────────
-- O estoque muda por dois caminhos: a comanda fechando (o 26_estoque) e o
-- dono digitando outro número no cadastro. A tentação é registrar nos dois
-- lugares — e aí a baixa da comanda vira DUAS linhas no histórico, porque o
-- 26 mexe na mesma coluna que o gatilho do cadastro observa.
--
-- Então quem escreve é um gatilho só, na própria `produtos`, que vê toda
-- mudança da coluna venha de onde vier. O MOTIVO é que viaja: o 26 avisa,
-- antes de baixar, que aquela mudança é uma venda. Quem não avisar é ajuste.
--
-- ⚠ O aviso é `set_config(..., true)` — LOCAL À TRANSAÇÃO. Sem o `true` ele
-- valeria para a conexão inteira, e a conexão é reaproveitada: o próximo
-- ajuste à mão de qualquer restaurante sairia rotulado como venda daquela comanda.
-- ---------------------------------------------------------------------------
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

/* ⚠ SÓ LEITURA, E SÓ PARA QUEM TEM ACESSO AO RESTAURANTE. Não existe policy de
   escrita de propósito: quem grava é o gatilho, que é `security definer` e
   não passa por RLS. Histórico que a tela pode escrever não é histórico — é
   um campo de texto com outro nome. */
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
  -- Gravar o mesmo número por cima não é movimento. O painel salva o produto
  -- inteiro a cada edição, então isto acontece o tempo todo.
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

-- ---------------------------------------------------------------------------
-- 3b) A BAIXA DA COMANDA, AGORA DIZENDO QUE É VENDA
--
-- ⚠ VAI INTEIRA, de novo: cópia fiel do 26_estoque.sql com duas linhas de
-- `set_config` em volta do update. O comportamento da baixa não muda em nada
-- — e não pode mudar, porque o `estoque.test.sql` cobra a simetria entre
-- fechar e reabrir.
-- ---------------------------------------------------------------------------
create or replace function public.tg_comanda_estoque()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_sinal int;
begin
  /* As duas condições são a trava, e cada metade carrega peso. O
     `old.status <> 'fechada'` é o que impede a baixa dobrada quando o painel
     grava "fechada" por cima de "fechada" — que acontece a cada salvamento.
     Simplificar para `if new.status = 'fechada'` faria o estoque descer
     sozinho, sem venda nenhuma. É a mutação que o `estoque.test.sql` reprova. */
  if old.status <> 'fechada' and new.status = 'fechada' then
    v_sinal := -1;                       -- vendeu: sai do estoque
  elsif old.status = 'fechada' and new.status <> 'fechada' then
    v_sinal := 1;                        -- reabriu ou cancelou: volta
  else
    return null;                         -- aberta -> cancelada: nunca baixou
  end if;

  /* O recado para o gatilho do histórico, que é quem escreve. Local à
     transação (`true`), senão a conexão levaria o rótulo para o próximo que
     a usasse. */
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

  /* Apaga o recado. ⚠ E ELE JÁ MORRERIA SOZINHO: `set_config(..., true)` é
     local à transação, e cada chamada pelo PostgREST é uma transação própria.
     Estas duas linhas valem só para o caso de alguém, um dia, fechar uma
     comanda e mexer no estoque na MESMA transação — de dentro de outra função
     do banco, que é o único jeito de isso acontecer. Custam nada e escrevem a
     intenção; por isso a mutação que as remove sobrevive, e está anotada no
     `tests/mutacoes-produto-cadastro.sh` para ninguém "consertar" a suíte por
     causa dela. */
  perform set_config('pedihub.mov_motivo', '', true);
  perform set_config('pedihub.mov_comanda', '', true);

  return null;
end $$;

comment on function public.tg_comanda_estoque() is
  'Baixa o estoque ao fechar a comanda e devolve ao reabrir. Nunca recusa o fechamento. Marca o motivo para o histórico.';

-- ---------------------------------------------------------------------------
-- 3c) Ler o histórico de um produto
--
-- Gestão only, pelo mesmo motivo do relatório: o histórico mostra quanto o
-- restaurante comprou e vendeu de cada coisa.
-- ---------------------------------------------------------------------------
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
             -- O nome de quem mexeu, e não o uuid: a tela não tem como
             -- traduzir perfil, e o histórico existe para ser lido.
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

-- ###########################################################################
-- ## 33_preco_regras.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 33. PREÇO AVANÇADO: vigência, dia da semana e faixa de horário
--
-- Três regras para o mesmo serviço, que respondem a mesma pergunta do restaurante:
-- sábado à tarde lota e terça de manhã fica vazia.
--
--   VIGÊNCIA        "a partir de 1º de março a escova passa a R$ 80"
--   DIA DA SEMANA   "escova R$ 50 de terça a quinta, R$ 70 sexta e sábado"
--   FAIXA DE HORÁRIO "corte R$ 60 antes das 14h, R$ 80 depois das 17h"
--
-- ── ⚠ O PREÇO PASSA A SER UMA PERGUNTA, E QUEM RESPONDE É O BANCO ──────────
--
-- Até aqui "preço" era um número numa coluna, e cada lado lia a coluna que
-- conhecia. O resultado, MEDIDO antes de escrever este arquivo:
--
--     Corte feminino, catálogo .................. R$  90
--     Corte feminino com a Ana (servicos_profissionais) ... R$ 130
--
--     o LINK cobrava ....... R$ 130   (coalesce(sp.preco, sv.preco) no 09)
--     a RECEPÇÃO cobrava ... R$  90   (preco: sv.preco no app.html)
--
-- Quarenta reais de diferença no mesmo atendimento, decidido por quem clicou.
-- Não era a funcionalidade nova que faltava — era não existir UM lugar que
-- respondesse "quanto custa isto".
--
-- Agora existe: `preco_do_servico()`. E um gatilho em `agendamento_servicos`
-- aplica a resposta em TODA marcação, venha do link ou do painel. A tela pode
-- errar; a linha gravada, não.
--
-- ── A ESCADA, DE CIMA PARA BAIXO ───────────────────────────────────────────
--
--   1. a REGRA que casa com o dia e a hora da marcação, a mais específica
--   2. o preço do par serviço+profissional (`servicos_profissionais.preco`)
--   3. o preço do serviço (`servicos.preco`)
--
-- É a mesma forma da `comissao_de()` no 16, e de propósito: quem já entendeu
-- uma entende a outra.
--
-- ── ⚠ E O PREÇO CONTINUA CONGELANDO NA MARCAÇÃO ────────────────────────────
--
-- `agendamento_servicos.preco` é copiado no momento da marcação desde o
-- primeiro dia — "se o preço da tabela mudar amanhã, o que foi combinado com
-- o cliente continua valendo". Nada disso muda. O que muda é QUAL número é
-- copiado: antes era a coluna, agora é a resposta da escada para aquele dia e
-- aquela hora.
--
-- É o que impede o pior defeito possível numa tela de agenda: a cliente ver
-- R$ 50 na terça, o dono mudar a regra na quarta, e ela pagar R$ 70 no balcão.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) A TABELA DAS REGRAS
--
-- Uma linha por regra. Todos os recortes são OPCIONAIS e se combinam: uma
-- regra sem nada preenchido vale sempre, para todo mundo — que é como se
-- escreve "o preço novo entra hoje e pronto".
--
-- ⚠ `salao_id` existe mesmo dando para chegar nele pelo serviço. É o que o
-- RLS pergunta, e uma policy que precisa de JOIN para saber de quem é a linha
-- é uma policy que alguém vai escrever errado um dia.
-- ---------------------------------------------------------------------------
/* ⚠ A TABELA É DECLARADA NO 25_loja.sql, e não aqui, e isto é uma cópia
   inofensiva (`if not exists`) para quem rodar só este arquivo.

   O motivo é a ordem de compilação: a `vitrine()` do 25 lê `precos_regras`,
   corpo de função SQL compila na hora, e o 25 roda oito arquivos antes deste.
   Sem a tabela já de pé lá, a vitrine nem é criada e o install inteiro para.
   É a mesma razão de `servicos.dias` e `produtos.preco_visivel` morarem no 25.

   O dono da funcionalidade continua sendo este arquivo: RLS, policies, grants,
   a escada de preço e o gatilho estão todos aqui. */
create table if not exists public.precos_regras (
  id              uuid primary key default gen_random_uuid(),
  salao_id        uuid not null references public.saloes(id) on delete cascade,
  servico_id      uuid not null references public.servicos(id) on delete cascade,
  -- Nulo = vale para quem atender. Preenchido = só com esta pessoa.
  profissional_id uuid references public.profissionais(id) on delete cascade,
  preco           numeric(10,2) not null check (preco >= 0),
  -- Vigência. Nulo dos dois lados = desde sempre, para sempre.
  de              date,
  ate             date,
  /* Dias da semana, no padrão do Postgres e do JavaScript: 0 = domingo.
     Nulo ou vazio = todo dia. Mesma convenção do `servicos.dias` no 31 e do
     `pacotes.so_nos_dias` no 27 — três lugares, uma contagem só. */
  dias            smallint[],
  -- Faixa de horário em MINUTOS desde a meia-noite, como o resto da agenda.
  -- 14h = 840. Nulo dos dois lados = o dia inteiro.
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

-- ---------------------------------------------------------------------------
-- 2) QUEM ENXERGA
--
-- Ler é da equipe: quem atende precisa saber quanto custa o que ele faz.
-- Escrever é de gestor: preço é política comercial.
--
-- ⚠ Duas policies separadas por VERBO, e não uma `for all`. Uma policy só
-- daria a quem lê o direito de escrever no dia em que alguém trocasse o
-- `using` sem lembrar do `with check`.
-- ---------------------------------------------------------------------------
alter table public.precos_regras enable row level security;

drop policy if exists pr_ler on public.precos_regras;
create policy pr_ler on public.precos_regras for select to authenticated
  using (public.e_equipe(salao_id));

drop policy if exists pr_gerir on public.precos_regras;
create policy pr_gerir on public.precos_regras for all to authenticated
  using (public.e_gestor(salao_id))
  with check (public.e_gestor(salao_id));

/* ⚠ E O GRANT DE TABELA, que é outra coisa da policy.
   A policy diz QUAIS LINHAS a pessoa alcança; o grant diz se ela alcança a
   tabela. Sem ele o PostgREST responde "permission denied for table" antes de
   a policy ser consultada — e a mensagem não fala em linha nenhuma, o que
   manda quem for depurar procurar erro no lugar errado.

   ⚠ NADA PARA O `anon`. Quem não tem login recebe os preços prontos dentro da
   `vitrine()`, que é `security definer` e escolhe o que sai. A tabela crua
   traria o preço por profissional de qualquer restaurante a quem adivinhasse um id. */
grant select, insert, update, delete on public.precos_regras to authenticated;

-- ---------------------------------------------------------------------------
-- 3) A REGRA MAIS ESPECÍFICA
--
-- Várias regras podem casar com o mesmo horário. "Escova R$ 50 nas terças" e
-- "escova R$ 45 em março" se cruzam numa terça de março, e alguém tem que
-- ganhar — de um jeito que dê para explicar ao dono em uma frase.
--
-- A frase é: QUANTO MAIS RECORTES A REGRA TEM, MAIS ELA MANDA.
--
--   profissional  vale 8     "só com a Carla" é o recorte mais estreito
--   dias          vale 4
--   horário       vale 2
--   vigência      vale 1     o mais largo: um período costuma pegar semanas
--
-- Somando, a regra com mais recortes ganha. Empatou, vale a mais recente —
-- porque quem cadastrou depois estava corrigindo o que cadastrou antes.
--
-- ⚠ NÃO É O MENOR PREÇO QUE GANHA, e isso é decisão. "O mais barato ganha"
-- parece generoso e tira do dono o poder de cobrar MAIS num horário disputado
-- — que é metade do motivo de ele querer isto.
-- ---------------------------------------------------------------------------
create or replace function public.preco_regra_que_vale(
  p_servico uuid, p_profissional uuid, p_quando timestamptz)
returns numeric language sql stable set search_path = public as $$
  with onde as (
    select sa.fuso
      from public.servicos sv
      join public.saloes sa on sa.id = sv.salao_id
     where sv.id = p_servico
  ),
  /* O dia e a hora NO FUSO DO RESTAURANTE, que não é o fuso de quem está olhando.
     Uma cliente em Portugal marcando às 3h da manhã dela num restaurante de Porto
     Alegre tem que pegar o preço do dia que é lá. Mesma conta do
     `hoje_no_salao()` no 05. */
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

-- ---------------------------------------------------------------------------
-- 4) A ESCADA INTEIRA — A ÚNICA RESPOSTA PARA "QUANTO CUSTA"
--
-- Regra → par serviço+profissional → serviço. Quem chamar isto está certo;
-- quem ler uma coluna sozinha está adivinhando.
-- ---------------------------------------------------------------------------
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

-- A soma, para o `valor_previsto`. Mesma escada, uma linha por serviço.
create or replace function public.preco_dos_servicos(
  p_profissional uuid, p_servicos uuid[], p_quando timestamptz)
returns numeric language sql stable set search_path = public as $$
  select coalesce(sum(public.preco_do_servico(s, p_profissional, p_quando)), 0)
           ::numeric(10,2)
    from unnest(p_servicos) as s
$$;

comment on function public.preco_dos_servicos(uuid, uuid[], timestamptz) is
  'A soma da escada de preço para os serviços pedidos, neste horário.';

/* ── ⚠ E A VERSÃO SEM DATA, QUE FICOU PARA TRÁS ──────────────────────────
   `preco_dos_servicos(profissional, servicos)` nasceu no 05, quando preço era
   uma coluna só. Ela continua existindo — o `agendar()` antigo do 05 a chama,
   e o 09 substitui esse `agendar()`, então na prática ela ficou sem uso.

   "Sem uso" é o pior estado possível para uma função de dinheiro: ela não
   incomoda ninguém e responde a pergunta errada com cara de estar certa. A
   próxima pessoa que precisar de uma soma de preços vai achá-la pelo nome,
   chamar, e não receber regra nenhuma.

   Aqui ela passa a delegar, assumindo AGORA como horário. Quem não informou o
   horário quer saber quanto custa agora — e agora é uma resposta certa, não um
   palpite.

   ⚠ E É AQUI, no 33, e não lá no 05. Função SQL compila o corpo na hora de
   criar, e o 05 roda antes do 33: chamar `preco_do_servico()` de lá quebraria
   a instalação do zero. Redefinir no módulo de número maior é o padrão que o
   `sintaxe.test.js` conhece e cobra. */
create or replace function public.preco_dos_servicos(
  p_profissional uuid, p_servicos uuid[])
returns numeric language sql stable set search_path = public as $$
  select public.preco_dos_servicos(p_profissional, p_servicos, now())
$$;

comment on function public.preco_dos_servicos(uuid, uuid[]) is
  'A soma da escada de preço para AGORA. Prefira a versão com o horário: com regra de preço, o mesmo serviço custa diferente na terça de manhã e no sábado.';

-- ---------------------------------------------------------------------------
-- 5) ⚠ O GATILHO — É ELE QUE FAZ A REGRA VALER PARA TODO MUNDO
--
-- Sem esta parte, o arquivo inteiro seria uma funcionalidade que só o link
-- usa: o painel grava `agendamento_servicos` direto na tabela, e ele escrevia
-- `sv.preco` cru — foi assim que nasceram os R$ 40 de diferença lá em cima.
--
-- Aqui o banco reescreve o preço da linha com a resposta da escada, sempre, em
-- toda marcação. A tela pode errar; a linha gravada não.
--
-- ⚠ E SÓ NO INSERT. Um `update` na linha é conserto feito à mão pela recepção
-- — "combinei R$ 100 com ela" — e recalcular por cima disso desfaria a
-- combinação na frente da cliente. O congelamento continua sendo o que era:
-- vale o que foi decidido na hora de marcar.
-- ---------------------------------------------------------------------------
/* ⚠ E ELE PREENCHE O QUE VEIO EM BRANCO — NÃO REESCREVE O QUE VEIO DECIDIDO.

   A primeira versão reescrevia sempre, e a bateria mostrou o preço disso: o
   `sem-comanda.test.mjs` tem um caso chamado "atendimento que não custou
   nada", e ele passou a custar. A recepção lança uma CORTESIA por R$ 0,00 — ou
   uma manutenção coberta — e o gatilho devolvia o preço de tabela por cima.
   Não é caso raro, e o arquivo de teste já dizia isso por escrito.

   Reescrever sempre resolveria o defeito antigo (a recepção cobrando o preço
   do catálogo) ao custo de tirar dela o direito de combinar um valor. Os dois
   são dinheiro, e o segundo é pior: é o sistema desfazendo, em silêncio, o que
   a pessoa acabou de decidir na frente da cliente.

   Então o contrato é: QUEM NÃO DISSE, O BANCO DIZ. O `agendar()` do link manda
   nulo de propósito e recebe a escada; a recepção manda o número que ela quer,
   inclusive zero. O que impede a recepção de mandar o número ERRADO não é mais
   este gatilho — é o `precoDaEscada()` do painel, que responde a mesma escada
   e é comparado com o Postgres, caso a caso, no `preco.test.mjs`. */
/* ⚠ "QUEM NÃO DISSE, O BANCO DIZ" — MAS SÓ O BALCÃO PODE DIZER.

   O contrato acima dava o direito de combinar o valor a qualquer um da
   equipe, e a policy de escrita da tabela é da equipe inteira. A
   profissional, logada, mudava o preço do PRÓPRIO atendimento direto pela
   API — de R$ 80 para R$ 500 — e, no restaurante sem comanda, a comanda automática
   nascia com R$ 500 e a comissão dela subia junto. Achado pelo caça-bug.

   Agora: o balcão (dono, admin, recepção — `ve_agenda_toda`) continua
   mandando o número que quiser, cortesia inclusive. Quem mais estiver logado
   recebe a escada no insert, e numa alteração o preço fica como estava.
   Sem ninguém logado (o `agendar()` do link, rotinas do servidor) nada muda:
   o link já manda nulo. */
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

  -- Agendamento que não existe não acontece: a chave estrangeira barra antes.
  -- Esta saída é para a ordem de execução dentro de uma transação.
  if v_prof is null or v_inicio is null then new.preco := 0; return new; end if;

  new.preco := public.preco_do_servico(new.servico_id, v_prof, v_inicio);
  return new;
end $$;

/* ⚠ E O `default 0` PRECISA SAIR, senão o gatilho acima nunca vê um nulo.

   Com ele, omitir a coluna dá ZERO — e zero é indistinguível de "a recepção
   lançou uma cortesia". O contrato "quem não disse, o banco diz" só existe se
   houver como NÃO DIZER, e em SQL isso é o nulo.

   O `not null` fica: ele é conferido DEPOIS dos gatilhos `before`, então a
   linha nunca chega ao disco sem preço. O que muda é só quem preenche. */
alter table public.agendamento_servicos alter column preco drop default;

drop trigger if exists tg_preco_agend_servico on public.agendamento_servicos;
create trigger tg_preco_agend_servico
  before insert or update of preco on public.agendamento_servicos
  for each row execute function public.tg_preco_do_agendamento();

comment on function public.tg_preco_do_agendamento() is
  'Reescreve o preço da linha do agendamento com a escada do banco. É o que faz a regra valer também para o que a recepção marca.';

-- ---------------------------------------------------------------------------
-- 6) "A PARTIR DE R$ X", PARA A CAPA
--
-- Na capa a cliente ainda não escolheu dia nem hora, então não existe UM
-- preço — existe uma faixa. Mostrar o preço cheio de quem tem promoção de
-- terça é esconder a promoção; mostrar o mais barato como se fosse o preço é
-- prometer o que ela talvez não consiga.
--
-- Então a vitrine leva os dois números: o de sempre, e o menor que pode
-- acontecer dentro da janela que a agenda tem aberta. A tela escreve "a partir
-- de" só quando os dois diferem.
--
-- ⚠ A JANELA É A DA AGENDA, e não "todas as regras". Uma promoção que já
-- venceu, ou que só começa em agosto, não pode puxar o "a partir de" de hoje
-- para baixo — a cliente não consegue marcar lá.
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 7) QUEM PODE CHAMAR
--
-- ⚠ NENHUMA VAI PARA O `anon`, e não é esquecimento.
--
-- O link não chama nada disto: ele recebe os preços prontos dentro da
-- `vitrine()`, que é `security definer` e já peneira o que pode sair. Abrir
-- `preco_do_servico()` ao anônimo seria entregar uma calculadora da tabela de
-- preços de QUALQUER restaurante a quem adivinhasse um id — inclusive dos preços por
-- profissional, que é acerto interno da casa.
--
-- O gatilho roda como dono e não precisa de grant nenhum.
-- ---------------------------------------------------------------------------
revoke all on function public.preco_regra_que_vale(uuid, uuid, timestamptz) from public;
revoke all on function public.preco_do_servico(uuid, uuid, timestamptz)     from public;
revoke all on function public.preco_dos_servicos(uuid, uuid[], timestamptz) from public;
revoke all on function public.preco_minimo_do_servico(uuid, date)           from public;

/* ⚠ E A AJUDANTE VAI JUNTO, senão as duas de cima são promessa vazia.

   `preco_do_servico()` chama `preco_regra_que_vale()`, e NENHUMA das duas é
   `security definer` — de propósito: assim o RLS continua valendo, e quem
   pergunta só recebe resposta sobre o restaurante em que tem vínculo. Mas função
   sem `definer` roda como quem chamou, e quem chamou precisa alcançar as duas.

   Eu tinha dado grant só nas duas de fora. O painel recebia
   `permission denied for function preco_regra_que_vale` — e só apareceu
   quando o teste chamou a função direto, porque de dentro do `agendar()` e do
   gatilho, que são `definer`, ela sempre funcionou. Grant pela metade é a
   funcionalidade que existe para quem tem privilégio e some para o resto. */
grant execute on function public.preco_regra_que_vale(uuid, uuid, timestamptz)
  to authenticated;
grant execute on function public.preco_do_servico(uuid, uuid, timestamptz)
  to authenticated;
grant execute on function public.preco_dos_servicos(uuid, uuid[], timestamptz)
  to authenticated;

-- ###########################################################################
-- ## 34_cupons.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 34: CUPONS DE DESCONTO (agendamento no link e loja)
--
-- O restaurante cria um código — BEMVINDA10, NATAL15 — e a cliente digita no link:
-- na tela "Confira seu agendamento" e no carrinho da loja.
--
-- As regras que o dono escolhe:
--   · desconto em % ou em valor (R$);
--   · onde vale: agendamento, produtos, ou os dois;
--   · só alguns serviços (vazio = todos);
--   · validade: de / até (dias do restaurante);
--   · limite total de usos, e/ou 1 uso por cliente.
--
-- ⚠ O DESCONTO SAI DAQUI, NUNCA DO NAVEGADOR. A tela pergunta
-- (`conferir_cupom`) para mostrar o valor antes de confirmar, mas quem grava
-- é o `agendar()` (09_cliente.sql), que recalcula tudo na hora de marcar. Um
-- navegador que mandasse "desconto: 50" não teria onde mandar.
--
-- ⚠ O ITEM DO AGENDAMENTO CONTINUA COM O PREÇO CHEIO. O desconto mora em
-- `agendamentos.desconto` (e o `valor_previsto` já sai com ele descontado):
-- a comissão é calculada sobre o serviço, e o relatório sabe quanto o cupom
-- custou ao restaurante. A comanda nasce com o mesmo desconto (painel e 28).
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1) O cupom
-- ---------------------------------------------------------------------------
create table if not exists public.cupons (
  id               uuid primary key default gen_random_uuid(),
  salao_id         uuid not null references public.saloes(id) on delete cascade,
  codigo           text not null,
  tipo             text not null default 'pct' check (tipo in ('pct', 'valor')),
  valor            numeric(10,2) not null check (valor > 0),
  vale_agendamento boolean not null default true,
  vale_produtos    boolean not null default false,
  -- Nulo ou vazio = todos os serviços. Só pesa no agendamento.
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

/* O código é guardado em MAIÚSCULAS e sem espaço, pelo banco. A cliente
   digita "bemvinda10 " no celular e tem que valer; e dois cupons "Natal" e
   "NATAL" no mesmo restaurante seriam o mesmo para quem digita. */
-- Criar cupom é do Básico para cima (22_cotas, exigir_recurso).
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

-- ---------------------------------------------------------------------------
-- 2) Cada uso
--
-- Um uso do agendamento aponta para ele, e só CONTA enquanto o agendamento
-- valer: cancelado ou arquivado devolve o uso (a cliente desmarcou; o cupom
-- não pode morrer por isso). Apagado, o uso vai junto (cascade).
-- ---------------------------------------------------------------------------
create table if not exists public.cupom_usos (
  id             uuid primary key default gen_random_uuid(),
  cupom_id       uuid not null references public.cupons(id) on delete cascade,
  salao_id       uuid not null references public.saloes(id) on delete cascade,
  origem         text not null check (origem in ('agendamento', 'produtos')),
  agendamento_id uuid references public.agendamentos(id) on delete cascade,
  -- Nacional, só dígitos (sem o 55): é por ele que "1 por cliente" compara.
  telefone       text,
  desconto       numeric(10,2) not null default 0,
  criado_em      timestamptz not null default now()
);
create index if not exists ix_cupom_usos_cupom on public.cupom_usos (cupom_id);

/* A CONTA que usou (`auth.uid()`). Na loja é ela que identifica a cliente: o
   cupom da loja só vale com a cliente dentro da conta (6), e quem só compra
   pode nem ter ficha no restaurante — sem ficha não há telefone para o "1 por
   cliente" comparar. O padrão preenche sozinho, também no `agendar()` de quem
   está logada; sem login fica nulo. Coluna e padrão em dois passos: o padrão
   não reescreve as linhas que já existiam. */
alter table public.cupom_usos
  add column if not exists perfil_id uuid references auth.users(id) on delete set null;
alter table public.cupom_usos alter column perfil_id set default auth.uid();
create index if not exists ix_cupom_usos_perfil on public.cupom_usos (cupom_id, perfil_id);

-- ---------------------------------------------------------------------------
-- 3) O agendamento guarda o cupom e quanto ele descontou
-- ---------------------------------------------------------------------------
alter table public.agendamentos
  add column if not exists cupom_id uuid references public.cupons(id) on delete set null;
alter table public.agendamentos
  add column if not exists desconto numeric(10,2) not null default 0;

-- ---------------------------------------------------------------------------
-- 4) A conta — uma função só, para a prévia da tela e para a gravação
--
-- Devolve jsonb: { cupom_id, codigo, desconto, base, motivo, rotulo }.
-- `motivo` não nulo = não vale, e ele já vem escrito para a cliente ler.
--
-- `p_travar`: dentro do `agendar()` o cupom é travado (`for update`) antes
-- de contar os usos — duas clientes usando o último cupom no mesmo segundo
-- não podem passar as duas.
--
-- ⚠ Cupom desligado e cupom que não existe dão a MESMA resposta: senão a tela
-- diria a quem chuta códigos quais existem.
-- ---------------------------------------------------------------------------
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
-- Volátil, e não `stable`: com `p_travar` ela trava a linha (`for update`), e o
-- Postgres não deixa função `stable` fazer isso.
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
  -- Cupom é do Básico para cima (22_cotas): no Grátis, nem os antigos valem.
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

  -- Os usos que contam: produto sempre; agendamento enquanto ele valer.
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

  -- A base: o que o cupom alcança.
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
  -- Vírgula escrita à mão: o `to_char` com D depende do idioma do banco.
  v_rotulo := case when c.tipo = 'pct'
                then replace(trim(trailing '.' from trim(trailing '0' from c.valor::text)), '.', ',') || '%'
                else 'R$ ' || replace(to_char(c.valor, 'FM999999990.00'), '.', ',') end;

  return jsonb_build_object('cupom_id', c.id, 'codigo', c.codigo, 'desconto', v_desc,
                            'base', v_base, 'rotulo', v_rotulo, 'motivo', null);
end $$;

-- ---------------------------------------------------------------------------
-- 5) A prévia, para a tela do link
--
-- O que a cliente vê ANTES de confirmar. Não grava nada; o `agendar()` refaz
-- a conta na hora de marcar. Não devolve o id do cupom: a tela não precisa.
--
-- ⚠ SEM TELEFONE DIGITADO. "1 por cliente" aqui só olha a conta de quem está
-- logado (a ficha dela neste restaurante). Aceitar um telefone qualquer faria desta
-- função, aberta a qualquer um, um jeito de perguntar "o número tal já usou
-- o cupom tal?". Quem não entrou na conta vê a recusa na hora de marcar —
-- o `agendar()` confere pelo WhatsApp que ela mesma informou.
-- ---------------------------------------------------------------------------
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
  -- Na loja, só com a cliente dentro da conta (6).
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

-- ---------------------------------------------------------------------------
-- 6) O cupom no pedido da loja — SÓ COM A CLIENTE DENTRO DA CONTA
--
-- O pedido vai pelo WhatsApp, e o restaurante fecha preço e pagamento na conversa.
-- Ainda assim o uso é REGISTRADO aqui, na hora de enviar: é ele que conta
-- para o limite total.
--
-- ⚠ POR QUE A CONTA. Aberta a qualquer um, esta função gastava o cupom sem
-- pedido nenhum: chamada em repetição por fora do link, ela registrava um uso
-- por chamada até o limite, e o cupom do restaurante morria antes de a primeira
-- cliente de verdade chegar (achado pelo caça-bug; decisão do dono do
-- produto: cupom na loja só com login). Com a conta:
--   · o mesmo pedido mandado de novo no MESMO DIA (ela corrigiu o carrinho)
--     não gasta outro uso — chamar em repetição não esgota nada;
--   · "1 por cliente" compara pela conta, mesmo para quem não tem ficha;
--   · cada uso tem dono (`perfil_id`), e o restaurante vê de quem foi.
-- ---------------------------------------------------------------------------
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
  -- Código que não existe: quem responde é a conta de sempre (cupom_calcular).
  if not found then return null; end if;
  if p_travar then
    perform 1 from public.cupons x where x.id = c.id for update;
  end if;

  -- O pedido de hoje, mandado de novo: o uso já está registrado.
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

  -- 1 por cliente, pela conta (na loja ou num agendamento que ainda vale).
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

-- ---------------------------------------------------------------------------
-- 6b) O restaurante tem cupom valendo? — para o link decidir se mostra o campo
--
-- Sem isto, "Tem um cupom?" apareceria em todo restaurante, inclusive no que nunca
-- criou um, e a cliente ficaria procurando um código que não existe. Responde
-- só sim ou não, por lugar; nenhum código sai daqui.
-- ---------------------------------------------------------------------------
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
     -- No Grátis o campo de cupom nem aparece no link (22_cotas).
     and coalesce(public.recurso_bool(p_salao, 'cupons'), false)
$$;

-- ---------------------------------------------------------------------------
-- 6c) Remarcar pelo link, levando o cupom junto
--
-- Remarcar é marcar o novo e soltar o antigo — nessa ordem, para a cliente
-- não ficar sem nenhum dos dois. Só que, com o antigo ainda de pé, o "1 por
-- cliente" via o cupom já usado, e o horário novo saía pelo preço cheio: quem
-- tinha pago R$ 40 terminava em R$ 50 só por trocar o dia. Achado pelo
-- caça-bug, reproduzido no link e pela API.
--
-- Esta função faz as duas coisas de uma vez, no banco: solta o antigo (com a
-- mesma regra do `cancelar_agendamento()`, das duas horas) e passa o cupom e
-- o uso dele para o novo. É o MESMO uso que muda de horário, não um uso novo
-- — por isso não confere validade nem limite de novo, e o desconto é
-- recalculado para os serviços do horário novo.
--
-- ⚠ O novo precisa ser da mesma ficha, do mesmo restaurante, e recém-marcado; e o
-- antigo precisa estar de pé agora. Sem isso, um horário com cupom
-- desmarcado há meses viraria desconto em qualquer marcação nova.
-- ---------------------------------------------------------------------------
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
        -- O sinal (09, 1e) é sobre o que ela paga: com o desconto, refeito.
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

  /* ⚠ O SINAL PAGO VAI JUNTO (09, 1e). Ela pagou o sinal do horário de
     terça e trocou para quinta: o horário novo nasceu pedindo sinal de novo,
     e ela pagaria duas vezes. O que já foi pago passa para o novo — e, se
     cobre o que ele pede, o novo é confirmado como o antigo seria (no restaurante
     que confirma sozinho, para a cliente que não precisa de confirmação). */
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

-- ---------------------------------------------------------------------------
-- 7) Quantas vezes cada cupom foi usado — para a lista do painel
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 8) Quem enxerga, quem escreve, quem chama
--
-- Os cupons são cadastro do restaurante: a equipe lê, o gestor escreve. A cliente
-- não lê a tabela — alcança só a prévia (`conferir_cupom`) e o pedido da loja
-- (`usar_cupom_no_pedido`), que respondem um código de cada vez.
-- `cupom_calcular`, `cupom_minha_ficha` e `cupom_loja_da_conta` não são de
-- ninguém: só o `agendar()` e as funções acima chamam.
-- ---------------------------------------------------------------------------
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
-- Pelo segredo dos dois horários, como o `cancelar_agendamento()`: quem tem o
-- token é dona do horário.
revoke all on function public.remarcar_agendamento(uuid, uuid) from public;
grant execute on function public.remarcar_agendamento(uuid, uuid) to anon, authenticated;
grant execute on function public.usos_dos_cupons(uuid) to authenticated;

-- ###########################################################################
-- ## 35_acesso.sql
-- ###########################################################################

-- ===========================================================================
-- PediHub — 35: QUEM LÊ O QUÊ (os consertos de acesso do caça-bug)
--
-- As mesmas regras já escritas no 02_rls.sql, repetidas aqui para QUEM
-- ATUALIZA: o 98_modulos.sql não leva o 02, e sem este arquivo um banco
-- atualizado continuaria com as portas abertas que a instalação nova já não
-- tem. `drop ... if exists` e `create` de novo: colar duas vezes dá no mesmo.
--
-- 1) O CATÁLOGO É DA EQUIPE. Era `tem_acesso()`, que inclui o papel
--    "cliente" — e virar cliente de um restaurante é livre (`vinc_virar_cliente`).
--    Qualquer conta criava o vínculo com o id que a vitrine mostra e lia o
--    telefone pessoal e a comissão de cada profissional, a comissão de cada
--    serviço, os serviços desligados e a jornada. A cliente escolhe pela
--    `vitrine()` e pelas vistas públicas, que mostram só o que a página mostra.
--
-- 2) A CLIENTE NÃO ESCREVE NA PRÓPRIA FICHA. A ficha nasce e se completa
--    pelo `agendar()` (security definer). Com o UPDATE aberto ela tirava a
--    marca "precisa de confirmação" e reescrevia a anotação do restaurante; com o
--    INSERT aberto, uma conta criava antes uma ficha com o telefone de outra
--    pessoa e passava a receber as marcações dela.
-- ===========================================================================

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

-- ###########################################################################
-- ## 36_excluir_conta.sql
-- ###########################################################################

-- ===========================================================================
-- 36_excluir_conta.sql — o botão "Excluir conta"
--
-- O pedido: "colocar um botão excluir conta é necessário também" — e, na
-- escolha entre guardar por um tempo ou apagar, "apaga tudo na hora".
--
-- ── O QUE ACONTECE, POR PAPEL ─────────────────────────────────────────────
--   · DONA, e a ÚNICA dona ativa do restaurante: o restaurante inteiro vai junto — agenda,
--     clientes, serviços, equipe, caixa, campanhas, cobranças. Não fica nada
--     para "desfazer", e a tela diz isso antes, com o nome de cada restaurante.
--   · Dona de um restaurante que tem OUTRA dona ativa: o restaurante fica com a outra; sai
--     só o vínculo de quem excluiu.
--   · Equipe (profissional, recepção, gerente): sai o login. O restaurante é de
--     outra pessoa e continua inteiro; o que ela fez lá (quem marcou, quem
--     abriu o caixa) fica sem o nome — as colunas `*_por` são `set null`.
--   · Cliente que entrou pelo link: sai o login. A ficha dela é do RESTAURANTE
--     (nome e telefone que o restaurante cadastrou), e `clientes.perfil_id` é
--     `set null`: a ficha fica, desligada da conta.
--
-- ── ⚠ UM `DELETE FROM SALOES` SOZINHO NÃO BASTA — MEDIDO ──────────────────
-- Tudo do restaurante pendura em `saloes` com `on delete cascade`, mas quatro
-- chaves no caminho são `restrict`. Três delas ligam vizinhos do MESMO nível
-- (agendamentos → clientes e profissionais, comandas → clientes), e essas a
-- cascata resolve sozinha. A quarta não:
--
--     agendamento_servicos.servico_id → servicos   (restrict)
--
-- O item do atendimento mora DOIS níveis abaixo do restaurante (restaurante →
-- agendamento → item), e o serviço, um só. A cascata apaga o serviço antes de
-- descer até o item, e o Postgres recusa: «update or delete on table
-- "servicos" violates foreign key constraint
-- "agendamento_servicos_servico_id_fkey"». Foi exatamente o que o
-- `excluir-conta.test.mjs` mostrou quando esta linha saiu. Então os itens
-- saem primeiro, à mão, e o resto vai na cascata — inclusive a comanda
-- FECHADA, cujo gatilho de "não mexa" não acha mais a comanda quando os
-- itens dela saem.
--
-- ── ⚠ O CARTÃO TEM DE ESTAR DESLIGADO ANTES ──────────────────────────────
-- A renovação automática mora no Mercado Pago. Apagar o restaurante aqui com a
-- assinatura ligada lá deixaria o cartão sendo cobrado todo mês por um restaurante
-- que não existe mais — e sem tela nenhuma para desligar. O painel desliga
-- primeiro (pela borda `cancelar-cartao`, que só limpa o nosso lado depois de
-- o Mercado Pago confirmar); este arquivo RECUSA se ainda estiver ligado.
-- Não confiar só na tela é a regra da casa.
--
-- ── AS FOTOS ─────────────────────────────────────────────────────────────
-- Moram no Storage, e o Supabase não deixa apagar arquivo do Storage por SQL
-- (só pela API dele). Quem apaga a pasta do restaurante é o painel, ANTES de chamar
-- esta função — enquanto ainda é gestor, que é o que a policy `img_apagar`
-- exige. Depois daqui ele já não teria permissão.
-- ===========================================================================

/* O que a exclusão vai fazer, para a tela mostrar ANTES de pedir o EXCLUIR:
   os estabelecimentos em que a pessoa TRABALHA, um por linha, dizendo se o
   restaurante vai junto (`apaga`) e se tem cartão ligado. A regra de "sou a única
   dona" mora aqui, e não na tela, para que o aviso e a exclusão nunca
   discordem.

   ⚠ O VÍNCULO DE CLIENTE NÃO ENTRA. Quem entra pelo link ganha um vínculo
   `cliente` com o restaurante (01_schema), e ele não é "administrar" nada: contado
   aqui, a cliente que quisesse excluir a conta pelo link seria mandada ao
   painel de um restaurante que não é dela. Ele sai junto na exclusão, como todos.

   Agrupado por restaurante: a mesma pessoa pode ser dona E profissional no mesmo
   lugar (a chave do vínculo inclui o papel), e o restaurante apareceria duas vezes. */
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

/* Um restaurante inteiro: os itens dos atendimentos primeiro, e a cascata leva o
   resto (ver o topo). Interna — ninguém de fora chama isto, só a
   `excluir_minha_conta()`, que já conferiu quem é e o que pode. */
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
  /* A palavra é conferida AQUI, e não só na tela: um clique torto, ou uma
     chamada direta à API, não apaga um restaurante inteiro. */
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
  /* O login. `perfis` vai junto (cascade), e tudo o que apontava para o
     perfil em restaurantes de OUTRAS pessoas fica sem o nome (set null). */
  delete from auth.users where id = v_eu;

  return jsonb_build_object('ok', true, 'saloes_apagados', v_feitos);
end $$;
revoke all on function public.excluir_minha_conta(text) from public, anon;
grant execute on function public.excluir_minha_conta(text) to authenticated;
