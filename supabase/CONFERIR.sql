-- ===========================================================================
-- PediHub — meu banco está em dia?
--
-- Cole isto no SQL Editor do Supabase e rode. Ele NÃO MUDA NADA: só olha e
-- responde. Serve para antes de atualizar (para ver o que falta) e depois
-- (para ver se pegou).
--
-- Cada linha devolve um veredito. Só interessa a coluna do meio:
--
--     certo    está como tem que estar
--     FALTA    não existe aí, e o 98_modulos.sql traz
--     ERRADO   existe, mas de um jeito que quebra alguma coisa
--
-- Havendo qualquer FALTA ou ERRADO, o conserto é sempre o mesmo: colar o
-- `supabase/98_modulos.sql` inteiro e rodar este arquivo de novo.
-- ===========================================================================

with conferencia(ordem, item, veredito, detalhe) as (

  -- ⚠ A PRIMEIRA É A QUE DERRUBA A MARCAÇÃO.
  --
  -- A página manda `p_email`, `p_nascimento` e `p_cpf`. Um banco com a versão
  -- antiga não reconhece esses nomes, e o PostgREST responde 404 (PGRST202)
  -- em vez de marcar — a cliente chega ao fim e o botão falha.
  --
  -- Duas versões vivas ao mesmo tempo é igualmente ruim, e mais traiçoeiro:
  -- aí quem escolhe é o PostgREST, e uma página em cache pode marcar pela
  -- antiga, que engole o cadastro sem erro nenhum.
  select 1, 'agendar() — a marcação pelo link',
         case
           when count(*) = 0 then 'FALTA'
           when count(*) > 1 then 'ERRADO'
           -- 11 desde o cupom (34_cupons.sql): a página manda `p_cupom`.
           -- 12 desde `p_acompanhante` (o pacote não cobre quem veio junto).
           -- 13 desde `p_forma_pagamento` (como ela vai pagar).
           when max(pronargs) = 13 then 'certo'
           else 'FALTA'
         end,
         count(*)::text || ' versão(ões), argumentos: '
           || coalesce(string_agg(pronargs::text, ' e ' order by pronargs), '—')
           || '  (o certo é 1 versão, com 13)'
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'agendar'

  union all
  -- O cadastro que a cliente preenche antes de confirmar.
  select 2, 'ficha da cliente — e-mail, aniversário e CPF',
         case when count(*) = 3 then 'certo' else 'FALTA' end,
         'colunas presentes: '
           || coalesce(string_agg(column_name, ', ' order by column_name), 'nenhuma')
           || '  (o certo é cpf, email, nascimento)'
    from information_schema.columns
   where table_schema = 'public' and table_name = 'clientes'
     and column_name in ('cpf', 'email', 'nascimento')

  union all
  select 3, 'pacotes — a aba e o R$ 0,00 no link',
         case when to_regclass('public.pacotes') is null then 'FALTA' else 'certo' end,
         coalesce(to_regclass('public.pacotes')::text, 'tabela não existe')

  union all
  select 4, 'pacote só em certos dias da semana',
         case when exists (select 1 from information_schema.columns
                            where table_schema='public' and table_name='pacotes'
                              and column_name='so_nos_dias')
              then 'certo' else 'FALTA' end, ''

  union all
  select 5, 'comanda e caixa opcionais',
         case when to_regprocedure('public.usa_comanda(uuid)') is null
              then 'FALTA' else 'certo' end, ''

  union all
  -- Sem o gatilho, desligar a comanda no painel faz o mês do restaurante ir a
  -- zero: o atendimento concluído deixa de virar dinheiro em lugar nenhum.
  -- E existir não basta: a versão antiga do gatilho cobrava a sessão de
  -- pacote pelo preço cheio e esquecia o desconto do cupom.
  select 6, 'atendimento concluído vira dinheiro sem comanda',
         case when not exists (select 1 from pg_trigger
                                where tgname = 'tg_agend_sem_comanda' and not tgisinternal)
                then 'FALTA'
              when pg_get_functiondef('public.tg_agendamento_sem_comanda()'::regprocedure)
                     not like '%pacote_cliente_id%'
                or pg_get_functiondef('public.tg_agendamento_sem_comanda()'::regprocedure)
                     not like '%new.desconto%'
                then 'ANTIGO'
              else 'certo' end,
         case when exists (select 1 from pg_trigger
                            where tgname = 'tg_agend_sem_comanda' and not tgisinternal)
               and (pg_get_functiondef('public.tg_agendamento_sem_comanda()'::regprocedure)
                      not like '%pacote_cliente_id%'
                 or pg_get_functiondef('public.tg_agendamento_sem_comanda()'::regprocedure)
                      not like '%new.desconto%')
              then 'cole o 00_tudo.sql de novo: a comanda automática ainda cobra a '
                || 'sessão de pacote e ignora o cupom (28_sem_comanda.sql)'
              else '' end

  union all
  select 7, 'confirmação manual ou automática',
         case when to_regprocedure('public.confirma_automatico(uuid)') is null
              then 'FALTA' else 'certo' end, ''

  union all
  -- O segredo que a cliente guarda ao marcar. É com ele que ela vê, cancela
  -- e remarca — sem senha e sem código.
  select 8, 'o segredo de gerenciar o horário',
         case when exists (select 1 from information_schema.columns
                            where table_schema='public' and table_name='agendamentos'
                              and column_name='gerenciar_token')
              then 'certo' else 'FALTA' end, ''

  union all
  /* ⚠ ESTE FALHA CALADO, e é por isso que ele está aqui.

     Os destaques da capa não precisaram de tabela nova: eles moram no `cfg`,
     que já existe. Quer dizer que o painel GRAVA a escolha mesmo num banco
     desatualizado — a estrela acende, o dono vê que funcionou — e a
     `vitrine()` velha simplesmente não devolve a chave. A capa da cliente
     continua se virando sozinha, que é o comportamento antigo e não parece
     defeito nenhum.

     Do lado de cá não há erro para ler. Só perguntando à função dá para
     saber, e é o que esta linha faz. */
  select 9, 'os destaques da capa — o que o dono põe na frente',
         case when to_regprocedure('public.vitrine(text)') is null then 'FALTA'
              when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                   like '%''destaques''%' then 'certo'
              else 'FALTA' end,
         case when to_regprocedure('public.vitrine(text)') is null
              then 'a função vitrine() não existe'
              when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                   like '%''destaques''%' then ''
              else 'a vitrine() é de antes: o painel grava a escolha e a '
                || 'página da cliente nunca fica sabendo' end

  union all
  -- Os números do dashboard. Sem esta função a aba abre e explica o que
  -- fazer, em vez de dar erro em inglês — mas não desenha nada.
  select 10, 'os números do dashboard',
         case when to_regprocedure('public.painel_grafico(uuid)') is null
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.painel_grafico(uuid)') is null
              then 'o dashboard vai abrir vazio, pedindo esta atualização'
              else '' end

  union all
  /* A identidade visual do estabelecimento, pelo mesmo caminho silencioso do
     item 9: a `vitrine()` de antes não conhece as chaves novas, o painel
     grava a escolha do dono e a página da cliente nunca fica sabendo.

     ⚠ Aqui ela some sem parecer defeito nenhum, que é o pior caso: a página
     continua bonita, com as cores calculadas de sempre. O dono vai jurar que
     escolheu e que não pegou — e está certo. */
  select 11, 'as cores e o modo que o dono escolhe para o link',
         case when to_regprocedure('public.vitrine(text)') is null then 'FALTA'
              when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                   like '%''logoForma''%' then 'certo'
              else 'FALTA' end,
         case when to_regprocedure('public.vitrine(text)') is null
              then 'a função vitrine() não existe'
              when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                   like '%''logoForma''%' then ''
              else 'a vitrine() é de antes: a tela de Aparência salva, e a '
                || 'página da cliente continua com o visual calculado' end

  union all
  /* Os dias da semana por serviço. Três peças têm que estar de pé, e por isso
     esta linha olha as três: a COLUNA (senão o painel nem grava), a FUNÇÃO que
     escreve a recusa, e a `porque_nao_agenda()` chamando a função — que é o
     que faz a recusa valer para o `horarios_livres()` e para o `agendar()`.

     ⚠ A terceira é a que falha calado. Com a coluna e a função no lugar mas a
     `porque_nao_agenda()` de antes, o dono marca "escova só de quinta a
     sábado", a tela grava, e o link continua oferecendo segunda-feira. Sem
     erro nenhum: só uma regra que não é perguntada a ninguém. */
  select 12, 'o serviço que só é feito em certos dias',
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema='public' and table_name='servicos'
                               and column_name='dias') then 'FALTA'
           when to_regprocedure('public.servico_fora_do_dia(uuid[], date)') is null
             then 'FALTA'
           when pg_get_functiondef(to_regprocedure(
                  'public.porque_nao_agenda(uuid, date, uuid[])'))
                like '%servico_fora_do_dia%' then 'certo'
           else 'FALTA' end,
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema='public' and table_name='servicos'
                               and column_name='dias')
             then 'falta a coluna servicos.dias — o painel não tem onde gravar'
           when to_regprocedure('public.servico_fora_do_dia(uuid[], date)') is null
             then 'falta a função que escreve a recusa'
           when pg_get_functiondef(to_regprocedure(
                  'public.porque_nao_agenda(uuid, date, uuid[])'))
                like '%servico_fora_do_dia%' then ''
           else 'a porque_nao_agenda() é de antes: o dono marca os dias, a tela '
             || 'grava, e o link continua oferecendo os outros' end
  union all
  /* Os dois módulos da casa. A pergunta é UMA: a `vitrine()` de hoje sabe
     responder "esta casa trabalha com serviços?" e "vende produtos?".

     ⚠ E A CONFERÊNCIA OLHA A PENEIRA, não só o nome da chave. Com
     `(cfg->>'loja')::boolean` as duas chaves aparecem no texto da função e
     tudo parece no lugar — até o dia em que um caractere estranho entra no
     `cfg` e a `vitrine()` LEVANTA. Aí não é a loja que some: é a página
     inteira da cliente, com o link que o restaurante mandou no WhatsApp.

     Por isso o teste é o `lower(btrim(`: é a assinatura da peneira de letra,
     a mesma do `usa_comanda()`. */
  select 13, 'os dois módulos: serviços e loja',
         case
           when to_regprocedure('public.vitrine(text)') is null then 'FALTA'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%usaServicos%' then 'FALTA'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                like '%(s.cfg->>''loja'')::boolean%' then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.vitrine(text)') is null
             then 'a vitrine() nem existe — rode o 00_tudo.sql'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%usaServicos%'
             then 'a vitrine() é de antes dos módulos: o painel liga e desliga, '
               || 'e a página da cliente não fica sabendo'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                like '%(s.cfg->>''loja'')::boolean%'
             then 'a peneira ainda é ::boolean: um caractere estranho no cfg '
               || 'derruba a página inteira da cliente'
           else '' end
  union all
  /* O preço avançado. Cinco peças, e as duas últimas falham caladas: sem o
     GATILHO, a regra vale só para quem marca pelo link, e a recepção continua
     cobrando o preço do catálogo. Foi medido antes de existir: R$ 40 de
     diferença no mesmo atendimento, decidido por quem clicou.

     E sem tirar o DEFAULT 0 da coluna o gatilho não roda para a linha
     lançada sem preço — ela nasce zerada, e zero não é nulo. Sem o gatilho E
     com o default, é pior: o link grava nulo de propósito numa coluna que não
     aceita nulo, e a marcação é recusada. O 99_remendo.sql saiu assim uma
     vez, e só uma linha lançada de verdade mostrou. */
  select 14, 'preço por dia, horário e vigência',
         case
           when to_regclass('public.precos_regras') is null then 'FALTA'
           when to_regprocedure(
                  'public.preco_do_servico(uuid, uuid, timestamp with time zone)')
                is null then 'FALTA'
           when to_regprocedure(
                  'public.preco_dos_servicos(uuid, uuid[], timestamp with time zone)')
                is null then 'FALTA'
           when not exists (select 1 from pg_trigger
                             where tgname = 'tg_preco_agend_servico'
                               and not tgisinternal) then 'FALTA'
           when (select column_default from information_schema.columns
                  where table_schema = 'public'
                    and table_name = 'agendamento_servicos'
                    and column_name = 'preco') is not null then 'FALTA'
           else 'certo' end,
         case
           when to_regclass('public.precos_regras') is null
             then 'falta a tabela — o painel não tem onde gravar as regras'
           when to_regprocedure(
                  'public.preco_do_servico(uuid, uuid, timestamp with time zone)')
                is null
             then 'falta a escada: o preço volta a ser uma coluna por leitor'
           when to_regprocedure(
                  'public.preco_dos_servicos(uuid, uuid[], timestamp with time zone)')
                is null
             then 'falta a conta com horário: marcar pelo link dá erro'
           when not exists (select 1 from pg_trigger
                             where tgname = 'tg_preco_agend_servico'
                               and not tgisinternal)
             then 'falta o gatilho: a regra vale para o link e a recepção '
               || 'continua cobrando o catálogo'
           when (select column_default from information_schema.columns
                  where table_schema = 'public'
                    and table_name = 'agendamento_servicos'
                    and column_name = 'preco') is not null
             then 'a coluna do preço ainda nasce com zero: a linha lançada '
               || 'sem preço fica R$ 0,00 em vez do preço da regra'
           else '' end
  union all
  /* Os horários de funcionamento, os pagamentos e a apresentação. Sem as
     chaves na vitrine(), o painel grava a semana e a página da cliente nunca
     fica sabendo: nenhum erro, só o cartão ABERTO/FECHADO que não aparece. */
  select 15, 'horários, pagamentos e informações na página',
         case
           when to_regprocedure('public.vitrine(text)') is null then 'FALTA'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%funcionamento%' then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.vitrine(text)') is null
             then 'a vitrine() nem existe — rode o 00_tudo.sql'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%funcionamento%'
             then 'a vitrine() é de antes dos horários: o painel grava e a '
               || 'página da cliente não mostra'
           else '' end
  union all
  /* A divisão da foto de capa (reta ou arredondada). Sem a chave na
     vitrine(), o dono escolhe "Reta", a prévia mostra reta e o link continua
     com o arco — a prévia prometendo o que a página não faz. */
  select 16, 'divisão da foto de capa na página',
         case
           when to_regprocedure('public.vitrine(text)') is null then 'FALTA'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%capaForma%' then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.vitrine(text)') is null
             then 'a vitrine() nem existe — rode o 00_tudo.sql'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%capaForma%'
             then 'a vitrine() é de antes da divisão da foto: "Reta" aparece '
               || 'na prévia e não no link'
           else '' end
  union all
  /* O estilo dos atalhos (sem moldura / com assombreamento). Sem a chave, a
     prévia muda e o link continua com o cartão com borda. */
  select 17, 'estilo dos atalhos na página',
         case
           when to_regprocedure('public.vitrine(text)') is null then 'FALTA'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%''atalhos''%' then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.vitrine(text)') is null
             then 'a vitrine() nem existe — rode o 00_tudo.sql'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%''atalhos''%'
             then 'a vitrine() é de antes do estilo dos atalhos: a prévia '
               || 'muda e o link não'
           else '' end
  union all
  /* O botão "Ver produtos" igual ao Agendar horário. Sem a chave, a prévia
     mostra o botão cheio e o link continua com o discreto. */
  select 18, 'botão Ver produtos na página',
         case
           when to_regprocedure('public.vitrine(text)') is null then 'FALTA'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%botaoProdutos%' then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.vitrine(text)') is null
             then 'a vitrine() nem existe — rode o 00_tudo.sql'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%botaoProdutos%'
             then 'a vitrine() é de antes do botão Ver produtos: a prévia '
               || 'muda e o link não'
           else '' end
  union all
  /* Pular o "Com quem?" com uma pessoa só. Sem a chave, o dono escolhe
     "Ir direto para os horários" no painel e o link continua mostrando. */
  select 19, 'pular o "Com quem?" com uma pessoa só',
         case
           when to_regprocedure('public.vitrine(text)') is null then 'FALTA'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%pularComQuem%' then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.vitrine(text)') is null
             then 'a vitrine() nem existe — rode o 00_tudo.sql'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%pularComQuem%'
             then 'a vitrine() é de antes desta escolha: o painel grava e o '
               || 'link continua mostrando o "Com quem?"'
           else '' end
  union all
  /* A abertura com o logo. Sem a chave, a prévia do painel toca a abertura
     e o link continua abrindo direto na página. */
  select 20, 'abertura com o logo',
         case
           when to_regprocedure('public.vitrine(text)') is null then 'FALTA'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%''intro''%' then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.vitrine(text)') is null
             then 'a vitrine() nem existe — rode o 00_tudo.sql'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%''intro''%'
             then 'a vitrine() é de antes da abertura: a prévia mostra e o '
               || 'link não'
           else '' end
  union all
  /* A categoria dos produtos: a coluna, e a vitrine devolvendo. Sem as duas,
     o painel guarda a categoria e a loja do link não mostra o filtro. */
  select 21, 'categoria dos produtos',
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'produtos'
                               and column_name = 'categoria') then 'FALTA'
           when to_regprocedure('public.vitrine(text)') is null then 'FALTA'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%pr.categoria%' then 'FALTA'
           else 'certo' end,
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'produtos'
                               and column_name = 'categoria')
             then 'falta a coluna produtos.categoria — rode o 00_tudo.sql'
           when to_regprocedure('public.vitrine(text)') is null
             then 'a vitrine() nem existe — rode o 00_tudo.sql'
           when pg_get_functiondef(to_regprocedure('public.vitrine(text)'))
                not like '%pr.categoria%'
             then 'a vitrine() é de antes da categoria: o painel guarda e a '
               || 'loja do link não filtra'
           else '' end
  union all
  /* A conta da cliente no link: ligar a ficha do balcão à conta (e o pacote
     junto) e "Meus horários" em qualquer aparelho. */
  select 22, 'conta da cliente no link',
         case
           when to_regprocedure('public.ligar_minha_ficha(uuid)') is null
             or to_regprocedure('public.meus_agendamentos_da_conta()') is null
             then 'FALTA'
           when has_function_privilege('anon', 'public.ligar_minha_ficha(uuid)', 'execute')
             or has_function_privilege('anon', 'public.meus_agendamentos_da_conta()', 'execute')
             then 'ABERTA'
           else 'certo' end,
         case
           when to_regprocedure('public.ligar_minha_ficha(uuid)') is null
             or to_regprocedure('public.meus_agendamentos_da_conta()') is null
             then 'falta o 09_cliente.sql novo: a cliente entra, mas o pacote '
               || 'e os horários dela não aparecem'
           when has_function_privilege('anon', 'public.ligar_minha_ficha(uuid)', 'execute')
             or has_function_privilege('anon', 'public.meus_agendamentos_da_conta()', 'execute')
             then 'quem não entrou consegue chamar as funções da conta — rode o '
               || '09_cliente.sql de novo'
           else '' end
  union all
  /* A cliente que precisa de confirmação: a marca na ficha, e o agendar()
     que respeita ela. A função não pode estar aberta: diria a qualquer um,
     pelo telefone, quem está marcada no restaurante. */
  select 23, 'cliente que precisa de confirmação',
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'clientes'
                               and column_name = 'exige_confirmacao')
             or to_regprocedure('public.cliente_exige_confirmacao(uuid,uuid,text)') is null
             or coalesce(position('cliente_exige_confirmacao' in pg_get_functiondef(
                  to_regprocedure('public.agendar(uuid,timestamptz,uuid[],text,text,text,text,text,date,text,text,boolean,text)'))), 0) = 0
             then 'FALTA'
           when has_function_privilege('anon', 'public.cliente_exige_confirmacao(uuid,uuid,text)', 'execute')
             or has_function_privilege('authenticated', 'public.cliente_exige_confirmacao(uuid,uuid,text)', 'execute')
             then 'ABERTA'
           else 'certo' end,
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'clientes'
                               and column_name = 'exige_confirmacao')
             or to_regprocedure('public.cliente_exige_confirmacao(uuid,uuid,text)') is null
             or coalesce(position('cliente_exige_confirmacao' in pg_get_functiondef(
                  to_regprocedure('public.agendar(uuid,timestamptz,uuid[],text,text,text,text,text,date,text,text,boolean,text)'))), 0) = 0
             then 'falta o 09_cliente.sql novo: a marca "precisa de confirmação" '
               || 'na ficha não segura o horário da cliente'
           when has_function_privilege('anon', 'public.cliente_exige_confirmacao(uuid,uuid,text)', 'execute')
             or has_function_privilege('authenticated', 'public.cliente_exige_confirmacao(uuid,uuid,text)', 'execute')
             then 'qualquer um consegue perguntar quem está marcado — rode o '
               || '09_cliente.sql de novo'
           else '' end
  union all
  /* Os cupons: as tabelas, o desconto no agendamento, a prévia do link e o
     agendar() que aplica o cupom. A conta em si (`cupom_calcular`) e a ficha
     de quem está logado (`cupom_minha_ficha`) não podem estar abertas: só o
     banco chama. */
  select 24, 'cupons de desconto',
         case
           when to_regclass('public.cupons') is null or to_regclass('public.cupom_usos') is null
             or not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'agendamentos'
                               and column_name = 'desconto')
             or to_regprocedure('public.conferir_cupom(uuid,text,text,uuid[],uuid,timestamptz,jsonb)') is null
             or to_regprocedure('public.usar_cupom_no_pedido(uuid,text,jsonb)') is null
             or to_regprocedure('public.salao_tem_cupom(uuid)') is null
             or to_regprocedure('public.agendar(uuid,timestamptz,uuid[],text,text,text,text,text,date,text,text,boolean,text)') is null
             then 'FALTA'
           when has_function_privilege('anon', 'public.cupom_calcular(uuid,text,text,uuid[],uuid,timestamptz,jsonb,text,uuid,boolean)', 'execute')
             or has_function_privilege('authenticated', 'public.cupom_calcular(uuid,text,text,uuid[],uuid,timestamptz,jsonb,text,uuid,boolean)', 'execute')
             or has_function_privilege('anon', 'public.cupom_minha_ficha(uuid)', 'execute')
             then 'ABERTA'
           else 'certo' end,
         case
           when to_regclass('public.cupons') is null or to_regclass('public.cupom_usos') is null
             or not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'agendamentos'
                               and column_name = 'desconto')
             or to_regprocedure('public.conferir_cupom(uuid,text,text,uuid[],uuid,timestamptz,jsonb)') is null
             or to_regprocedure('public.usar_cupom_no_pedido(uuid,text,jsonb)') is null
             or to_regprocedure('public.salao_tem_cupom(uuid)') is null
             or to_regprocedure('public.agendar(uuid,timestamptz,uuid[],text,text,text,text,text,date,text,text,boolean,text)') is null
             then 'falta o 34_cupons.sql (e o 09_cliente.sql novo): o cupom não '
               || 'aparece no link nem desconta'
           when has_function_privilege('anon', 'public.cupom_calcular(uuid,text,text,uuid[],uuid,timestamptz,jsonb,text,uuid,boolean)', 'execute')
             or has_function_privilege('authenticated', 'public.cupom_calcular(uuid,text,text,uuid[],uuid,timestamptz,jsonb,text,uuid,boolean)', 'execute')
             or has_function_privilege('anon', 'public.cupom_minha_ficha(uuid)', 'execute')
             then 'a conta do cupom está aberta — rode o 34_cupons.sql de novo'
           else '' end
  union all
  /* O que o caça-bug achou e foi consertado no banco. Cada linha aqui é um
     defeito reproduzido — se alguma voltar, é porque um arquivo antigo foi
     colado por cima. */
  select 25, 'consertos do caça-bug',
         case
           when to_regclass('public.estornos') is null
             or not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'estornos'
                               and column_name = 'caixa_id')
             or to_regprocedure('public.remarcar_agendamento(uuid,uuid)') is null
             then 'FALTA'
           when exists (select 1 from pg_policies
                         where schemaname = 'public'
                           and tablename in ('profissionais','servicos','servicos_profissionais','jornadas')
                           and cmd = 'SELECT' and qual like '%tem_acesso%')
             or exists (select 1 from pg_policies
                         where schemaname = 'public' and tablename = 'clientes'
                           and policyname in ('cli_eu_editar','cli_eu_criar'))
             then 'ABERTA'
           when pg_get_functiondef('public.ficha_do_cliente(uuid,text,text)'::regprocedure)
                  not like '%''55'' ||%'
             or not exists (select 1 from pg_trigger
                             where tgname = 'tg_preco_agend_servico'
                               and pg_get_triggerdef(oid) like '%UPDATE OF preco%')
             then 'ANTIGO'
           else 'certo' end,
         case
           when to_regclass('public.estornos') is null
             or not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'estornos'
                               and column_name = 'caixa_id')
             or to_regprocedure('public.remarcar_agendamento(uuid,uuid)') is null
             then 'cole o 00_tudo.sql de novo (17_caixa e 34_cupons)'
           when exists (select 1 from pg_policies
                         where schemaname = 'public'
                           and tablename in ('profissionais','servicos','servicos_profissionais','jornadas')
                           and cmd = 'SELECT' and qual like '%tem_acesso%')
             or exists (select 1 from pg_policies
                         where schemaname = 'public' and tablename = 'clientes'
                           and policyname in ('cli_eu_editar','cli_eu_criar'))
             then 'telefone e comissão da equipe, ou a ficha da cliente, ainda '
               || 'abertos — cole o 00_tudo.sql de novo (02_rls)'
           when pg_get_functiondef('public.ficha_do_cliente(uuid,text,text)'::regprocedure)
                  not like '%''55'' ||%'
             or not exists (select 1 from pg_trigger
                             where tgname = 'tg_preco_agend_servico'
                               and pg_get_triggerdef(oid) like '%UPDATE OF preco%')
             then 'cole o 00_tudo.sql de novo (05_agenda e 33_preco_regras)'
           else '' end
  union all
  /* As duas decisões do dono do produto depois do caça-bug:
     · cupom na loja só com a cliente dentro da conta — sem isso, o pedido
       gastava o cupom em repetição, sem compra nenhuma;
     · no "eu e mais alguém", o pacote cobre só o horário dela. */
  select 26, 'cupom da loja com conta; pacote só de quem comprou',
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'cupom_usos'
                               and column_name = 'perfil_id')
             or to_regprocedure('public.cupom_loja_da_conta(uuid,text,boolean)') is null
             or to_regprocedure('public.agendar(uuid,timestamptz,uuid[],text,text,text,text,text,date,text,text,boolean,text)') is null
             then 'FALTA'
           when has_function_privilege('anon', 'public.cupom_loja_da_conta(uuid,text,boolean)', 'execute')
             or has_function_privilege('authenticated', 'public.cupom_loja_da_conta(uuid,text,boolean)', 'execute')
             or pg_get_functiondef('public.usar_cupom_no_pedido(uuid,text,jsonb)'::regprocedure)
                  not like '%cupom_loja_da_conta%'
             then 'ABERTA'
           when pg_get_functiondef(to_regprocedure('public.agendar(uuid,timestamptz,uuid[],text,text,text,text,text,date,text,text,boolean,text)'))
                  not like '%p_acompanhante, false%'
             then 'ANTIGO'
           else 'certo' end,
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'cupom_usos'
                               and column_name = 'perfil_id')
             or to_regprocedure('public.cupom_loja_da_conta(uuid,text,boolean)') is null
             or to_regprocedure('public.agendar(uuid,timestamptz,uuid[],text,text,text,text,text,date,text,text,boolean,text)') is null
             then 'cole o 00_tudo.sql de novo (34_cupons e 09_cliente)'
           when has_function_privilege('anon', 'public.cupom_loja_da_conta(uuid,text,boolean)', 'execute')
             or has_function_privilege('authenticated', 'public.cupom_loja_da_conta(uuid,text,boolean)', 'execute')
             or pg_get_functiondef('public.usar_cupom_no_pedido(uuid,text,jsonb)'::regprocedure)
                  not like '%cupom_loja_da_conta%'
             then 'o cupom da loja ainda vale sem conta — cole o 00_tudo.sql de novo'
           when pg_get_functiondef(to_regprocedure('public.agendar(uuid,timestamptz,uuid[],text,text,text,text,text,date,text,text,boolean,text)'))
                  not like '%p_acompanhante, false%'
             then 'o pacote ainda cobre a acompanhante — cole o 00_tudo.sql de novo'
           else '' end
  union all
  /* Como a cliente vai pagar: a coluna no agendamento, a trava das quatro
     formas, e o agendar() que grava o que ela escolheu no link. */
  select 27, 'forma de pagamento na marcação',
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'agendamentos'
                               and column_name = 'forma_pagamento')
             or not exists (select 1 from pg_constraint where conname = 'agend_forma_pagamento')
             or to_regprocedure('public.agendar(uuid,timestamptz,uuid[],text,text,text,text,text,date,text,text,boolean,text)') is null
             then 'FALTA'
           else 'certo' end,
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'agendamentos'
                               and column_name = 'forma_pagamento')
             or not exists (select 1 from pg_constraint where conname = 'agend_forma_pagamento')
             or to_regprocedure('public.agendar(uuid,timestamptz,uuid[],text,text,text,text,text,date,text,text,boolean,text)') is null
             then 'cole o 00_tudo.sql de novo (09_cliente): a forma de pagamento '
               || 'que a cliente escolhe não é gravada'
           else '' end
  union all
  /* O número do WhatsApp é do PediHub, um só para todos os restaurantes. A
     confirmação e o lembrete têm de levar o nome da casa — e o modelo
     cadastrado na Meta espera SEIS variáveis. Com cinco, a Meta recusa cada
     mensagem com o erro 132000.

     E os nomes têm de ser os que a Meta aprovou: o aviso ao profissional é
     'pedihub_aviso_profissional' (o de utilidade; o 'pedihub_novo1' virou
     marketing e não chegava), e o resumo do dia é 'pedihub_agenda_hoje' (o curto,
     com botão). Nome que não existe lá volta 132001. */
  /* Com "mensagens com valor" ligado no admin, o aviso e o lembrete do
     restaurante vão pelos modelos `_pagamento` (item 40): o sufixo é tirado antes
     de comparar, senão estas duas linhas acusavam FALTA num banco certo. */
  select 28, 'mensagens do WhatsApp: restaurante no texto e os modelos certos',
         case
           when to_regprocedure('public.variaveis_agendamento(uuid,text)') is null
             or pg_get_functiondef(to_regprocedure('public.variaveis_agendamento(uuid,text)'))
                  not like '%''casa''%'
             or to_regprocedure('public.variaveis_resumo(uuid,uuid,date,text,text)') is null
             or to_regprocedure('public.modelo_de(text)') is null
             or regexp_replace(public.modelo_de('novo'), '_pagamento$', '')
                  is distinct from 'pedihub_aviso_profissional'
             or public.modelo_de('resumo') is distinct from 'pedihub_agenda_hoje'
             then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.variaveis_agendamento(uuid,text)') is null
             or pg_get_functiondef(to_regprocedure('public.variaveis_agendamento(uuid,text)'))
                  not like '%''casa''%'
             or to_regprocedure('public.variaveis_resumo(uuid,uuid,date,text,text)') is null
             or to_regprocedure('public.modelo_de(text)') is null
             or regexp_replace(public.modelo_de('novo'), '_pagamento$', '')
                  is distinct from 'pedihub_aviso_profissional'
             or public.modelo_de('resumo') is distinct from 'pedihub_agenda_hoje'
             then 'cole o 00_tudo.sql de novo (21_notificacoes): as mensagens saem '
               || 'sem o nome do restaurante ou com nome de modelo que a Meta não tem'
           else '' end
  union all
  /* O lembrete para o restaurante: a vontade de cada pessoa, o tipo novo na fila,
     o modelo, e a varredura de carona no agendador (sem ela, ligar o lembrete
     não valeria para o que já estava marcado). */
  select 29, 'lembrete para o restaurante (quem atende / dono)',
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'profissionais'
                               and column_name = 'notif_lembrete')
             or to_regprocedure('public.refazer_lembrete_equipe(uuid)') is null
             or to_regprocedure('public.gerar_lembretes_equipe()') is null
             or not exists (select 1 from pg_constraint
                             where conname = 'notificacoes_tipo_check'
                               and pg_get_constraintdef(oid) like '%lembrete_equipe%')
             or regexp_replace(public.modelo_de('lembrete_equipe'), '_pagamento$', '')
                  is distinct from 'pedihub_lembrete_equipe'
             or pg_get_functiondef(to_regprocedure('public.gerar_resumos(timestamptz)'))
                  not like '%gerar_lembretes_equipe%'
             then 'FALTA'
           else 'certo' end,
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'profissionais'
                               and column_name = 'notif_lembrete')
             or to_regprocedure('public.refazer_lembrete_equipe(uuid)') is null
             or to_regprocedure('public.gerar_lembretes_equipe()') is null
             or not exists (select 1 from pg_constraint
                             where conname = 'notificacoes_tipo_check'
                               and pg_get_constraintdef(oid) like '%lembrete_equipe%')
             or regexp_replace(public.modelo_de('lembrete_equipe'), '_pagamento$', '')
                  is distinct from 'pedihub_lembrete_equipe'
             or pg_get_functiondef(to_regprocedure('public.gerar_resumos(timestamptz)'))
                  not like '%gerar_lembretes_equipe%'
             then 'cole o 00_tudo.sql de novo (21_notificacoes): o lembrete para '
               || 'o restaurante não está instalado'
           else '' end
  union all
  /* A franquia nova (teste 100; no PediHub o Essencial é 0 e o Profissional 1.000), a reserva da cliente no
     worker, e o prazo: mensagem de horário que já começou não sai. */
  select 30, 'franquia de mensagens e reserva da cliente',
         case
           when (select (recursos->>'mensagens_mes')::int from public.planos
                  where codigo = 'trial') is distinct from 100
             or (select (recursos->>'mensagens_mes')::int from public.planos
                  where codigo = 'individual') is distinct from 0   -- PediHub: o Essencial não tem mensagem automática
             or to_regprocedure('public.pode_enviar_tipo(uuid,text)') is null
             or pg_get_functiondef(to_regprocedure('public.notificacao_proxima(integer)'))
                  not like '%pode_enviar_tipo%'
             or pg_get_functiondef(to_regprocedure('public.notificacao_proxima(integer)'))
                  not like '%o horário já passou%'
             or pg_get_functiondef(to_regprocedure('public.uso_do_plano(uuid)'))
                  not like '%tetoSalao%'
             then 'FALTA'
           else 'certo' end,
         case
           when (select (recursos->>'mensagens_mes')::int from public.planos
                  where codigo = 'trial') is distinct from 100
             or (select (recursos->>'mensagens_mes')::int from public.planos
                  where codigo = 'individual') is distinct from 0   -- PediHub: o Essencial não tem mensagem automática
             or to_regprocedure('public.pode_enviar_tipo(uuid,text)') is null
             or pg_get_functiondef(to_regprocedure('public.notificacao_proxima(integer)'))
                  not like '%pode_enviar_tipo%'
             or pg_get_functiondef(to_regprocedure('public.notificacao_proxima(integer)'))
                  not like '%o horário já passou%'
             or pg_get_functiondef(to_regprocedure('public.uso_do_plano(uuid)'))
                  not like '%tetoSalao%'
             then 'cole o 00_tudo.sql de novo (22_cotas e 24_produtos): a franquia '
               || 'nova ou a reserva da cliente não está instalada'
           else '' end
  union all
  /* O preço especial por restaurante (13, 1b) lido pelo Pix, e a campanha presa
     ao plano e à franquia (22, 2c) — a porta dos fundos do limite. */
  select 31, 'preço especial por restaurante e campanha dentro do limite',
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'assinaturas'
                               and column_name = 'precos_especiais')
             or to_regprocedure('public.preco_do_plano(uuid,text)') is null
             or (pg_get_functiondef(to_regprocedure('public.abrir_cobranca(uuid,text,text,uuid)'))
                   not like '%preco_do_plano%'
                 -- Com os adicionais (46), o preço do plano vem pela mensalidade.
                 and pg_get_functiondef(to_regprocedure('public.abrir_cobranca(uuid,text,text,uuid)'))
                   not like '%itens_da_mensalidade%')
             or to_regprocedure('public.campanha_liberada(uuid)') is null
             or pg_get_functiondef(to_regprocedure('public.fila_proxima(integer)'))
                  not like '%campanha_liberada%'
             then 'FALTA'
           else 'certo' end,
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'assinaturas'
                               and column_name = 'precos_especiais')
             or to_regprocedure('public.preco_do_plano(uuid,text)') is null
             or (pg_get_functiondef(to_regprocedure('public.abrir_cobranca(uuid,text,text,uuid)'))
                   not like '%preco_do_plano%'
                 -- Com os adicionais (46), o preço do plano vem pela mensalidade.
                 and pg_get_functiondef(to_regprocedure('public.abrir_cobranca(uuid,text,text,uuid)'))
                   not like '%itens_da_mensalidade%')
             or to_regprocedure('public.campanha_liberada(uuid)') is null
             or pg_get_functiondef(to_regprocedure('public.fila_proxima(integer)'))
                  not like '%campanha_liberada%'
             then 'cole o 00_tudo.sql de novo (13_cobranca, 10_campanhas e 22_cotas)'
           else '' end
  union all
  /* Os planos novos: o Básico (R$ 49,90, sem mensagens) e o Grátis só para
     conhecer — as travas de módulo no banco e o link simples. */
  select 32, 'Básico sem mensagens e Grátis bem limitado',
         case
           when (select preco_mes from public.planos where codigo = 'basico') is null
             or (select (recursos->>'mensagens_mes')::int from public.planos where codigo = 'basico') is distinct from 0
             or (select (recursos->>'caixa')::boolean from public.planos where codigo = 'gratuito') is distinct from false
             or (select (recursos->>'agendamentos_mes')::int from public.planos where codigo = 'gratuito') is distinct from 20
             or to_regprocedure('public.exigir_recurso(uuid,text,text)') is null
             or pg_get_functiondef(to_regprocedure('public.usa_comanda(uuid)')) not like '%caixa%'
             or pg_get_functiondef(to_regprocedure('public.vitrine(text)')) not like '%aparencia%'
             or not exists (select 1 from pg_trigger where tgname = 'tg_caixa_do_plano')
             or to_regprocedure('public.plano_do_salao(uuid)') is null
             or has_function_privilege('anon', 'public.plano_do_salao(uuid)', 'execute')
             then 'FALTA'
           else 'certo' end,
         case
           when (select preco_mes from public.planos where codigo = 'basico') is null
             or (select (recursos->>'mensagens_mes')::int from public.planos where codigo = 'basico') is distinct from 0
             or (select (recursos->>'caixa')::boolean from public.planos where codigo = 'gratuito') is distinct from false
             or (select (recursos->>'agendamentos_mes')::int from public.planos where codigo = 'gratuito') is distinct from 20
             or to_regprocedure('public.exigir_recurso(uuid,text,text)') is null
             or pg_get_functiondef(to_regprocedure('public.usa_comanda(uuid)')) not like '%caixa%'
             or pg_get_functiondef(to_regprocedure('public.vitrine(text)')) not like '%aparencia%'
             or not exists (select 1 from pg_trigger where tgname = 'tg_caixa_do_plano')
             or to_regprocedure('public.plano_do_salao(uuid)') is null
             or has_function_privilege('anon', 'public.plano_do_salao(uuid)', 'execute')
             then 'cole o 00_tudo.sql de novo (planos novos e travas de módulo)'
           else '' end
  union all
  /* O Pix gerado e não pago dá para cancelar (13_cobranca), e o horário
     trocado por outro volta como "remarcado" na lista da cliente (09). */
  select 34, 'Cancelar o Pix em aberto e o horário remarcado',
         case
           when to_regprocedure('public.cancelar_minha_cobranca(uuid)') is null
             or has_function_privilege('anon', 'public.cancelar_minha_cobranca(uuid)', 'execute')
             or pg_get_functiondef(to_regprocedure('public.meus_agendamentos(uuid[])')) not like '%remarcado%'
             then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.cancelar_minha_cobranca(uuid)') is null
             or has_function_privilege('anon', 'public.cancelar_minha_cobranca(uuid)', 'execute')
             or pg_get_functiondef(to_regprocedure('public.meus_agendamentos(uuid[])')) not like '%remarcado%'
             then 'cole o 00_tudo.sql de novo (13_cobranca e 09_cliente)'
           else '' end
  union all
  /* O botão Excluir conta (36_excluir_conta): as duas funções que a tela
     chama, nenhuma aberta a quem não entrou, e a que apaga o restaurante inteiro
     fechada até para quem entrou — só a excluir_minha_conta() a chama. */
  select 35, 'Excluir conta',
         case
           when to_regprocedure('public.excluir_minha_conta(text)') is null
             or to_regprocedure('public.o_que_excluir_apaga()') is null
             or has_function_privilege('anon', 'public.excluir_minha_conta(text)', 'execute')
             or has_function_privilege('authenticated', 'public.apagar_salao_inteiro(uuid)', 'execute')
             then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.excluir_minha_conta(text)') is null
             or to_regprocedure('public.o_que_excluir_apaga()') is null
             or has_function_privilege('anon', 'public.excluir_minha_conta(text)', 'execute')
             or has_function_privilege('authenticated', 'public.apagar_salao_inteiro(uuid)', 'execute')
             then 'cole o 00_tudo.sql de novo (36_excluir_conta)'
           else '' end
  union all
  /* O modo Pedidos (37_pedidos): as tabelas, a porta da página (aberta a quem
     não entrou, porque a cliente não faz login), a do andamento (fechada a
     ela), o tipo Restaurante e as mensagens do pedido na fila. */
  select 36, 'Pedidos do restaurante',
         case
           when to_regclass('public.pedidos') is null
             or to_regclass('public.pedido_itens') is null
             or to_regprocedure('public.fazer_pedido(text,jsonb)') is null
             or not has_function_privilege('anon', 'public.fazer_pedido(text,jsonb)', 'execute')
             or to_regprocedure('public.mudar_status_pedido(uuid,text,text,text)') is null
             or has_function_privilege('anon', 'public.mudar_status_pedido(uuid,text,text,text)', 'execute')
             or public.modelo_de('pedido_confirmado') is distinct from 'pedihub_pedido_confirmado'
             or pg_get_constraintdef((select oid from pg_constraint where conname = 'saloes_tipo_check'
                                       and conrelid = 'public.saloes'::regclass)) not like '%restaurante%'
             or pg_get_constraintdef((select oid from pg_constraint where conname = 'notificacoes_tipo_check'
                                       and conrelid = 'public.notificacoes'::regclass)) not like '%pedido_novo%'
             then 'FALTA'
           else 'certo' end,
         case
           when to_regclass('public.pedidos') is null
             or to_regclass('public.pedido_itens') is null
             or to_regprocedure('public.fazer_pedido(text,jsonb)') is null
             or not has_function_privilege('anon', 'public.fazer_pedido(text,jsonb)', 'execute')
             or to_regprocedure('public.mudar_status_pedido(uuid,text,text,text)') is null
             or has_function_privilege('anon', 'public.mudar_status_pedido(uuid,text,text,text)', 'execute')
             or public.modelo_de('pedido_confirmado') is distinct from 'pedihub_pedido_confirmado'
             or pg_get_constraintdef((select oid from pg_constraint where conname = 'saloes_tipo_check'
                                       and conrelid = 'public.saloes'::regclass)) not like '%restaurante%'
             or pg_get_constraintdef((select oid from pg_constraint where conname = 'notificacoes_tipo_check'
                                       and conrelid = 'public.notificacoes'::regclass)) not like '%pedido_novo%'
             then 'cole o 00_tudo.sql de novo (37_pedidos)'
           else '' end
  union all
  /* As filas não prendem (caça-bug, segunda varredura): mensagem que o
     worker tomou e não devolveu vira "falhou" com o motivo, em vez de ficar
     "enviando" para sempre — e a campanha não fica "processando" eterna. */
  select 37, 'Filas que não prendem (agenda e campanhas)',
         case
           when (select prosrc from pg_proc where oid = to_regprocedure('public.notificacao_proxima(integer)'))
                  not like '%sem_resposta%'
             or (select prosrc from pg_proc where oid = to_regprocedure('public.fila_proxima(integer)'))
                  not like '%sem_resposta%'
             then 'FALTA'
           else 'certo' end,
         case
           when (select prosrc from pg_proc where oid = to_regprocedure('public.notificacao_proxima(integer)'))
                  not like '%sem_resposta%'
             or (select prosrc from pg_proc where oid = to_regprocedure('public.fila_proxima(integer)'))
                  not like '%sem_resposta%'
             then 'cole o 00_tudo.sql de novo (10_campanhas e 22_cotas)'
           else '' end
  union all
  /* O modo suporte: a plataforma abre o painel de um restaurante só olhando, e só
     grava depois de "Liberar edição" — com o que mudou registrado. */
  select 38, 'Modo suporte (só leitura, com "Liberar edição")',
         case
           when to_regprocedure('public.iniciar_suporte(uuid)') is null
             or to_regprocedure('public.contato_do_dono(uuid)') is null
             or to_regclass('public.suporte_alteracoes') is null
             or not exists (select 1 from pg_trigger where tgname = 'zz_suporte'
                              and tgrelid = 'public.servicos'::regclass)
             then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.iniciar_suporte(uuid)') is null
             or to_regprocedure('public.contato_do_dono(uuid)') is null
             or to_regclass('public.suporte_alteracoes') is null
             or not exists (select 1 from pg_trigger where tgname = 'zz_suporte'
                              and tgrelid = 'public.servicos'::regclass)
             then 'cole o 00_tudo.sql de novo (38_suporte)'
           else '' end
  union all
  /* O teste grátis é um por pessoa: excluir a conta e voltar com o mesmo
     WhatsApp ou e-mail não ganha mais 7 dias. */
  select 39, 'Teste grátis uma vez por WhatsApp e e-mail',
         case
           when to_regclass('public.testes_usados') is null
             or not exists (select 1 from pg_trigger where tgname = 'tg_teste_uma_vez'
                              and tgrelid = 'public.assinaturas'::regclass)
             then 'FALTA'
           else 'certo' end,
         case
           when to_regclass('public.testes_usados') is null
             or not exists (select 1 from pg_trigger where tgname = 'tg_teste_uma_vez'
                              and tgrelid = 'public.assinaturas'::regclass)
             then 'cole o 00_tudo.sql de novo (39_teste_unico)'
           else '' end
  union all
  /* A forma de pagamento nas mensagens: os modelos com valor (MODELOS.md), que a
     plataforma liga no admin depois de aprovados na Meta. "certo" aqui quer
     dizer que o banco sabe montá-los — não que estejam ligados. */
  select 40, 'Mensagens com valor e forma de pagamento (pronto para ligar)',
         case
           when to_regprocedure('public.definir_mensagens_com_pagamento(boolean)') is null
             or not exists (select 1 from pg_trigger where tgname = 'tg_notif_pagamento'
                              and tgrelid = 'public.agendamentos'::regclass)
             then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.definir_mensagens_com_pagamento(boolean)') is null
             or not exists (select 1 from pg_trigger where tgname = 'tg_notif_pagamento'
                              and tgrelid = 'public.agendamentos'::regclass)
             then 'cole o 00_tudo.sql de novo (21_notificacoes)'
           when public.mensagens_com_pagamento() then 'ligado'
           else 'desligado — ligue no admin depois de aprovar os 4 modelos com valor' end
  union all
  /* A fila do WhatsApp: espera o serviço chegar antes de mandar a confirmação
     (22_cotas) e passa a cada 15 segundos (LIGAR-WHATSAPP.sql). O despertador
     mora no `cron`, que só existe com o pg_cron ligado: lido por
     `query_to_xml`, esta conferência não quebra num banco sem ele. */
  select 41, 'Fila do WhatsApp: a cada 15 segundos, esperando o serviço',
         case
           when not exists (select 1 from pg_proc where proname = 'notificacao_proxima'
                              and prosrc like '%agendamento_servicos%')
             then 'FALTA'
           when to_regclass('cron.job') is not null
                and coalesce((xpath('/table/row/schedule/text()', query_to_xml(
                      'select schedule from cron.job where jobname = ''pedihub-notificacoes''',
                      false, false, '')))[1]::text, '') <> '15 seconds'
             then 'FALTA'
           else 'certo' end,
         case
           when not exists (select 1 from pg_proc where proname = 'notificacao_proxima'
                              and prosrc like '%agendamento_servicos%')
             then 'cole o 00_tudo.sql de novo (22_cotas)'
           when to_regclass('cron.job') is null then ''
           else (select case
                   when x.s is null then 'o despertador não está ligado — rode o LIGAR-WHATSAPP.sql'
                   when x.s = '15 seconds' then 'despertador a cada 15 segundos'
                   else 'o despertador está em "' || x.s
                        || '" — rode o cron.alter_job do LIGAR-WHATSAPP.sql' end
                   from (select (xpath('/table/row/schedule/text()', query_to_xml(
                           'select schedule from cron.job where jobname = ''pedihub-notificacoes''',
                           false, false, '')))[1]::text as s) x)
           end
  union all
  /* O lembrete da cliente acompanha o tempo escolhido em Notificações: a
     varredura que move os lembretes já na fila quando o ajuste muda. */
  select 42, 'Lembrete da cliente segue o tempo de Notificações',
         case
           when to_regprocedure('public.gerar_lembretes_cliente()') is null
             or not exists (select 1 from pg_proc where proname = 'gerar_resumos'
                              and prosrc like '%gerar_lembretes_cliente%')
             then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.gerar_lembretes_cliente()') is null
             or not exists (select 1 from pg_proc where proname = 'gerar_resumos'
                              and prosrc like '%gerar_lembretes_cliente%')
             then 'cole o 00_tudo.sql de novo (21_notificacoes)'
           else '' end
  union all
  /* O lembrete para o restaurante SAI na hora dele: antes da correção, a varredura
     que roda antes de cada envio o cancelava exatamente na hora de sair
     ("o horário, quem atende ou o ajuste do lembrete mudou"). */
  select 43, 'Lembrete para o restaurante sai na hora dele',
         case
           when not exists (select 1 from pg_proc where proname = 'refazer_lembrete_equipe'
                              and prosrc like '%v_chegou%')
             then 'FALTA'
           else 'certo' end,
         case
           when not exists (select 1 from pg_proc where proname = 'refazer_lembrete_equipe'
                              and prosrc like '%v_chegou%')
             then 'cole o 00_tudo.sql de novo (21_notificacoes)'
           else '' end
  union all
  /* O mês das mensagens conta do dia da assinatura, e não do dia 1º. */
  select 44, 'Mensagens contam do dia da assinatura',
         case
           when to_regprocedure('public.ciclo_mensagens(uuid,date)') is null
             or not exists (select 1 from pg_proc where proname = 'mensagens_no_mes'
                              and prosrc like '%ciclo_mensagens%')
             then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.ciclo_mensagens(uuid,date)') is null
             or not exists (select 1 from pg_proc where proname = 'mensagens_no_mes'
                              and prosrc like '%ciclo_mensagens%')
             then 'cole o 00_tudo.sql de novo (22_cotas)'
           else '' end
  union all
  /* O check-up do sistema: o cartão "Saúde do sistema" do admin e o endereço
     que o UptimeRobot visita (função de borda `saude`). */
  select 45, 'Check-up do sistema (Saúde do sistema no admin)',
         case
           when to_regprocedure('public.saude_plataforma()') is null
             or to_regprocedure('public.saude_publica()') is null
             then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.saude_plataforma()') is null
             or to_regprocedure('public.saude_publica()') is null
             then 'cole o 00_tudo.sql de novo (40_saude)'
           else '' end
  union all
  /* O sinal por Pix para garantir o horário (09_cliente, 1e): o agendar()
     calcula e segura o horário, e o agendador libera o vencido. */
  select 46, 'Sinal por Pix para garantir o horário (também por serviço)',
         case
           when to_regprocedure('public.sinal_do_salao(uuid,numeric,uuid[],uuid,timestamptz)') is null
             or to_regprocedure('public.liberar_sinais_vencidos()') is null
             or not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'agendamentos'
                               and column_name = 'sinal_ate')
             or not exists (select 1 from pg_proc where proname = 'gerar_resumos'
                              and prosrc like '%liberar_sinais_vencidos%')
             then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.sinal_do_salao(uuid,numeric,uuid[],uuid,timestamptz)') is null
             or to_regprocedure('public.liberar_sinais_vencidos()') is null
             or not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'agendamentos'
                               and column_name = 'sinal_ate')
             or not exists (select 1 from pg_proc where proname = 'gerar_resumos'
                              and prosrc like '%liberar_sinais_vencidos%')
             then 'cole o 00_tudo.sql de novo (09_cliente e 21_notificacoes)'
           else '' end
  union all
  /* O que só a equipe sabe (41_ficha_equipe): o como fazer de cada serviço e
     os lembretes sobre a cliente, numa tabela que a cliente não lê. */
  select 47, 'Como fazer do serviço e lembretes da cliente (só a equipe)',
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'servicos'
                               and column_name = 'procedimento')
             or to_regclass('public.clientes_lembretes') is null
             or not exists (select 1 from pg_policies where schemaname = 'public'
                              and tablename = 'clientes_lembretes' and policyname = 'lembretes_equipe')
             or not coalesce((select relrowsecurity from pg_class
                               where oid = to_regclass('public.clientes_lembretes')), false)
             then 'FALTA'
           else 'certo' end,
         case
           when not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'servicos'
                               and column_name = 'procedimento')
             or to_regclass('public.clientes_lembretes') is null
             or not exists (select 1 from pg_policies where schemaname = 'public'
                              and tablename = 'clientes_lembretes' and policyname = 'lembretes_equipe')
             or not coalesce((select relrowsecurity from pg_class
                               where oid = to_regclass('public.clientes_lembretes')), false)
             then 'cole o 00_tudo.sql de novo (41_ficha_equipe)'
           else '' end
  union all
  /* O Crediário (47_crediario): a venda a prazo, as parcelas e o que entra
     no caixa, no relatório e na comissão. */
  /* Senha para marcar (25) e excluir pacote (50). */
  select 60, 'Senha para marcar pelo link (opção do restaurante)',
         case when not exists (select 1 from pg_proc where proname = 'vitrine' and prosrc like '%exigeSenha%')
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from pg_proc where proname = 'vitrine' and prosrc like '%exigeSenha%')
              then 'cole as duas partes de novo (25_loja)' else '' end
  union all
  select 61, 'Excluir pacote (só sem cliente nele)',
         case when to_regprocedure('public.excluir_pacote(uuid)') is null
                or not exists (select 1 from pg_trigger where tgname = 'tg_pacote_nao_apaga')
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.excluir_pacote(uuid)') is null
                or not exists (select 1 from pg_trigger where tgname = 'tg_pacote_nao_apaga')
              then 'cole as duas partes de novo (50_pacote_excluir)' else '' end
  union all
  /* Entrar com o Google (51): na primeira vez a tela pede o WhatsApp e o
     aniversário, e esta função os grava — só para quem está logado. */
  select 62, 'Entrar com o Google (completar o cadastro)',
         case when to_regprocedure('public.completar_meu_cadastro(text,date)') is null
                or has_function_privilege('anon', 'public.completar_meu_cadastro(text,date)', 'execute')
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.completar_meu_cadastro(text,date)') is null
                or has_function_privilege('anon', 'public.completar_meu_cadastro(text,date)', 'execute')
              then 'cole as duas partes de novo (51_google)' else '' end
  union all
  /* Pacote (27 e 45): a falta gasta a sessão; a lista sai sem a profissional
     (com o restaurante); o lembrete de pagamento não sai mais. */
  select 63, 'Pacote: falta desconta a sessão, mensagens novas',
         case when not exists (select 1 from pg_proc where proname = 'pacote_sessoes_restantes' and prosrc like '%faltou%')
                or not exists (select 1 from pg_proc where proname = 'agenda_do_pacote' and prosrc like '%Local: %'
                                 and prosrc not like '%Profissional: %')
                or not exists (select 1 from pg_proc where proname = 'avisos_do_pacote'
                                 and prosrc like '%sem lembrete de pagamento%')
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from pg_proc where proname = 'pacote_sessoes_restantes' and prosrc like '%faltou%')
                or not exists (select 1 from pg_proc where proname = 'agenda_do_pacote' and prosrc like '%Local: %'
                                 and prosrc not like '%Profissional: %')
                or not exists (select 1 from pg_proc where proname = 'avisos_do_pacote'
                                 and prosrc like '%sem lembrete de pagamento%')
              then 'cole as duas partes de novo (27_pacotes e 45_pacote_mensagens)' else '' end
  union all
  /* As mensagens do Crediário e o remarcado (52): a fila, os gatilhos, os
     modelos e a franquia própria. Saem só depois que a plataforma liga. */
  select 64, 'Mensagens do Crediário e de horário remarcado',
         case when to_regprocedure('public.avisos_do_crediario(uuid)') is null
                or to_regprocedure('public.crediario_teto_mensagens(uuid)') is null
                or not exists (select 1 from pg_trigger where tgname = 'tg_crediario_avisos')
                or not exists (select 1 from pg_trigger where tgname = 'tg_crediario_receb_avisos')
                or public.modelo_de('remarcado') is distinct from 'pedihub_remarcado'
                or public.modelo_de('crediario_atraso') is distinct from 'pedihub_crediario_atraso'
                or not exists (select 1 from pg_proc where proname = 'remarcar_pelo_salao' and prosrc like '%avisar_remarcado%')
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.avisos_do_crediario(uuid)') is null
                or to_regprocedure('public.crediario_teto_mensagens(uuid)') is null
                or not exists (select 1 from pg_trigger where tgname = 'tg_crediario_avisos')
                or not exists (select 1 from pg_trigger where tgname = 'tg_crediario_receb_avisos')
                or public.modelo_de('remarcado') is distinct from 'pedihub_remarcado'
                or public.modelo_de('crediario_atraso') is distinct from 'pedihub_crediario_atraso'
                or not exists (select 1 from pg_proc where proname = 'remarcar_pelo_salao' and prosrc like '%avisar_remarcado%')
              then 'cole as duas partes de novo (52_mensagens_novas e 49_remarcar)' else '' end
  union all
  /* Os planos do Crediário (46): 200, 500 e 1.000 mensagens, e a troca. */
  select 65, 'Planos do Crediário (200, 500 e 1.000 mensagens)',
         case when (select count(*) from public.adicionais where recurso = 'crediario'
                     and codigo in ('crediario', 'crediario_500', 'crediario_1000')) <> 3
                or not exists (select 1 from pg_proc where proname = 'conta_do_adicional' and prosrc like '%trocou%')
              then 'FALTA' else 'certo' end,
         case when (select count(*) from public.adicionais where recurso = 'crediario'
                     and codigo in ('crediario', 'crediario_500', 'crediario_1000')) <> 3
                or not exists (select 1 from pg_proc where proname = 'conta_do_adicional' and prosrc like '%trocou%')
              then 'cole as duas partes de novo (46_adicionais)' else '' end
  union all
  /* Quem atendeu (49): trocar a profissional depois da hora, sem mensagem
     para a cliente; e o aviso de remarcado só quando muda o dia ou a hora. */
  select 66, 'Quem atendeu (trocar a profissional depois da hora)',
         case when to_regprocedure('public.trocar_quem_atende(uuid,uuid)') is null
                or not exists (select 1 from pg_proc where proname = 'avisar_remarcado'
                                 and prosrc like '%if a.inicio = p_antes then return false%')
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.trocar_quem_atende(uuid,uuid)') is null
                or not exists (select 1 from pg_proc where proname = 'avisar_remarcado'
                                 and prosrc like '%if a.inicio = p_antes then return false%')
              then 'cole as duas partes de novo (49_remarcar e 52_mensagens_novas)' else '' end
  union all
  /* Os pedidos da loja (53): o carrinho gravado, com cadastro antes, e a
     venda no painel (Pix, dinheiro, cartão ou crediário). */
  select 67, 'Pedidos da loja (gravados, e a venda no painel)',
         case when to_regclass('public.pedidos_loja') is null
                or to_regprocedure('public.fazer_pedido_loja(uuid,jsonb,text,uuid)') is null
                or to_regprocedure('public.vender_pedido_no_crediario(uuid,jsonb,uuid,numeric,numeric,text,integer,date)') is null
                or not coalesce((select relrowsecurity from pg_class where oid = to_regclass('public.pedidos_loja')), false)
                or has_function_privilege('anon', 'public.fazer_pedido_loja(uuid,jsonb,text,uuid)', 'execute')
              then 'FALTA' else 'certo' end,
         case when to_regclass('public.pedidos_loja') is null
                or to_regprocedure('public.fazer_pedido_loja(uuid,jsonb,text,uuid)') is null
                or to_regprocedure('public.vender_pedido_no_crediario(uuid,jsonb,uuid,numeric,numeric,text,integer,date)') is null
                or not coalesce((select relrowsecurity from pg_class where oid = to_regclass('public.pedidos_loja')), false)
                or has_function_privilege('anon', 'public.fazer_pedido_loja(uuid,jsonb,text,uuid)', 'execute')
              then 'cole as duas partes de novo (53_pedidos_loja)' else '' end
  union all
  /* O sino do painel (54): o que pede ação e os avisos do PediHub, com
     as tabelas fechadas e a função só para quem entra. */
  select 68, 'Sino do painel (notificações e avisos do PediHub)',
         case when to_regprocedure('public.sino_do_painel(uuid)') is null
                or to_regprocedure('public.publicar_aviso_plataforma(text,text,text,date,uuid)') is null
                or to_regclass('public.avisos_lidos') is null
                or not coalesce((select relrowsecurity from pg_class where oid = to_regclass('public.avisos_plataforma')), false)
                or has_function_privilege('anon', 'public.sino_do_painel(uuid)', 'execute')
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.sino_do_painel(uuid)') is null
                or to_regprocedure('public.publicar_aviso_plataforma(text,text,text,date,uuid)') is null
                or to_regclass('public.avisos_lidos') is null
                or not coalesce((select relrowsecurity from pg_class where oid = to_regclass('public.avisos_plataforma')), false)
                or has_function_privilege('anon', 'public.sino_do_painel(uuid)', 'execute')
              then 'cole as duas partes de novo (54_sino)' else '' end
  union all
  /* O recibo do pedido vendido (53): o que foi vendido, para imprimir ou
     mandar em PDF no WhatsApp. */
  select 69, 'Recibo do pedido da loja',
         case when to_regprocedure('public.recibo_do_pedido_loja(uuid)') is null
                or has_function_privilege('anon', 'public.recibo_do_pedido_loja(uuid)', 'execute')
                or not exists (select 1 from pg_proc where proname = 'pedidos_loja_painel' and prosrc like '%vendaTotal%')
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.recibo_do_pedido_loja(uuid)') is null
                or has_function_privilege('anon', 'public.recibo_do_pedido_loja(uuid)', 'execute')
                or not exists (select 1 from pg_proc where proname = 'pedidos_loja_painel' and prosrc like '%vendaTotal%')
              then 'cole as duas partes de novo (53_pedidos_loja)' else '' end
  union all
  /* A cliente excluiu a conta (56): a marca na ficha e o aviso no sino. */
  select 71, 'Cliente que excluiu a conta: marca na ficha e aviso',
         case when not exists (select 1 from information_schema.columns where table_schema = 'public'
                                 and table_name = 'clientes' and column_name = 'conta_excluida_em')
                or not exists (select 1 from pg_trigger where tgname = 'tg_cliente_conta_excluida')
                or to_regprocedure('public.ver_contas_excluidas(uuid)') is null
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from information_schema.columns where table_schema = 'public'
                                 and table_name = 'clientes' and column_name = 'conta_excluida_em')
                or not exists (select 1 from pg_trigger where tgname = 'tg_cliente_conta_excluida')
                or to_regprocedure('public.ver_contas_excluidas(uuid)') is null
              then 'cole as duas partes de novo (56_conta_excluida)' else '' end
  union all
  /* A sessão de pacote pago na mensagem (21): "R$ 0,00 — sessão do pacote". */
  select 72, 'Sessão de pacote pago: R$ 0,00 na mensagem',
         case when not exists (select 1 from pg_proc where proname = 'pecas_agendamento'
                                 and prosrc like '%sessão do pacote%')
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from pg_proc where proname = 'pecas_agendamento'
                                 and prosrc like '%sessão do pacote%')
              then 'cole as duas partes de novo (21_notificacoes)' else '' end
  union all
  /* Excluir pacote: quem tem sessão do pacote ainda por fazer conta como
     cliente no pacote, mesmo vencido (50) — tire primeiro, depois exclua. */
  select 73, 'Excluir pacote: tirar antes quem tem horário',
         case when to_regprocedure('public.clientes_no_pacote(uuid)') is null
                or not exists (select 1 from pg_proc where proname = 'clientes_no_pacote'
                                 and prosrc like '%a.inicio > now()%')
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.clientes_no_pacote(uuid)') is null
                or not exists (select 1 from pg_proc where proname = 'clientes_no_pacote'
                                 and prosrc like '%a.inicio > now()%')
              then 'cole a parte 2 de novo (50_pacote_excluir)' else '' end
  union all
  /* O botão de baixo do link metalizado: a vitrine entrega o `rodape` (25). */
  select 74, 'Botão de baixo do link: acabamento metal',
         case when not exists (select 1 from pg_proc where proname = 'vitrine'
                                 and prosrc like '%''rodape''%')
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from pg_proc where proname = 'vitrine'
                                 and prosrc like '%''rodape''%')
              then 'cole a parte 2 de novo (25_loja)' else '' end
  union all
  /* A consulta do plano fechada (57): quem é de fora não pergunta ao banco
     que plano um restaurante paga nem quanto ele usa. */
  select 75, 'Consulta do plano fechada para quem é de fora',
         case when exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                            where n.nspname = 'public'
                              and p.proname in ('plano_efetivo', 'limite_profissionais', 'recurso_num',
                                                'recurso_bool', 'exigir_recurso', 'teto_mensagens',
                                                'usa_comanda', 'mensagens_no_mes', 'pode_enviar')
                              and (has_function_privilege('anon', p.oid, 'execute')
                                   or has_function_privilege('authenticated', p.oid, 'execute')))
              then 'FALTA' else 'certo' end,
         case when exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                            where n.nspname = 'public'
                              and p.proname in ('plano_efetivo', 'limite_profissionais', 'recurso_num',
                                                'recurso_bool', 'exigir_recurso', 'teto_mensagens',
                                                'usa_comanda', 'mensagens_no_mes', 'pode_enviar')
                              and (has_function_privilege('anon', p.oid, 'execute')
                                   or has_function_privilege('authenticated', p.oid, 'execute')))
              then 'cole a parte 2 de novo (57_plano_fechado)' else '' end
  union all
  /* O fuso do restaurante (58): escolher, e trocar sem mexer em horário marcado. */
  select 76, 'Fuso horário do restaurante: escolha e troca sem mexer nos horários',
         case when to_regprocedure('public.mudar_fuso(uuid,text)') is null
                or not exists (select 1 from pg_trigger where tgname = 'tg_salao_fuso_mover'
                                 and tgrelid = 'public.saloes'::regclass)
                or not exists (select 1 from pg_trigger where tgname = 'aa_fuso_recente'
                                 and tgrelid = 'public.agendamentos'::regclass)
                or has_function_privilege('anon', 'public.mudar_fuso(uuid,text)', 'execute')
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.mudar_fuso(uuid,text)') is null
                or not exists (select 1 from pg_trigger where tgname = 'tg_salao_fuso_mover'
                                 and tgrelid = 'public.saloes'::regclass)
                or not exists (select 1 from pg_trigger where tgname = 'aa_fuso_recente'
                                 and tgrelid = 'public.agendamentos'::regclass)
                or has_function_privilege('anon', 'public.mudar_fuso(uuid,text)', 'execute')
              then 'cole a parte 2 de novo (58_fuso)' else '' end
  union all
  /* Os avisos no celular (59): aparelhos, fila e gatilhos; o endereço de
     cada aparelho é segredo e a fila é só do worker. */
  select 77, 'Avisos no celular (push), sem gastar a franquia',
         case when to_regclass('public.push_aparelhos') is null
                or to_regprocedure('public.push_proxima(integer)') is null
                or not exists (select 1 from pg_trigger where tgname = 'tg_push_agendamento'
                                 and tgrelid = 'public.agendamentos'::regclass)
                or has_table_privilege('authenticated', 'public.push_aparelhos', 'select')
                or has_function_privilege('authenticated', 'public.push_proxima(integer)', 'execute')
              then 'FALTA' else 'certo' end,
         case when to_regclass('public.push_aparelhos') is null
                or to_regprocedure('public.push_proxima(integer)') is null
                or not exists (select 1 from pg_trigger where tgname = 'tg_push_agendamento'
                                 and tgrelid = 'public.agendamentos'::regclass)
                or has_table_privilege('authenticated', 'public.push_aparelhos', 'select')
                or has_function_privilege('authenticated', 'public.push_proxima(integer)', 'execute')
              then 'cole a parte 2 de novo (59_push)' else '' end
  union all
  /* O Ranking (60): a função do dashboard e as visitas do link, só números. */
  select 78, 'Ranking: clientes, profissionais e visitas do link',
         case when to_regprocedure('public.dashboard(uuid,date,date)') is null
                or to_regclass('public.link_visitas') is null
                or has_function_privilege('anon', 'public.dashboard(uuid,date,date)', 'execute')
                or has_table_privilege('authenticated', 'public.link_visitas', 'select')
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.dashboard(uuid,date,date)') is null
                or to_regclass('public.link_visitas') is null
                or has_function_privilege('anon', 'public.dashboard(uuid,date,date)', 'execute')
                or has_table_privilege('authenticated', 'public.link_visitas', 'select')
              then 'cole a parte 2 de novo (60_dashboard)' else '' end
  union all
  /* O teste grátis de 30 dias, com 2 profissionais (61). */
  select 79, 'Teste grátis: 30 dias e 2 profissionais',
         case when coalesce((select max_profissionais from public.planos where codigo = 'trial'), 0) < 2
                or not exists (select 1 from pg_proc where proname = 'criar_salao'
                                 and prosrc like '%v_dias   int := 30;%')
              then 'FALTA' else 'certo' end,
         case when coalesce((select max_profissionais from public.planos where codigo = 'trial'), 0) < 2
                or not exists (select 1 from pg_proc where proname = 'criar_salao'
                                 and prosrc like '%v_dias   int := 30;%')
              then 'cole a parte 2 de novo (61_teste_30_dias)' else '' end
  union all
  /* A ficha do serviço para a cliente (62): a coluna, o gatilho que limpa,
     e a entrega ao link aberta, com as peças de dentro fechadas. */
  select 80, 'Ficha do serviço (Como funciona) no link',
         case when not exists (select 1 from information_schema.columns
                                where table_schema = 'public' and table_name = 'servicos' and column_name = 'ficha')
                or to_regprocedure('public.fichas_dos_servicos(text)') is null
                or not has_function_privilege('anon', 'public.fichas_dos_servicos(text)', 'execute')
                or has_function_privilege('anon', 'public.ficha_limpa(jsonb)', 'execute')
                or not exists (select 1 from pg_trigger where tgname = 'tg_servico_ficha')
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from information_schema.columns
                                where table_schema = 'public' and table_name = 'servicos' and column_name = 'ficha')
                or to_regprocedure('public.fichas_dos_servicos(text)') is null
                or not has_function_privilege('anon', 'public.fichas_dos_servicos(text)', 'execute')
                or has_function_privilege('anon', 'public.ficha_limpa(jsonb)', 'execute')
                or not exists (select 1 from pg_trigger where tgname = 'tg_servico_ficha')
              then 'cole a parte 2 de novo (62_ficha_servico)' else '' end
  union all
  /* As dúvidas frequentes da casa (63): a entrega ao link aberta, a peneira
     fechada. */
  select 81, 'Dúvidas frequentes da casa no link',
         case when to_regprocedure('public.duvidas_da_casa(text)') is null
                or not has_function_privilege('anon', 'public.duvidas_da_casa(text)', 'execute')
                or to_regprocedure('public.duvidas_limpas(jsonb)') is null
                or has_function_privilege('anon', 'public.duvidas_limpas(jsonb)', 'execute')
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.duvidas_da_casa(text)') is null
                or not has_function_privilege('anon', 'public.duvidas_da_casa(text)', 'execute')
                or to_regprocedure('public.duvidas_limpas(jsonb)') is null
                or has_function_privilege('anon', 'public.duvidas_limpas(jsonb)', 'execute')
              then 'cole a parte 2 de novo (63_duvidas_casa)' else '' end
  union all
  /* A loja pelo link e os pacotes no Relatórios (55). */
  select 70, 'Relatórios: loja pelo link e pacotes',
         case when to_regprocedure('public.relatorio_vendas(uuid,date,date)') is null
                or has_function_privilege('anon', 'public.relatorio_vendas(uuid,date,date)', 'execute')
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.relatorio_vendas(uuid,date,date)') is null
                or has_function_privilege('anon', 'public.relatorio_vendas(uuid,date,date)', 'execute')
              then 'cole as duas partes de novo (55_relatorio_vendas)' else '' end
  union all
  /* O aniversário do cadastro (08 e 48): a conta criada pelo link nasce com
     o aniversário, e ele chega à ficha — é dele que sai Aniversariantes. */
  select 59, 'Aniversário do cadastro chega à ficha',
         case when not exists (select 1 from pg_proc where proname = 'perfil_ao_criar_conta' and prosrc like '%v_nasc%')
                or not exists (select 1 from pg_proc where proname = 'cadastrar_minha_ficha'
                                 and prosrc like '%nascimento = coalesce(c.nascimento%')
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from pg_proc where proname = 'perfil_ao_criar_conta' and prosrc like '%v_nasc%')
                or not exists (select 1 from pg_proc where proname = 'cadastrar_minha_ficha'
                                 and prosrc like '%nascimento = coalesce(c.nascimento%')
              then 'cole o 00_tudo.sql de novo (08_conta e 48_cadastro_link)' else '' end
  union all
  /* O freio do link (09): conta só o que a cliente marcou pelo link — as
     sessões que o restaurante marcou (pacote com agenda fixa) não travam mais. */
  select 57, 'Freio do link conta só o que a cliente marcou',
         case when not exists (select 1 from pg_proc where proname = 'agendar'
                                 and prosrc like '%origem = ''online''%v_abertos >= 3%')
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from pg_proc where proname = 'agendar'
                                 and prosrc like '%origem = ''online''%v_abertos >= 3%')
              then 'cole o 00_tudo.sql de novo (09_cliente)' else '' end
  union all
  /* Pacote a receber (43): as sessões ficam reservadas até o pagamento, e o
     "Recebi" as confirma. */
  select 58, 'Pacote a receber reserva as sessões até o pagamento',
         case when not exists (select 1 from pg_proc where proname = 'montar_pacote' and prosrc like '%v_reserva%')
                or not exists (select 1 from pg_proc where proname = 'receber_pacote' and prosrc like '%confirmadas%')
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from pg_proc where proname = 'montar_pacote' and prosrc like '%v_reserva%')
                or not exists (select 1 from pg_proc where proname = 'receber_pacote' and prosrc like '%confirmadas%')
              then 'cole o 00_tudo.sql de novo (43_pacote_agenda)' else '' end
  union all
  /* Remarcar pelo painel (49_remarcar): o restaurante move o horário, mantendo o
     pacote, os serviços e o valor. */
  select 56, 'Remarcar pelo painel',
         case
           when to_regprocedure('public.remarcar_pelo_salao(uuid,timestamptz,uuid,boolean)') is null
             or coalesce((select has_function_privilege('anon', p.oid, 'execute') from pg_proc p
                           where p.oid = to_regprocedure('public.remarcar_pelo_salao(uuid,timestamptz,uuid,boolean)')), false)
             then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.remarcar_pelo_salao(uuid,timestamptz,uuid,boolean)') is null
             or coalesce((select has_function_privilege('anon', p.oid, 'execute') from pg_proc p
                           where p.oid = to_regprocedure('public.remarcar_pelo_salao(uuid,timestamptz,uuid,boolean)')), false)
             then 'cole o 00_tudo.sql de novo (49_remarcar)'
           else '' end
  union all
  /* O cadastro pelo link (48_cadastro_link): a cliente cria a conta pelo
     link do restaurante e a ficha nasce em Clientes, marcada "cadastrou pelo link". */
  select 55, 'Cadastro da cliente pelo link (sem agendar)',
         case
           when to_regprocedure('public.cadastrar_minha_ficha(uuid)') is null
             or not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'clientes'
                               and column_name = 'pelo_link')
             or coalesce((select has_function_privilege('anon', p.oid, 'execute') from pg_proc p
                           where p.oid = to_regprocedure('public.cadastrar_minha_ficha(uuid)')), false)
             then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.cadastrar_minha_ficha(uuid)') is null
             or not exists (select 1 from information_schema.columns
                             where table_schema = 'public' and table_name = 'clientes'
                               and column_name = 'pelo_link')
             or coalesce((select has_function_privilege('anon', p.oid, 'execute') from pg_proc p
                           where p.oid = to_regprocedure('public.cadastrar_minha_ficha(uuid)')), false)
             then 'cole o 00_tudo.sql de novo (48_cadastro_link)'
           else '' end
  union all
  select 54, 'Crediário (venda parcelada no fiado)',
         case
           when to_regclass('public.crediario_parcelas') is null
             or to_regprocedure('public.nova_venda_no_crediario(uuid,uuid,jsonb,uuid,numeric,numeric,text,integer,date)') is null
             or to_regprocedure('public.receber_parcela(uuid,numeric,text)') is null
             or not exists (select 1 from pg_trigger where tgname = 'tg_pagamento_crediario'
                              and tgrelid = 'public.pagamentos'::regclass)
             or not exists (select 1 from pg_constraint where conname = 'pagamentos_forma_check'
                              and pg_get_constraintdef(oid) like '%crediario%')
             or not exists (select 1 from pg_proc where proname = 'relatorio'
                              and prosrc like '%crediario_comissoes%')
             or not exists (select 1 from pg_proc where proname = 'conferir_caixa'
                              and prosrc like '%crediario_recebimentos%')
             then 'FALTA'
           else 'certo' end,
         case
           when to_regclass('public.crediario_parcelas') is null
             or to_regprocedure('public.nova_venda_no_crediario(uuid,uuid,jsonb,uuid,numeric,numeric,text,integer,date)') is null
             or to_regprocedure('public.receber_parcela(uuid,numeric,text)') is null
             or not exists (select 1 from pg_trigger where tgname = 'tg_pagamento_crediario'
                              and tgrelid = 'public.pagamentos'::regclass)
             or not exists (select 1 from pg_constraint where conname = 'pagamentos_forma_check'
                              and pg_get_constraintdef(oid) like '%crediario%')
             or not exists (select 1 from pg_proc where proname = 'relatorio'
                              and prosrc like '%crediario_comissoes%')
             or not exists (select 1 from pg_proc where proname = 'conferir_caixa'
                              and prosrc like '%crediario_recebimentos%')
             then 'cole o 00_tudo.sql de novo (47_crediario, 12, 17, 18 e 28)'
           else '' end
  union all
  /* Os módulos adicionais (46_adicionais): o catálogo com o Crediário, a
     mensalidade plano + adicionais no Pix e no cartão, e a trava de módulo
     que aceita o adicional. */
  select 53, 'Módulos adicionais (Crediário) na mensalidade',
         case
           when to_regclass('public.salao_adicionais') is null
             or not exists (select 1 from public.adicionais where codigo = 'crediario')
             or to_regprocedure('public.valor_da_mensalidade(uuid,text)') is null
             or to_regprocedure('public.aplicar_adicional(uuid,text,text,uuid,numeric,numeric)') is null
             or not exists (select 1 from information_schema.columns where table_schema = 'public'
                              and table_name = 'cobrancas' and column_name = 'itens')
             or not exists (select 1 from pg_proc where proname = 'abrir_cobranca'
                              and prosrc like '%itens_da_mensalidade%')
             or not exists (select 1 from pg_proc where proname = 'registrar_pagamento'
                              and prosrc like '%adicionais_pagos%')
             or not exists (select 1 from pg_proc where proname = 'recurso_bool'
                              and prosrc like '%adicional_ativo%')
             then 'FALTA'
           else 'certo' end,
         case
           when to_regclass('public.salao_adicionais') is null
             or not exists (select 1 from public.adicionais where codigo = 'crediario')
             or to_regprocedure('public.valor_da_mensalidade(uuid,text)') is null
             or to_regprocedure('public.aplicar_adicional(uuid,text,text,uuid,numeric,numeric)') is null
             or not exists (select 1 from information_schema.columns where table_schema = 'public'
                              and table_name = 'cobrancas' and column_name = 'itens')
             or not exists (select 1 from pg_proc where proname = 'abrir_cobranca'
                              and prosrc like '%itens_da_mensalidade%')
             or not exists (select 1 from pg_proc where proname = 'registrar_pagamento'
                              and prosrc like '%adicionais_pagos%')
             or not exists (select 1 from pg_proc where proname = 'recurso_bool'
                              and prosrc like '%adicional_ativo%')
             then 'cole o 00_tudo.sql de novo (46_adicionais, 13 e 23)'
           else '' end
  union all
  /* As mensagens do pacote (45_pacote_mensagens): a lista de horários e o
     aviso da última sessão (o modelo novo, que não é Marketing). Saem só
     depois que a plataforma liga, no admin — "certo" aqui é a peça instalada. */
  select 52, 'Mensagens do pacote (lista e última sessão)',
         case
           when to_regprocedure('public.avisos_do_pacote(uuid)') is null
             or not exists (select 1 from pg_trigger where tgname = 'tg_pacote_avisos'
                              and tgrelid = 'public.agendamentos'::regclass)
             or not exists (select 1 from pg_trigger where tgname = 'tg_pacote_cliente_avisos'
                              and tgrelid = 'public.pacote_clientes'::regclass)
             or not exists (select 1 from pg_constraint where conname = 'notificacoes_tipo_check'
                              and pg_get_constraintdef(oid) like '%pacote_pagamento%')
             or public.modelo_de('pacote_renovar') is distinct from 'pedihub_pacote_ultima_sessao'
             or public.modelo_de('pacote_agenda') is distinct from 'pedihub_pacote_agenda'
             or not exists (select 1 from pg_proc where proname = 'montar_pacote'
                              and strpos(prosrc, 'perform public.receber_pacote') between 1
                                  and strpos(prosrc, 'insert into public.agendamentos'))
             then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.avisos_do_pacote(uuid)') is null
             or not exists (select 1 from pg_trigger where tgname = 'tg_pacote_avisos'
                              and tgrelid = 'public.agendamentos'::regclass)
             or not exists (select 1 from pg_trigger where tgname = 'tg_pacote_cliente_avisos'
                              and tgrelid = 'public.pacote_clientes'::regclass)
             or not exists (select 1 from pg_constraint where conname = 'notificacoes_tipo_check'
                              and pg_get_constraintdef(oid) like '%pacote_pagamento%')
             or public.modelo_de('pacote_renovar') is distinct from 'pedihub_pacote_ultima_sessao'
             or public.modelo_de('pacote_agenda') is distinct from 'pedihub_pacote_agenda'
             or not exists (select 1 from pg_proc where proname = 'montar_pacote'
                              and strpos(prosrc, 'perform public.receber_pacote') between 1
                                  and strpos(prosrc, 'insert into public.agendamentos'))
             then 'cole o 00_tudo.sql de novo (45_pacote_mensagens, 21, 37 e 43)'
           else '' end
  union all
  /* A comissão da sessão de pacote (44_pacote_comissao): proporcional, de
     quem atendeu, ao atender — e no relatório e no painel do dia. */
  select 51, 'Comissão da sessão de pacote',
         case
           when to_regclass('public.pacote_comissoes') is null
             or not exists (select 1 from pg_trigger where tgname = 'tg_pacote_comissao'
                              and tgrelid = 'public.agendamentos'::regclass)
             or not exists (select 1 from pg_proc where proname = 'relatorio'
                              and prosrc like '%pacote_comissoes%')
             or not exists (select 1 from pg_proc where proname = 'painel_hoje'
                              and prosrc like '%pacote_comissoes%')
             then 'FALTA'
           else 'certo' end,
         case
           when to_regclass('public.pacote_comissoes') is null
             or not exists (select 1 from pg_trigger where tgname = 'tg_pacote_comissao'
                              and tgrelid = 'public.agendamentos'::regclass)
             or not exists (select 1 from pg_proc where proname = 'relatorio'
                              and prosrc like '%pacote_comissoes%')
             or not exists (select 1 from pg_proc where proname = 'painel_hoje'
                              and prosrc like '%pacote_comissoes%')
             then 'cole o 00_tudo.sql de novo (44_pacote_comissao, 12 e 18)'
           else '' end
  union all
  /* O pacote com agenda fixa e o pagamento do pacote (43_pacote_agenda): as
     semanas já marcadas, uma mensagem só, e o pagamento virando comanda. */
  select 50, 'Pacote com agenda fixa e pagamento do pacote',
         case
           when to_regprocedure('public.montar_pacote(uuid,uuid,numeric,text,uuid,jsonb)') is null
             or to_regprocedure('public.receber_pacote(uuid,text,numeric)') is null
             or not exists (select 1 from information_schema.columns where table_schema = 'public'
                              and table_name = 'pacote_clientes' and column_name = 'pago_em')
             or not exists (select 1 from pg_proc where proname = 'cancelar_pacote_cliente'
                              and prosrc like '%pacote cancelado%')
             then 'FALTA'
           else 'certo' end,
         case
           when to_regprocedure('public.montar_pacote(uuid,uuid,numeric,text,uuid,jsonb)') is null
             or to_regprocedure('public.receber_pacote(uuid,text,numeric)') is null
             or not exists (select 1 from information_schema.columns where table_schema = 'public'
                              and table_name = 'pacote_clientes' and column_name = 'pago_em')
             or not exists (select 1 from pg_proc where proname = 'cancelar_pacote_cliente'
                              and prosrc like '%pacote cancelado%')
             then 'cole o 00_tudo.sql de novo (43_pacote_agenda e 27_pacotes)'
           else '' end
  union all
  /* As travas da auditoria de segurança (42_travas e 14_motor): o status do
     restaurante é da plataforma, a linha do restaurante é da equipe, e o porquê de um
     horário não caber (com nome de cliente) só a equipe lê. */
  select 49, 'Travas da auditoria de segurança',
         case
           when not exists (select 1 from pg_trigger where tgname = 'tg_salao_campos_da_plataforma'
                              and tgrelid = 'public.saloes'::regclass)
             or not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'saloes'
                              and policyname = 'salao_ler' and qual like '%e_equipe%')
             or not exists (select 1 from pg_proc where proname = 'porque_nao_cabe'
                              and prosrc like '%Só a equipe do restaurante consulta a agenda%')
             then 'FALTA'
           else 'certo' end,
         case
           when not exists (select 1 from pg_trigger where tgname = 'tg_salao_campos_da_plataforma'
                              and tgrelid = 'public.saloes'::regclass)
             or not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'saloes'
                              and policyname = 'salao_ler' and qual like '%e_equipe%')
             or not exists (select 1 from pg_proc where proname = 'porque_nao_cabe'
                              and prosrc like '%Só a equipe do restaurante consulta a agenda%')
             then 'cole o 00_tudo.sql de novo (42_travas e 14_motor)'
           else '' end
  union all
  /* O tópico Procedimentos (41_ficha_equipe, 4): o passo a passo que o dono
     cria — Morena iluminada, Loiro perolado —, só para a equipe. */
  select 48, 'Procedimentos com passo a passo (só a equipe)',
         case
           when to_regclass('public.procedimentos') is null
             or not exists (select 1 from pg_policies where schemaname = 'public'
                              and tablename = 'procedimentos' and policyname = 'procedimentos_ler')
             or not coalesce((select relrowsecurity from pg_class
                               where oid = to_regclass('public.procedimentos')), false)
             then 'FALTA'
           else 'certo' end,
         case
           when to_regclass('public.procedimentos') is null
             or not exists (select 1 from pg_policies where schemaname = 'public'
                              and tablename = 'procedimentos' and policyname = 'procedimentos_ler')
             or not coalesce((select relrowsecurity from pg_class
                               where oid = to_regclass('public.procedimentos')), false)
             then 'cole o 00_tudo.sql de novo (41_ficha_equipe)'
           else '' end
  union all
  /* PediHub (64 e 65): toda casa é restaurante, e o pedido entregue vira venda. */
  select 82, 'Só restaurante, e o pedido entregue entra no caixa',
         case when not exists (select 1 from pg_trigger where tgname = 'saloes_so_restaurante'
                                 and tgrelid = 'public.saloes'::regclass)
                or not exists (select 1 from pg_trigger where tgname = 'pedido_entregue_vira_venda'
                                 and tgrelid = 'public.pedidos'::regclass)
                or has_function_privilege('authenticated', 'public.pedido_vira_venda(uuid)', 'execute')
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from pg_trigger where tgname = 'saloes_so_restaurante'
                                 and tgrelid = 'public.saloes'::regclass)
                or not exists (select 1 from pg_trigger where tgname = 'pedido_entregue_vira_venda'
                                 and tgrelid = 'public.pedidos'::regclass)
                or has_function_privilege('authenticated', 'public.pedido_vira_venda(uuid)', 'execute')
              then 'cole o 98_modulos.sql (64_so_restaurante e 65_pedido_vira_venda)' else '' end
  union all
  /* PediHub (66): os planos do restaurante e o teto de 50 pedidos do Grátis. */
  /* O Profissional saiu e o Avançado, o Grande e a Rede voltaram com os
     planos por porte (88, conferidos na linha 105): aqui fica o que é só do
     66, o Essencial e o limite de pedidos do plano. */
  select 83, 'Planos do PediHub (Essencial e o limite do plano)',
         case when not exists (select 1 from public.planos where codigo = 'individual'
                                 and nome = 'Essencial' and ativo)
                or exists (select 1 from public.planos where codigo = 'basico' and ativo)
                or not exists (select 1 from pg_trigger where tgname = 'pedidos_limite_do_plano'
                                 and tgrelid = 'public.pedidos'::regclass)
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from public.planos where codigo = 'individual'
                                 and nome = 'Essencial' and ativo)
                or exists (select 1 from public.planos where codigo = 'basico' and ativo)
                or not exists (select 1 from pg_trigger where tgname = 'pedidos_limite_do_plano'
                                 and tgrelid = 'public.pedidos'::regclass)
              then 'cole o 98_modulos.sql (66_planos_pedihub)' else '' end
  union all
  /* PediHub (67): complementos e variações do cardápio. */
  select 84, 'Complementos e variações do cardápio (tamanho, meio a meio, borda)',
         case when to_regclass('public.produto_grupos') is null
                or to_regclass('public.produto_opcoes') is null
                or to_regprocedure('public.opcoes_da_casa(text)') is null
                or coalesce(pg_get_functiondef(to_regprocedure('public.registrar_pedido(uuid,jsonb,text)')),
                         pg_get_functiondef(to_regprocedure('public.fazer_pedido(text,jsonb)'))) not like '%preco_com_opcoes%'
              then 'FALTA' else 'certo' end,
         case when to_regclass('public.produto_grupos') is null
                or to_regclass('public.produto_opcoes') is null
                or to_regprocedure('public.opcoes_da_casa(text)') is null
                or coalesce(pg_get_functiondef(to_regprocedure('public.registrar_pedido(uuid,jsonb,text)')),
                         pg_get_functiondef(to_regprocedure('public.fazer_pedido(text,jsonb)'))) not like '%preco_com_opcoes%'
              then 'cole o 98_modulos.sql (67_complementos)' else '' end
  union all
  /* PediHub (68 e 69): o cupom no pedido e o esgotado com um toque. */
  select 85, 'Cupom no pedido e esgotado com um toque',
         case when not exists (select 1 from information_schema.columns
                                where table_name = 'pedidos' and column_name = 'desconto')
                or to_regprocedure('public.cupom_do_pedido_previa(text,text,numeric)') is null
                or to_regprocedure('public.marcar_esgotado(uuid,boolean)') is null
                or coalesce(pg_get_functiondef(to_regprocedure('public.registrar_pedido(uuid,jsonb,text)')),
                         pg_get_functiondef(to_regprocedure('public.fazer_pedido(text,jsonb)'))) not like '%cupom_do_pedido%'
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from information_schema.columns
                                where table_name = 'pedidos' and column_name = 'desconto')
                or to_regprocedure('public.cupom_do_pedido_previa(text,text,numeric)') is null
                or to_regprocedure('public.marcar_esgotado(uuid,boolean)') is null
                or coalesce(pg_get_functiondef(to_regprocedure('public.registrar_pedido(uuid,jsonb,text)')),
                         pg_get_functiondef(to_regprocedure('public.fazer_pedido(text,jsonb)'))) not like '%cupom_do_pedido%'
              then 'cole o 98_modulos.sql (68_cupom_no_pedido e 69_esgotado)' else '' end
  union all
  /* PediHub (70): o pedido lançado pela equipe (telefone e balcão). */
  select 86, 'Pedido lançado pela equipe (telefone e balcão)',
         case when to_regprocedure('public.lancar_pedido(uuid,jsonb)') is null
                or to_regprocedure('public.registrar_pedido(uuid,jsonb,text)') is null
                or not exists (select 1 from information_schema.columns
                                where table_name = 'pedidos' and column_name = 'origem')
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.lancar_pedido(uuid,jsonb)') is null
                or to_regprocedure('public.registrar_pedido(uuid,jsonb,text)') is null
                or not exists (select 1 from information_schema.columns
                                where table_name = 'pedidos' and column_name = 'origem')
              then 'cole o 98_modulos.sql (70_pedido_balcao)' else '' end
  union all
  /* PediHub (71): mesas com QR, entregadores e fidelidade. */
  select 87, 'Mesas, entregadores e fidelidade',
         case when not exists (select 1 from information_schema.columns
                                where table_name = 'pedidos' and column_name = 'mesa')
                or to_regprocedure('public.acerto_entregadores(uuid,date,date)') is null
                or to_regprocedure('public.pagamento_da_mesa(uuid,text)') is null
                or pg_get_functiondef(to_regprocedure('public.registrar_pedido(uuid,jsonb,text)')) not like '%FIDELIDADE%'
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from information_schema.columns
                                where table_name = 'pedidos' and column_name = 'mesa')
                or to_regprocedure('public.acerto_entregadores(uuid,date,date)') is null
                or to_regprocedure('public.pagamento_da_mesa(uuid,text)') is null
                or pg_get_functiondef(to_regprocedure('public.registrar_pedido(uuid,jsonb,text)')) not like '%FIDELIDADE%'
              then 'cole o 98_modulos.sql (71_mesas_entregadores_fidelidade)' else '' end
  union all
  /* PediHub (72): cartão de débito ou crédito. */
  select 88, 'Cartão de débito ou de crédito, separados',
         case when not exists (select 1 from pg_constraint where conrelid = 'public.pedidos'::regclass
                                 and pg_get_constraintdef(oid) like '%debito%')
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from pg_constraint where conrelid = 'public.pedidos'::regclass
                                 and pg_get_constraintdef(oid) like '%debito%')
              then 'cole o 98_modulos.sql (72_debito_credito)' else '' end
  union all
  /* PediHub (73): a conta da mesa e o garçom de cada item. */
  select 89, 'Conta da mesa, praças e o garçom de cada item',
         case when to_regclass('public.mesa_contas') is null
                or to_regprocedure('public.fechar_conta_mesa(uuid,text,text,numeric,integer)') is null
                or to_regprocedure('public.conta_da_mesa(uuid,text)') is null
                or to_regprocedure('public.mesas_abertas(uuid)') is null
                or not exists (select 1 from information_schema.columns
                                where table_name = 'pedido_itens' and column_name = 'garcom_nome')
              then 'FALTA' else 'certo' end,
         case when to_regclass('public.mesa_contas') is null
                or to_regprocedure('public.fechar_conta_mesa(uuid,text,text,numeric,integer)') is null
              then 'cole o 98_modulos.sql (73_conta_da_mesa_garcom)' else '' end
  union all
  /* PediHub (74): tempo de preparo e o aviso de atrasado. */
  select 90, 'Tempo de preparo de cada prato e o aviso de atrasado',
         case when not exists (select 1 from information_schema.columns
                                where table_name = 'produtos' and column_name = 'tempo_preparo')
                or not exists (select 1 from information_schema.columns
                                where table_name = 'pedido_itens' and column_name = 'pronto_em')
                or to_regprocedure('public.marcar_item_pronto(uuid,boolean)') is null
                or pg_get_functiondef(to_regprocedure('public.mesas_abertas(uuid)')) not like '%atrasados%'
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.marcar_item_pronto(uuid,boolean)') is null
                or pg_get_functiondef(to_regprocedure('public.mesas_abertas(uuid)')) not like '%atrasados%'
              then 'cole o 98_modulos.sql (74_tempo_de_preparo)' else '' end
  union all
  /* PediHub (75): acerto do dinheiro, quanto o motoboy ganha, link do entregador. */
  select 91, 'Entregadores: acerto do dinheiro e o link de cada um',
         case when to_regclass('public.entregador_links') is null
                or to_regprocedure('public.entregas_do_entregador(uuid)') is null
                or to_regprocedure('public.entregador_entregou(uuid,uuid)') is null
                or to_regprocedure('public.link_do_entregador(uuid,text,boolean)') is null
                or pg_get_functiondef(to_regprocedure('public.acerto_entregadores(uuid,date,date)')) not like '%contas_dos_entregadores%'
              then 'FALTA' else 'certo' end,
         case when to_regclass('public.entregador_links') is null
                or to_regprocedure('public.entregas_do_entregador(uuid)') is null
              then 'cole o 98_modulos.sql (75_entregadores)' else '' end
  union all
  /* PediHub (76): plano desativado não se vende. */
  select 92, 'Plano desativado não se vende (Pix e cartão)',
         case when to_regprocedure('public.exigir_plano_a_venda(uuid,text)') is null
                or pg_get_functiondef(to_regprocedure('public.abrir_cobranca(uuid,text,text,uuid)')) not like '%exigir_plano_a_venda%'
                or pg_get_functiondef(to_regprocedure('public.preparar_cartao(uuid,text,uuid)')) not like '%exigir_plano_a_venda%'
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.exigir_plano_a_venda(uuid,text)') is null
              then 'cole o 98_modulos.sql (76_plano_a_venda)' else '' end
  union all
  /* PediHub (77): o garçom entra sem ficha; o aviso no celular é do pedido de fora. */
  select 93, 'Garçom convidado sem ficha, e o aviso no celular do pedido de fora',
         case when pg_get_functiondef(to_regprocedure('public.criar_convite(uuid,text,text,uuid)')) not like '%v_restaurante%'
                or pg_get_functiondef(to_regprocedure('public.tg_push_pedido()')) not like '%origem%'
              then 'FALTA' else 'certo' end,
         case when pg_get_functiondef(to_regprocedure('public.criar_convite(uuid,text,text,uuid)')) not like '%v_restaurante%'
              then 'cole o 98_modulos.sql (77_garcom_sem_ficha)' else '' end
  union all
  /* PediHub (78): o mesmo celular, com ou sem +55, é a mesma cliente. */
  select 94, 'Fidelidade reconhece o mesmo celular, com ou sem +55',
         case when pg_get_functiondef(to_regprocedure('public.registrar_pedido(uuid,jsonb,text)')) not like '%telefone_nacional(p_pedido%'
              then 'FALTA' else 'certo' end,
         case when pg_get_functiondef(to_regprocedure('public.registrar_pedido(uuid,jsonb,text)')) not like '%telefone_nacional(p_pedido%'
              then 'cole o 98_modulos.sql (78_fidelidade_pelo_celular)' else '' end
  union all
  /* PediHub (79): preço de promoção no item. */
  select 95, 'Promoção nos itens (selo no link e o pedido cobra a promoção)',
         case when to_regprocedure('public.preco_vigente(numeric,numeric,date,text)') is null
                or pg_get_functiondef(to_regprocedure('public.registrar_pedido(uuid,jsonb,text)')) not like '%preco_vigente%'
                or pg_get_functiondef(to_regprocedure('public.pedidos_da_casa(text)')) not like '%promocoes%'
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.preco_vigente(numeric,numeric,date,text)') is null
              then 'cole o 98_modulos.sql (79_promocao)' else '' end
  union all
  /* PediHub (80): avaliação do pedido. */
  select 96, 'Avaliação do pedido (estrelas e comentário depois de entregue)',
         case when to_regclass('public.avaliacoes') is null
                or to_regprocedure('public.avaliar_pedido(uuid,integer,text)') is null
                or to_regprocedure('public.avaliacoes_da_casa(text)') is null
              then 'FALTA' else 'certo' end,
         case when to_regclass('public.avaliacoes') is null
              then 'cole o 98_modulos.sql (80_avaliacoes)' else '' end
  union all
  /* PediHub (81): Pix online no link, na conta do restaurante. */
  select 97, 'Pix online no link (Mercado Pago do restaurante)',
         case when to_regclass('public.mp_contas') is null
                or to_regprocedure('public.pix_confirmar(uuid,text,numeric)') is null
                or pg_get_functiondef(to_regprocedure('public.registrar_pedido(uuid,jsonb,text)')) not like '%pix_online%'
              then 'FALTA' else 'certo' end,
         case when to_regclass('public.mp_contas') is null
              then 'cole o 98_modulos.sql (81_pix_online)' else '' end
  union all
  /* PediHub (82): o cardápio do link só em lista, e o número de cada item. */
  select 98, 'Cardápio em lista e número do item',
         case when not exists (select 1 from information_schema.columns
                                where table_schema = 'public' and table_name = 'produtos' and column_name = 'numero')
                or pg_get_functiondef(to_regprocedure('public.pedidos_da_casa(text)')) not like '%numeros%'
                or pg_get_functiondef(to_regprocedure('public.cfg_pedidos(uuid)')) not like '%numerar%'
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from information_schema.columns
                                where table_schema = 'public' and table_name = 'produtos' and column_name = 'numero')
              then 'cole o 98_modulos.sql (82_cardapio_lista)' else '' end
  union all
  /* PediHub (83): o tipo do estabelecimento no link (Lanchonete, Pizzaria…). */
  select 99, 'Tipo do estabelecimento no link',
         case when pg_get_functiondef(to_regprocedure('public.cfg_pedidos(uuid)')) not like '%segmento%'
              then 'FALTA' else 'certo' end,
         case when pg_get_functiondef(to_regprocedure('public.cfg_pedidos(uuid)')) not like '%segmento%'
              then 'cole o 83_segmento.sql' else '' end
  union all
  /* PediHub (84): o cliente é o WhatsApp (pedido da equipe) e o aniversário no pedido. */
  select 100, 'Cliente pelo WhatsApp e aniversário no pedido',
         case when to_regprocedure('public.aniversario_do_pedido(uuid,date)') is null
                or pg_get_functiondef(to_regprocedure('public.ficha_do_cliente(uuid,text,text)')) not like '%e_equipe%'
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.aniversario_do_pedido(uuid,date)') is null
                or pg_get_functiondef(to_regprocedure('public.ficha_do_cliente(uuid,text,text)')) not like '%e_equipe%'
              then 'cole o 84_cliente_whatsapp.sql' else '' end
  union all
  /* PediHub (85): o destaque do endereço na capa (brilho, faixa, nenhum). */
  select 101, 'Destaque do endereço na capa',
         case when pg_get_functiondef(to_regprocedure('public.vitrine(text)')) not like '%enderecoEstilo%'
              then 'FALTA' else 'certo' end,
         case when pg_get_functiondef(to_regprocedure('public.vitrine(text)')) not like '%enderecoEstilo%'
              then 'cole o 85_endereco_estilo.sql' else '' end
  union all
  /* PediHub (86): o link do pedido, para a lanchonete mandar no WhatsApp. */
  select 102, 'Link do pedido para o WhatsApp',
         case when to_regprocedure('public.token_do_pedido(uuid)') is null then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.token_do_pedido(uuid)') is null then 'cole o 86_link_do_pedido.sql' else '' end
  union all
  /* PediHub (87): o cliente já cadastrado no Novo pedido (pedidos e último endereço). */
  select 103, 'Cliente já cadastrado no Novo pedido',
         case when to_regprocedure('public.cliente_para_pedido(uuid,text)') is null then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.cliente_para_pedido(uuid,text)') is null then 'cole o 87_cliente_no_pedido.sql' else '' end
  union all
  /* PediHub (66, de novo): três planos — o Essencial com tudo menos o
     WhatsApp automático (os mesmos 1.000 itens do Profissional), o
     Profissional com ele, R$ 129,90 (era R$ 97) e R$ 147. */
  select 104, 'Planos: Essencial sem WhatsApp, Profissional com',
         case when (select (recursos->>'max_produtos')::int from public.planos where codigo = 'individual') is distinct from 1000
                or (select (recursos->>'mensagens_mes')::int from public.planos where codigo = 'individual') is distinct from 0
                or (select preco_mes from public.planos where codigo = 'individual') is distinct from 129.90
                or (select preco_mes from public.planos where codigo = 'time') is distinct from 147.00
              then 'FALTA' else 'certo' end,
         case when (select (recursos->>'max_produtos')::int from public.planos where codigo = 'individual') is distinct from 1000
                or (select (recursos->>'mensagens_mes')::int from public.planos where codigo = 'individual') is distinct from 0
                or (select preco_mes from public.planos where codigo = 'individual') is distinct from 129.90
                or (select preco_mes from public.planos where codigo = 'time') is distinct from 147.00
              then 'cole o 66_planos_pedihub.sql de novo' else '' end
  union all
  /* PediHub (88): os planos pelo porte — Essencial, Avançado, Grande e Rede,
     com a faixa de pedidos por mês, que não trava. */
  select 105, 'Planos por porte (faixa de pedidos)',
         case when to_regprocedure('public.faixa_de_pedidos(uuid)') is null
                or (select preco_mes from public.planos where codigo = 'duo') is distinct from 249.90
                or (select (recursos->>'pedidos_faixa')::int from public.planos where codigo = 'individual') is distinct from 1000
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.faixa_de_pedidos(uuid)') is null
                or (select preco_mes from public.planos where codigo = 'duo') is distinct from 249.90
                or (select (recursos->>'pedidos_faixa')::int from public.planos where codigo = 'individual') is distinct from 1000
              then 'cole o 88_planos_por_porte.sql' else '' end
  union all
  /* PediHub (89): o Dashboard conta pedidos (os de hoje, os esperando, os
     itens que mais vendem), e não agendamentos. */
  select 106, 'Dashboard com os pedidos',
         case when position('hojePedidos' in coalesce((select prosrc from pg_proc
                    where proname = 'painel_grafico' and pronamespace = 'public'::regnamespace limit 1), '')) = 0
              then 'FALTA' else 'certo' end,
         case when position('hojePedidos' in coalesce((select prosrc from pg_proc
                    where proname = 'painel_grafico' and pronamespace = 'public'::regnamespace limit 1), '')) = 0
              then 'cole o 89_dashboard_pedidos.sql' else '' end
  union all
  /* PediHub (90): "4 itens grátis no total" no item, somando os grupos. */
  select 107, 'Itens grátis no total (adicionais)',
         case when not exists (select 1 from information_schema.columns
                                where table_schema = 'public' and table_name = 'produtos' and column_name = 'gratis_total')
                or to_regprocedure('public.salvar_opcoes_do_produto(uuid,jsonb,integer)') is null
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from information_schema.columns
                                where table_schema = 'public' and table_name = 'produtos' and column_name = 'gratis_total')
                or to_regprocedure('public.salvar_opcoes_do_produto(uuid,jsonb,integer)') is null
              then 'cole o 90_gratis_no_total.sql' else '' end
  union all
  /* PediHub (91): "2x leite em pó" e os grátis que, passado o limite, cobram. */
  select 108, 'Adicional repetido e grátis que cobra',
         case when not exists (select 1 from information_schema.columns
                                where table_schema = 'public' and table_name = 'produto_grupos' and column_name = 'repetir')
                or to_regprocedure('public.opcoes_escolhidas(uuid,uuid[])') is null
              then 'FALTA' else 'certo' end,
         case when not exists (select 1 from information_schema.columns
                                where table_schema = 'public' and table_name = 'produto_grupos' and column_name = 'repetir')
                or to_regprocedure('public.opcoes_escolhidas(uuid,uuid[])') is null
              then 'cole o 91_gratis_e_quantidade.sql' else '' end
  union all
  /* PediHub (92): o que saiu grátis e o que foi cobrado, no pedido e no relatório. */
  select 109, 'Grátis e cobrado detalhados no pedido',
         case when to_regprocedure('public.relatorio_adicionais(uuid,date,date)') is null
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.relatorio_adicionais(uuid,date,date)') is null
              then 'cole o 92_detalhe_dos_gratis.sql' else '' end
  union all
  /* PediHub (93): cancelar com motivo, senha do gerente e quem cancelou. */
  select 110, 'Cancelamento com senha do gerente',
         case when to_regprocedure('public.relatorio_cancelamentos(uuid,date,date)') is null
                or to_regprocedure('public.mudar_status_pedido(uuid,text,text,text)') is null
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.relatorio_cancelamentos(uuid,date,date)') is null
                or to_regprocedure('public.mudar_status_pedido(uuid,text,text,text)') is null
              then 'cole o 93_cancelamento.sql' else '' end
  union all
  /* PediHub (94): o acompanhamento do cliente traz o grátis e o cobrado. */
  select 111, 'Grátis e cobrado para o cliente',
         case when coalesce((select bool_or(p.prosrc like '%i.opcoes%') from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                             where n.nspname = 'public' and p.proname = 'meu_pedido'), false)
              then 'certo' else 'FALTA' end,
         case when coalesce((select bool_or(p.prosrc like '%i.opcoes%') from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                             where n.nspname = 'public' and p.proname = 'meu_pedido'), false)
              then '' else 'cole o 94_detalhe_para_o_cliente.sql' end
  union all
  /* PediHub (95): o relatório pedido a pedido e o resumo de cada cliente. */
  select 112, 'Relatório pedido a pedido e resumo dos clientes',
         case when to_regprocedure('public.pedidos_do_periodo(uuid,date,date)') is null
                or to_regprocedure('public.resumo_dos_clientes(uuid)') is null
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.pedidos_do_periodo(uuid,date,date)') is null
                or to_regprocedure('public.resumo_dos_clientes(uuid)') is null
              then 'cole o 95_relatorio_pedido_a_pedido.sql' else '' end
  union all
  /* PediHub (96): o suporte por chamado (o botão Suporte do painel e a lista no admin). */
  select 113, 'Suporte por chamado',
         case when to_regclass('public.chamados') is null
                or to_regprocedure('public.abrir_chamado(uuid,text,text,text,text)') is null
                or to_regprocedure('public.responder_chamado_plataforma(uuid,text,boolean)') is null
                or to_regprocedure('public.chamados_no_sino(uuid)') is null
              then 'FALTA' else 'certo' end,
         case when to_regclass('public.chamados') is null
                or to_regprocedure('public.abrir_chamado(uuid,text,text,text,text)') is null
                or to_regprocedure('public.responder_chamado_plataforma(uuid,text,boolean)') is null
                or to_regprocedure('public.chamados_no_sino(uuid)') is null
              then 'cole o 96_chamados.sql' else '' end
  union all
  /* PediHub (97): bairro fora da lista, com a taxa a combinar e a localização. */
  /* 97, e a versão nova dele: a localização em toda entrega (o entregador
     recebe o ponto). Quem colou a primeira versão vê FALTA e cola de novo. */
  select 114, 'Bairro fora da lista e localização na entrega',
         case when to_regprocedure('public.definir_taxa_pedido(uuid,numeric)') is null
                or not exists (select 1 from information_schema.columns
                                where table_schema = 'public' and table_name = 'pedidos' and column_name = 'taxa_a_combinar')
                or position('localizacao' in pg_get_functiondef('public.entregas_do_entregador(uuid)'::regprocedure)) = 0
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.definir_taxa_pedido(uuid,numeric)') is null
                or not exists (select 1 from information_schema.columns
                                where table_schema = 'public' and table_name = 'pedidos' and column_name = 'taxa_a_combinar')
                or position('localizacao' in pg_get_functiondef('public.entregas_do_entregador(uuid)'::regprocedure)) = 0
              then 'cole o 97_taxa_a_combinar.sql (a versão nova)' else '' end
  union all
  /* PediHub (100): o Pix pela chave, que a casa marca como recebido. */
  select 115, 'Pix recebido (o Pix pela chave)',
         case when to_regprocedure('public.marcar_pix_recebido(uuid,boolean)') is null
                or position('''pago''' in pg_get_functiondef('public.entregas_do_entregador(uuid)'::regprocedure)) = 0
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.marcar_pix_recebido(uuid,boolean)') is null
                or position('''pago''' in pg_get_functiondef('public.entregas_do_entregador(uuid)'::regprocedure)) = 0
              then 'cole o 100_pix_recebido.sql' else '' end
  union all
  /* PediHub (101): o WhatsApp da lanchonete, conectado pela Meta. */
  select 116, 'WhatsApp da lanchonete (conectado pela Meta)',
         case when to_regclass('public.whatsapp_lojas') is null
                or (to_regprocedure('public.notificacao_proxima_loja(integer)') is null
                    and to_regprocedure('public.notificacao_proxima_loja(integer,uuid)') is null)
                or position('whatsapp_lojas' in pg_get_functiondef('public.notificacao_proxima(integer)'::regprocedure)) = 0
              then 'FALTA' else 'certo' end,
         case when to_regclass('public.whatsapp_lojas') is null
                or (to_regprocedure('public.notificacao_proxima_loja(integer)') is null
                    and to_regprocedure('public.notificacao_proxima_loja(integer,uuid)') is null)
                or position('whatsapp_lojas' in pg_get_functiondef('public.notificacao_proxima(integer)'::regprocedure)) = 0
              then 'cole o 101_whatsapp_loja.sql' else '' end
  union all
  /* PediHub (102): o aviso com o pedido completo, e o envio na hora. */
  select 117, 'WhatsApp da lanchonete com o pedido completo',
         case when to_regprocedure('public.aviso_completo(uuid,text)') is null
                or to_regprocedure('public.notificacao_proxima_loja(integer,uuid)') is null
              then 'FALTA' else 'certo' end,
         case when to_regprocedure('public.aviso_completo(uuid,text)') is null
                or to_regprocedure('public.notificacao_proxima_loja(integer,uuid)') is null
              then 'cole o 102_whatsapp_completo.sql' else '' end
  union all
  /* OS ACENTOS. Colado com a codificação errada, o banco fica com "Ã£" no
     lugar de "ã" — no nome do plano que o dono vê e em todo texto das
     funções, inclusive o que vai para a cliente. O padrão ("Ã" seguido de um
     caractere entre U+0080 e U+00BF, que português de verdade nunca tem) é
     montado com chr() para esta conferência funcionar mesmo se ela própria
     tiver sido colada com os acentos trocados. Vem primeiro na lista. */
  select 0, 'Acentos do banco sem troca',
         case
           when exists (select 1 from public.planos
                         where nome ~ (chr(195) || '[' || chr(128) || '-' || chr(191) || ']'))
             or exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                         where n.nspname = 'public'
                           and p.prosrc ~ (chr(195) || '[' || chr(128) || '-' || chr(191) || ']'))
             then 'FALTA'
           else 'certo' end,
         case
           when exists (select 1 from public.planos
                         where nome ~ (chr(195) || '[' || chr(128) || '-' || chr(191) || ']'))
             or exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                         where n.nspname = 'public'
                           and p.prosrc ~ (chr(195) || '[' || chr(128) || '-' || chr(191) || ']'))
             then 'os acentos chegaram trocados: abra o 00_tudo.sql pelo link do GitHub (raw), copie tudo e cole de novo'
           else '' end
)
select item                                as "o que",
       veredito                            as "está",
       nullif(detalhe, '')                 as "detalhe"
  from conferencia
 order by ordem;
