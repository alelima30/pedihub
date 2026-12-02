/* ===========================================================================
   PediHub — camada de dados
   ---------------------------------------------------------------------------
   Um lugar só conversa com o armazenamento. As telas chamam funções daqui e
   nunca sabem se o dado veio do navegador ou do banco.

   DOIS MODOS, escolhidos pelo config.js:
     demo  — localStorage. Roda sem instalar nada, serve para conhecer.
     nuvem — Supabase de verdade, via a API REST (PostgREST) e a API de Auth.

   POR QUE `fetch` E NÃO O SDK DO SUPABASE
   O SDK viria de um CDN. CDN fora do ar = tela branca, e o projeto inteiro
   foi feito para não depender de build nem de pacote. São ~200 linhas de
   fetch, todas legíveis, sem nada pendurado.

   AS DUAS LÍNGUAS
   A tela fala camelCase (`salaoId`, `duracaoMin`) porque é JavaScript. O
   banco fala snake_case (`salao_id`, `duracao_min`) porque é Postgres. A
   tradução mora no mapa COLUNAS logo abaixo, num lugar só — e é justamente
   esse mapa que `tests/colunas.test.js` confere contra o schema de verdade,
   porque nome de coluna errado é o erro mais bobo e mais caro daqui.
   =========================================================================== */

(function (global) {
'use strict';

/* ── O mapa das duas línguas ──────────────────────────────────────────────
   chave  = nome no JavaScript
   valor  = nome da coluna no Postgres
   Campo que não aparece aqui vai com o mesmo nome nos dois lados.
   ──────────────────────────────────────────────────────────────────────── */
const COLUNAS = {
  /* ⚠ `saloes` PRECISOU de mapa, e por muito tempo não precisou.

     Todo campo dele era palavra única — `nome`, `tipo`, `telefone`,
     `whatsapp`, `endereco`, `cfg` — e camelCase e snake_case são iguais
     quando não há duas palavras. O mapa era desnecessário, e ficar sem ele
     evitava um erro antigo: uma versão traduzia `id` para `salaoId` aqui, e
     isso renomeava a CHAVE PRIMÁRIA. O objeto chegava na tela sem `.id`,
     `bd.saloes[0].id` virava undefined, e a agenda abria dizendo "nenhum
     profissional" porque o filtro por restaurante saía vazio.

     `comissaoSobre` e `comissaoRegraDesde` são os primeiros campos de duas
     palavras. Sem estas duas linhas, a tela mandaria `comissaoSobre` ao
     PostgREST, que não tem essa coluna, e a gravação INTEIRA do cadastro do
     restaurante cairia com 400 — nome, telefone, endereço, tudo.

     `id` continua fora do mapa, de propósito: chave primária se chama `id`
     dos dois lados. */
  saloes:        { comissaoSobre:'comissao_sobre',
                   comissaoRegraDesde:'comissao_regra_desde' },
  perfis:        { superAdmin:'super_admin', criadoEm:'criado_em' },
  vinculos:      { perfilId:'perfil_id', salaoId:'salao_id', criadoEm:'criado_em' },
  profissionais: { salaoId:'salao_id', perfilId:'perfil_id',
                   comissaoPct:'comissao_pct', comissaoFixa:'comissao_fixa',
                   aceitaOnline:'aceita_online',
                   notifNovo:'notif_novo', notifResumo:'notif_resumo',
                   notifLembrete:'notif_lembrete',
                   criadoEm:'criado_em' },
  /* ⚠ `notificacoes` NÃO entra em TABELAS_SINCRONIZADAS nem em
     TABELAS_SO_LEITURA, e as duas ausências são decisão.

     Sincronizada: o painel passaria a mandar de volta o estado das mensagens,
     e uma tela que pode escrever "enviado" é uma tela que mente — quem move
     esse estado é o worker, com a chave do servidor.

     Só-leitura baixada sempre: a fila cresce sem teto, uma linha por
     mensagem, para sempre. Baixá-la inteira a cada abertura do painel seria
     repetir com mensagem o mesmo erro que a clientela já tem hoje. A tela do
     histórico pede as dela, quando alguém abre a aba.

     O mapa fica aqui porque `Dados.lista('notificacoes', {salaoId})` precisa
     traduzir o filtro e a resposta como qualquer outra tabela. */
  notificacoes:  { salaoId:'salao_id', clienteId:'cliente_id',
                   profissionalId:'profissional_id',
                   agendamentoId:'agendamento_id', proximaEm:'proxima_em',
                   enviadoEm:'enviado_em', erroCodigo:'erro_codigo',
                   erroMsg:'erro_msg', wamId:'wam_id', criadoEm:'criado_em' },
  servicos:      { salaoId:'salao_id', duracaoMin:'duracao_min',
                   intervaloMin:'intervalo_min', comissaoPct:'comissao_pct',
                   comissaoFixa:'comissao_fixa',
                   aceitaOnline:'aceita_online', criadoEm:'criado_em' },
  servicos_profissionais: { servicoId:'servico_id',
                   profissionalId:'profissional_id', duracaoMin:'duracao_min',
                   comissaoPct:'comissao_pct', comissaoFixa:'comissao_fixa' },
  precos_regras: { salaoId:'salao_id', servicoId:'servico_id',
                   profissionalId:'profissional_id', horaIni:'hora_ini',
                   horaFim:'hora_fim', criadoEm:'criado_em' },
  produtos_profissionais: { produtoId:'produto_id',
                   profissionalId:'profissional_id',
                   comissaoPct:'comissao_pct', comissaoFixa:'comissao_fixa' },
  jornadas:      { profissionalId:'profissional_id', diaSemana:'dia_semana' },
  bloqueios:     { salaoId:'salao_id', profissionalId:'profissional_id',
                   criadoEm:'criado_em' },
  clientes:      { salaoId:'salao_id', perfilId:'perfil_id', criadoEm:'criado_em',
                   exigeConfirmacao:'exige_confirmacao',
                   // Cadastrou pelo link, sem agendar (48_cadastro_link.sql).
                   peloLink:'pelo_link',
                   // Excluiu a conta do link (56_conta_excluida.sql). Só o banco escreve.
                   contaExcluidaEm:'conta_excluida_em', contaExcluidaVistaEm:'conta_excluida_vista_em' },
  /* Os lembretes da equipe sobre a cliente (41_ficha_equipe.sql): tabela à
     parte porque a cliente logada lê a própria ficha, e estes ela não lê. */
  clientes_lembretes: { salaoId:'salao_id', clienteId:'cliente_id',
                   atualizadoEm:'atualizado_em' },
  /* O tópico Procedimentos (41_ficha_equipe.sql): o passo a passo que o dono
     cria, ligado ou não a um serviço. */
  procedimentos: { salaoId:'salao_id', servicoId:'servico_id', criadoEm:'criado_em',
                   atualizadoEm:'atualizado_em' },
  agendamentos:  { salaoId:'salao_id', clienteId:'cliente_id',
                   profissionalId:'profissional_id', valorPrevisto:'valor_previsto',
                   canceladoMotivo:'cancelado_motivo', atendidoNome:'atendido_nome',
                   sinalExigido:'sinal_exigido', sinalPago:'sinal_pago',
                   sinalRef:'sinal_ref', criadoPor:'criado_por', criadoEm:'criado_em',
                   encaixePor:'encaixe_por', cupomId:'cupom_id',
                   pacoteClienteId:'pacote_cliente_id', formaPagamento:'forma_pagamento',
                   sinalAte:'sinal_ate', arquivadoEm:'arquivado_em' },
  agendamento_servicos: { agendamentoId:'agendamento_id', servicoId:'servico_id',
                   duracaoMin:'duracao_min', comissaoPct:'comissao_pct' },
  lista_espera:  { salaoId:'salao_id', clienteId:'cliente_id',
                   profissionalId:'profissional_id', duracaoMin:'duracao_min',
                   avisadoEm:'avisado_em', criadoEm:'criado_em' },
  produtos:      { salaoId:'salao_id', comissaoPct:'comissao_pct',
                   comissaoFixa:'comissao_fixa', vendaOnline:'venda_online',
                   precoVisivel:'preco_visivel',
                   // Minutos na cozinha; passou, o pedido fica vermelho (74).
                   tempoPreparo:'tempo_preparo', precoPromo:'preco_promo', promoAte:'promo_ate' },
  pacotes:       { salaoId:'salao_id', validadeDias:'validade_dias',
                   soNosDias:'so_nos_dias', criadoEm:'criado_em',
                   // Excluído depois de vendido: sai da lista, o histórico fica (50).
                   arquivadoEm:'arquivado_em' },
  pacote_servicos: { pacoteId:'pacote_id', servicoId:'servico_id' },
  cupons:        { salaoId:'salao_id', valeAgendamento:'vale_agendamento',
                   valeProdutos:'vale_produtos', limiteTotal:'limite_total',
                   umPorCliente:'um_por_cliente', criadoEm:'criado_em' },
  pacote_clientes: { pacoteId:'pacote_id', clienteId:'cliente_id',
                   venceEm:'vence_em', criadoEm:'criado_em',
                   canceladoEm:'cancelado_em',
                   // O pagamento do pacote (43_pacote_agenda.sql).
                   pagoEm:'pago_em', formaPagamento:'forma_pagamento',
                   comandaId:'comanda_id' },
  comandas:      { salaoId:'salao_id', agendamentoId:'agendamento_id',
                   clienteId:'cliente_id', descontoMotivo:'desconto_motivo',
                   abertaEm:'aberta_em', fechadaEm:'fechada_em',
                   comissaoSobre:'comissao_sobre',
                   abertaPor:'aberta_por' },
  comanda_itens: { comandaId:'comanda_id', servicoId:'servico_id',
                   produtoId:'produto_id', precoUnit:'preco_unit',
                   profissionalId:'profissional_id', comissaoPct:'comissao_pct',
                   comissaoFixa:'comissao_fixa' },
  pagamentos:    { comandaId:'comanda_id', recebidoEm:'recebido_em',
                   caixaId:'caixa_id' },
  caixas:        { salaoId:'salao_id', abertoEm:'aberto_em',
                   abertoPor:'aberto_por', valorAbertura:'valor_abertura',
                   fechadoEm:'fechado_em', fechadoPor:'fechado_por',
                   valorContado:'valor_contado' },
  caixa_movimentos: { caixaId:'caixa_id', salaoId:'salao_id',
                   criadoEm:'criado_em' },
  estornos:      { pagamentoId:'pagamento_id', salaoId:'salao_id',
                   caixaId:'caixa_id', criadoEm:'criado_em' },
  planos:        { maxProfissionais:'max_profissionais', precoMes:'preco_mes' },
  assinaturas:   { salaoId:'salao_id', trialAte:'trial_ate', venceEm:'vence_em',
                   indicadoPor:'indicado_por', criadoEm:'criado_em',
                   atualizadoEm:'atualizado_em', precosEspeciais:'precos_especiais' },
};

// Campos que existem só na tela e NÃO devem ir para o banco. Mandar coluna
// inexistente faz o PostgREST devolver 400 e derruba a gravação inteira.
const SO_DA_TELA = {
  agendamentos: ['servicos'],       // vira linhas em agendamento_servicos
  comandas:     ['itens','pagamentos','numero','data'],
  profissionais:['jornada'],        // vira linhas em jornadas
  assinaturas:  ['planoPretendido'],
  /* ⚠ `comissaoPct` e `comissaoFixa` estão aqui, e é o ponto do
     16_comissao.sql: a taxa é decidida pelo BANCO, pela escada
     par → catálogo → pessoa. A tela mandava a dela e o banco gravava o que
     chegasse — medido contra um Postgres de verdade: serviço cadastrado a
     40%, item inserido dizendo 100%, R$ 100 de comissão num serviço de
     R$ 100.

     O gatilho hoje sobrescreve de qualquer jeito, então continuar mandando
     não faria estrago NENHUM hoje. Faria amanhã: quem lesse este código
     acreditaria que a tela decide a comissão, e a próxima pessoa a mexer
     "consertaria" o gatilho para respeitar o que a tela manda. Não mandar é
     a única forma de o código dizer de quem é a regra.

     Continuam sendo LIDAS — estão no COLUNAS — porque a tela precisa da
     taxa congelada para mostrar a comissão de cada item.

     `comissaoValor` deixou de ser coluna: quem calcula é a vista
     `comanda_itens_calculados`. Mandá-la dá 400. */
  // `total` é GENERATED ALWAYS no schema: o Postgres recusa escrita nele, e
  // a gravação inteira cai junto. Quem calcula é o banco, e é assim que a
  // conta da comanda não depende da versão da tela.
  comanda_itens: ['total','comissaoValor','comissaoPct','comissaoFixa'],
  // Os complementos (67) sobem pelo salvar_opcoes_do_produto(), nunca na linha do produto.
  produtos:     ['grupos'],
};

/* ── CAMPO VAZIO NÃO É TEXTO VAZIO ────────────────────────────────────────
   Um <input> nunca devolve null: quando ninguém digitou nada, ele devolve
   `''`. Para uma coluna de texto tudo bem. Para data, número ou uuid, o
   Postgres recusa a gravação inteira:

       clientes: invalid input syntax for type date: ""

   Foi o que apareceu ao cadastrar um cliente sem preencher a data de
   nascimento — um campo opcional derrubando o cadastro todo. E não era um
   caso isolado: são 18 colunas anuláveis de data, número e uuid que alguma
   tela pode deixar em branco, cada uma esperando a vez.

   Consertar formulário por formulário deixaria as outras 17 de pé. Aqui a
   regra é uma só, no ponto por onde tudo passa: nestas colunas, "em branco"
   quer dizer null.

   Coluna de TEXTO fica de fora de propósito. Lá `''` e null são coisas
   diferentes — apagar a observação de um cliente é uma intenção legítima, e
   virar null quebraria as que são NOT NULL.

   A lista sai do schema de verdade, e o tests/colunas.test.js confere que ela
   continua completa: coluna nova desse tipo entra aqui ou reprova lá. */
const VAZIO_E_NULO = new Set([
  'nascimento', 'perfil_id', 'profissional_id', 'produto_id', 'servico_id',
  'agendamento_id', 'criado_por', 'aberta_por', 'fechada_em', 'avisado_em',
  'comissao_pct', 'comissao_valor', 'total', 'duracao_min', 'preco',
  'trial_ate', 'vence_em', 'indicado_por', 'cliente_id', 'sinal_exigido',
  'sinal_pago', 'sinal_ate', 'nascimento_dia', 'arquivado_em',
  // O pagamento do pacote (43_pacote_agenda.sql): vazio é "não combinado".
  'valor', 'pago_em', 'comanda_id',
  // O carimbo da troca de fuso (58_fuso.sql). Só o banco escreve; vazio é nulo.
  'fuso_mudou_em',
  /* Os quatro recortes da regra de preço. Todos opcionais na tela: campo em
     branco quer dizer "não recorta", e tem que chegar no banco como NULL.
     Vazio como texto num `date` ou num `int` derruba a gravação inteira da
     leva — não só o campo. */
  'de', 'ate', 'hora_ini', 'hora_fim',
  /* Estas duas entraram quando o `colunas.test.js` passou a ler também as
     colunas criadas por `alter table`. Ele não as via antes — e por isso não
     acusava —, mas o Postgres via: `invalid input syntax for type uuid: ""`
     derruba a gravação inteira, não só o campo.

     `marketing_saiu_em` já estava assim desde o módulo de campanhas. Ficou
     escondido porque nada exercitava o caminho de "a pessoa saiu da lista e
     depois voltou". */
  'marketing_saiu_em', 'encaixe_por',
  // A cliente excluiu a conta do link (56_conta_excluida.sql): só o banco escreve.
  'conta_excluida_em', 'conta_excluida_vista_em',
  /* Estas cinco chegaram com o 16_comissao.sql, e quem as cobrou foi o
     `colunas.test.js` no minuto em que ele passou a ler a pasta inteira em
     vez de uma lista escrita à mão.

     `comissao_fixa` é anulável de propósito nos quatro cadastros: null quer
     dizer "este degrau não fala em valor fixo", e é diferente de zero, que
     quer dizer "fala, e é zero". O campo do formulário deixado em branco
     precisa virar null — se virasse `''`, o Postgres recusaria a gravação
     inteira do serviço, não só o campo. */
  'comissao_fixa', 'comissao_regra_desde',
  /* O tempo de preparo do prato (74): em branco é "não conta prazo". Um `''`
     num smallint derrubaria a gravação inteira do item do cardápio. */
  'tempo_preparo',
  'preco_promo',
  'promo_ate',
  /* O número do item no cardápio (82): em branco é "sem número". */
  'numero',
  /* Os itens grátis no total (90): em branco é "sem limite". */
  'gratis_total',
  /* As duas do 27_pacotes.sql, cobradas pelo `colunas.test.js` no minuto em
     que o módulo entrou.

     `pacote_cliente_id` é o vínculo do agendamento com o pacote que o cobriu:
     a esmagadora maioria dos agendamentos NÃO tem pacote, e um formulário que
     mandasse `''` num campo uuid derrubaria a gravação inteira da agenda —
     não só o vínculo.

     `cancelado_em` é o "tirei esta cliente do pacote". Nulo é o estado normal,
     e é por ele que a consulta distingue vínculo vivo de vínculo desfeito. */
  'pacote_cliente_id', 'cancelado_em',
  /* As do caixa e do estorno. `quem`, `aberto_por` e `fechado_por` são uuid
     de perfil: um formulário que não souber quem está logado manda `''`, e
     `invalid input syntax for type uuid: ""` derruba a gravação inteira do
     caixa — não só o campo de quem fez. */
  'aberto_por', 'fechado_por', 'fechado_em', 'valor_contado',
  'caixa_id', 'quem',
  /* A do cartão recorrente. `mp_preapproval` é texto e fica de fora com
     razão; `cartao_desde` é timestamptz, e `''` numa coluna dessas derruba a
     gravação inteira da assinatura com `invalid input syntax for type
     timestamp with time zone: ""`.

     Nenhuma tela escreve nesta coluna hoje — quem escreve é o webhook, no
     servidor. A lista entra assim mesmo porque ela é sobre o TIPO da coluna,
     não sobre quem a preenche agora: no dia em que alguém puser um campo de
     data no painel de assinatura, o defeito já vem consertado. */
  'cartao_desde',
  /* A do 31_dias_servico.sql. `dias` é `smallint[]`, e array é o tipo em que o
     `''` é mais fácil de produzir sem querer: basta a tela mandar o campo
     vazio em vez de omiti-lo, e o Postgres derruba a gravação INTEIRA do
     serviço com `malformed array literal: ""`. O dono perderia o nome, o
     preço e a duração que acabou de digitar por causa de uma lista de dias
     que ele nem abriu.

     A tela já manda `null` de propósito quando o interruptor está desligado
     (ver `diasDoServico()` no app.html). Esta linha é a segunda tranca, para
     o dia em que outro caminho gravar o mesmo campo — que é exatamente o que
     aconteceu com `marketing_saiu_em` e `encaixe_por`. */
  'dias',
  /* As do 34_cupons.sql. Todas opcionais na tela do cupom: validade em branco
     quer dizer "sem data", limite em branco quer dizer "sem limite", lista de
     serviços vazia quer dizer "vale para todos". `''` em qualquer uma delas
     derrubaria a gravação inteira do cupom — e `cupom_id` em branco, a do
     agendamento, que quase nunca tem cupom. */
  'cupom_id', 'inicio', 'fim', 'limite_total', 'servicos',
  /* Como a cliente vai pagar (09_cliente.sql, 1d). O "Não informado" do
     painel manda `''`, e a trava das quatro formas recusaria a gravação
     inteira do agendamento — não só o campo. */
  'forma_pagamento',
]);

function paraBanco(tabela, obj){
  const mapa = COLUNAS[tabela] || {};
  const fora = SO_DA_TELA[tabela] || [];
  const saida = {};
  for(const k of Object.keys(obj)){
    if(fora.includes(k)) continue;
    if(obj[k] === undefined) continue;
    const coluna = mapa[k] || k;
    saida[coluna] = (obj[k] === '' && VAZIO_E_NULO.has(coluna)) ? null : obj[k];
  }
  return saida;
}

/* Resposta de função que devolve ARRAY jsonb. Vem como a própria lista; se
   algum dia vier embrulhada numa linha, o segundo caso desembrulha. */
function listaJsonb(r){
  if(Array.isArray(r)) return Array.isArray(r[0]) ? r[0] : r;
  return r ? [r] : [];
}

/* ── DINHEIRO CHEGA COMO TEXTO, E TEXTO NÃO SOMA ──────────────────────────
   O PostgREST devolve `numeric` como STRING — de propósito, para não perder
   precisão no JSON, onde todo número é float. O JavaScript não avisa: ele
   aceita a string e faz outra coisa.

   Dois estragos, um visível e um caro:

     · a tela do restaurante mostrava "80.00" onde devia mostrar "R$ 80,00", porque
       `(('80.00')||0).toLocaleString(...)` devolve a própria string, sem
       reclamar de nada;

     · e somar concatena. `0 + '80.00' + '45.00'` dá '080.0045.00'. Total de
       comanda, comissão e faturamento do dia saem disso — e um sistema de
       restaurante que erra a conta do caixa não tem serventia nenhuma.

   Converter aqui, no ponto por onde toda leitura passa, resolve os dois de
   uma vez. A lista sai do schema e o colunas.test.js confere que continua
   completa: coluna numérica nova entra aqui ou reprova lá.
   ──────────────────────────────────────────────────────────────────────── */
const NUMERICAS = new Set([
  'comissao_fixa', 'valor_abertura', 'valor_contado',
  'comissao_pct', 'comissao_total', 'comissao_valor', 'custo', 'desconto',
  'estoque', 'preco', 'preco_mes', 'preco_promo', 'preco_unit', 'qtd', 'sinal_exigido',
  'sinal_pago', 'subtotal', 'taxa', 'total', 'valor', 'valor_previsto',
  /* ⚠ COLUNA DE DINHEIRO NOVA TEM QUE ENTRAR AQUI, SEMPRE.
     `acrescimo` nasceu na Fase 2A e ficou de fora desta lista. O PostgREST
     devolve `numeric` como STRING, então `subtotal - desconto + acrescimo`
     virou `100 - 0 + "0.00"` — e o JavaScript, sem avisar, concatenou:
     "1000.00". A comanda paga por inteiro passou a nunca fechar, porque a
     conta dizia que ela valia mil reais.

     O sintoma apareceu longe da causa: "paga por inteiro, ela fecha" veio
     "aberta", num teste de relatório, três arquivos adiante. */
  'acrescimo', 'pago', 'falta',
]);

function paraTela(tabela, linha){
  const mapa = COLUNAS[tabela] || {};
  const inverso = {};
  for(const k of Object.keys(mapa)) inverso[mapa[k]] = k;
  const saida = {};
  for(const k of Object.keys(linha)){
    const v = linha[k];
    // null continua null: zero e "não preenchido" são coisas diferentes, e
    // trocar um pelo outro faria "comissão não definida" virar "comissão 0%".
    saida[inverso[k] || k] =
      (NUMERICAS.has(k) && typeof v === 'string' && v !== '') ? Number(v) : v;
  }
  return saida;
}

/* ── Conversa com o Supabase ─────────────────────────────────────────── */
const cfg = global.PEDIHUB || {};
const LIGADO = !!(cfg.url && cfg.chave);

let sessao = null;   // { token, refresh, usuarioId, expiraEm }
let fimAvisado = false;   // o aviso de "a sessão terminou" já foi dado (ver avisarFimDaSessao)
let googleLigadoMemo = null; // a resposta do /auth/v1/settings, uma vez por página

const CHAVE_SESSAO = 'pedihub.sessao';

function guardarSessao(s){
  sessao = s;
  if(s && s.token) fimAvisado = false;   // entrou de novo: o próximo fim avisa outra vez
  try{
    if(s) localStorage.setItem(CHAVE_SESSAO, JSON.stringify(s));
    else localStorage.removeItem(CHAVE_SESSAO);
  }catch(e){ console.error('[dados] não consegui guardar a sessão:', e); }
}

function lerSessao(){
  try{
    const cru = localStorage.getItem(CHAVE_SESSAO);
    if(cru) sessao = JSON.parse(cru);
  }catch(e){ console.error('[dados] sessão guardada está corrompida:', e); }
  return sessao;
}

/* A sessão como está GUARDADA agora, que pode ser mais nova que a da memória:
   outra aba do painel (ou o app instalado, que divide o mesmo armazenamento)
   pode ter renovado o token um minuto atrás. */
function sessaoGuardada(){
  try{
    const cru = localStorage.getItem(CHAVE_SESSAO);
    return cru ? JSON.parse(cru) : null;
  }catch(e){ return null; }
}

/* ── A SESSÃO TERMINOU: A TELA PRECISA SABER ─────────────────────────────
   Quando a sessão acaba de verdade (o servidor recusou a renovação, ou a
   pessoa saiu noutra aba), as requisições seguintes saem sem login e o banco
   responde como para um visitante: "permission denied for function
   painel_hoje". Foi isso que o dono viu, no meio do dia, sem entender nada.

   Quem decide o que mostrar é a tela (o painel leva ao login; o link do
   cliente não tem login a perder). Aqui só se avisa, uma vez. */
/* Por que a sessão guardada sumiu, para a OUTRA aba dizer a coisa certa:
   "você saiu em outra aba" só quando alguém tocou em Sair. Gravado ANTES de
   apagar a sessão, para já estar lá quando a outra aba for avisada. */
const CHAVE_FIM = CHAVE_SESSAO + '.fim';
function marcarFim(motivo){ try{ localStorage.setItem(CHAVE_FIM, motivo); }catch(e){} }
function motivoDoFim(){ try{ return localStorage.getItem(CHAVE_FIM); }catch(e){ return null; } }

function avisarFimDaSessao(motivo){
  if(fimAvisado) return;
  fimAvisado = true;
  try{
    if(typeof global.dispatchEvent === 'function' && typeof CustomEvent === 'function'){
      global.dispatchEvent(new CustomEvent('pedihub:sessao-terminou', { detail: { motivo } }));
    }
  }catch(e){ /* sem janela (teste no node): ninguém para avisar */ }
}

/* ── DUAS ABAS, UMA SESSÃO ───────────────────────────────────────────────
   O dono deixa Pedidos aberto numa aba e abre outra para mexer no cardápio.
   As duas dividem a sessão guardada. Antes, cada uma renovava com o refresh
   que tinha NA MEMÓRIA: a primeira renovava e guardava o par novo; a segunda,
   minutos depois, mandava o refresh velho, que o Supabase já tinha trocado.
   Refresh repetido é tratado como roubado: o Supabase derruba a sessão
   inteira, e as duas abas caíam juntas.

   Agora a aba acompanha o que a outra guardou (o evento `storage` só chega
   às OUTRAS abas, que é exatamente quem precisa saber). */
try{
  if(typeof global.addEventListener === 'function'){
    global.addEventListener('storage', e => {
      if(e.key !== CHAVE_SESSAO) return;
      const tinha = !!(sessao && sessao.token);
      try{ sessao = e.newValue ? JSON.parse(e.newValue) : null; }catch(_){ sessao = null; }
      if(tinha && !(sessao && sessao.token)) avisarFimDaSessao(motivoDoFim() === 'saiu' ? 'outra_aba' : 'recusada');
    });
  }
}catch(e){ /* sem janela: nada a acompanhar */ }

/* ── OS DOIS CABEÇALHOS, E POR QUE ELES NÃO SÃO A MESMA COISA ─────────────
   `apikey` diz QUAL PROJETO é. Vai em toda requisição, sempre.
   `Authorization` diz QUEM É A PESSOA. Só existe depois do login.

   A primeira versão mandava a chave do projeto nos dois quando não havia
   sessão — `Authorization: Bearer <chave>`. Funcionava porque a chave antiga
   (`anon`) era um JWT, e o PostgREST lia dela o papel `anon`.

   O Supabase trocou o formato: a chave nova é `sb_publishable_...`, que não é
   JWT. Mandada no `Authorization`, a plataforma tenta interpretar como token
   e RECUSA. Existe uma exceção — vale se o valor for idêntico ao do `apikey`
   — mas depender de exceção é escolher o caminho que quebra primeiro.

   Sem `Authorization`, o PostgREST resolve o papel pelo `apikey` e roda como
   `anon`, que é justamente o que a vitrine pública precisa: a cliente abre o
   link do restaurante sem ter conta nenhuma. Com token, vira `authenticated` e o
   RLS aplica as regras daquela pessoa.

   Assim funciona com os dois formatos de chave, o velho e o novo.
   ──────────────────────────────────────────────────────────────────────── */
function cabecalhos(extra){
  const h = {
    'apikey': cfg.chave,
    'Content-Type': 'application/json',
  };
  if(sessao && sessao.token) h['Authorization'] = 'Bearer ' + sessao.token;
  return Object.assign(h, extra || {});
}

/* Erro do PostgREST vem em JSON com `message`, `details` e `hint`. Mostrar
   só "400 Bad Request" faz perder justamente a frase que explica o que
   aconteceu — inclusive as mensagens que os gatilhos do banco escrevem.

   ⚠ E A PARTE DE CONTAS NÃO USA `message`.

   O GoTrue — o serviço de login do Supabase — responde assim:

       { "code": 400, "error_code": "invalid_credentials",
         "msg": "Invalid login credentials" }

   O campo é `msg`. Nós líamos `message`, `error_description` e `error`; os
   três ausentes, sobrava o `status + ' ' + statusText`. E em HTTP/2 não
   existe frase de status: `statusText` vem VAZIO. Então a tela de login
   mostrava, para uma senha errada, literalmente:

       Não consegui entrar: 400

   Um número no lugar de "e-mail ou senha não conferem" é a pessoa sem saber
   se errou a senha, se a conta sumiu ou se o sistema caiu — e sem nada para
   fazer a seguir. A bancada devolvia a forma ANTIGA (`error_description`),
   que nós líamos, então a suíte inteira ficava verde por cima do defeito.

   `codigo` sobe junto com a mensagem porque `error_code` é estável e é a
   mesma palavra em toda versão; traduzir por ele é mais firme do que casar
   o texto em inglês, que muda. Em `code` o PostgREST manda o SQLSTATE
   (texto) e o GoTrue manda o status HTTP (número) — daí o teste de tipo. */
async function conferir(resp){
  if(resp.ok) return resp;

  const cru = await resp.text().catch(() => '');
  let corpo = null;
  try{ corpo = cru ? JSON.parse(cru) : null; }catch(e){ /* não era JSON */ }

  let msg = '';
  if(corpo){
    msg = corpo.msg || corpo.message || corpo.error_description || corpo.error || '';
    if(corpo.hint)               msg += (msg ? ' · ' : '') + corpo.hint;
    if(corpo.details && !msg)    msg  = '(' + corpo.details + ')';
  }else if(cru && cru.length <= 300){
    // Página de erro de proxy, texto solto: feio, mas informa mais que o número.
    msg = cru.trim();
  }
  // Sem frase nenhuma, o mínimo é dizer que o erro é de HTTP, e qual.
  if(!msg) msg = ('HTTP ' + resp.status + ' ' + (resp.statusText || '')).trim();

  /* ── O BANCO ATRASADO EM RELAÇÃO À TELA ─────────────────────────────────
     A tela se atualiza sozinha: é uma página, e o navegador busca a versão
     nova. O banco não — ele só muda quando alguém cola SQL no painel do
     Supabase. Entre uma coisa e outra existe uma janela, de horas ou de
     semanas, em que a tela chama uma função que o banco ainda não tem.

     O PostgREST responde isso com PGRST202 e uma frase escrita para quem
     programa: «Could not find the function public.relatorio(p_ate, p_de,
     p_salao) in the schema cache». Foi exatamente o que apareceu na tela de
     Relatórios de um restaurante de verdade. Para a dona do restaurante essa frase não
     quer dizer nada, e o pior: não diz o que fazer.

     PGRST204 é a mesma história com coluna em vez de função — a tela grava
     um campo que o banco ainda não tem. PGRST205, com tabela inteira: foi o
     caso das regras de preço, que a tela passou a salvar num banco que só
     ganha a tabela quando o 33 for colado. Sem este código aqui, a dona lia
     «Could not find the table 'public.precos_regras' in the schema cache».

     Traduzir aqui, e não em cada tela, porque o problema não é da tela: é
     do banco, e vale para todas elas igual. */
  const CODIGO = (corpo && typeof corpo.code === 'string') ? corpo.code : '';
  if(CODIGO === 'PGRST202' || CODIGO === 'PGRST204' || CODIGO === 'PGRST205'){
    const oque = { PGRST202: 'função', PGRST204: 'coluna',
                   PGRST205: 'tabela' }[CODIGO];
    /* O nome cru ajuda quem for consertar, e não atrapalha quem não for.

       As duas frases nomeiam a peça de jeitos diferentes: a de função traz
       «public.relatorio(...)», a de coluna traz «Could not find the 'x'
       column of 'y'». Um padrão só pegaria metade dos casos, e a metade que
       escapasse cairia na frase genérica — que ainda serve, mas manda quem
       for consertar procurar sozinho o que já estava escrito ali. */
    const nome = (msg.match(/public\.([a-z_0-9]+)/) ||
                  msg.match(/'([a-z_0-9]+)' column/) || [])[1] || '';
    msg = 'Esta parte do sistema ainda não foi instalada no seu banco'
        + (nome ? ' (' + oque + ' ' + nome + ')' : '')
        + '. Abra o Supabase, vá em SQL Editor e cole o arquivo '
        + 'supabase/98_modulos.sql inteiro. Pode colar mais de uma vez '
        + 'sem medo.';
  }

  const erro = new Error(msg);
  erro.status = resp.status;
  erro.codigo = (corpo && (corpo.error_code ||
    (typeof corpo.code === 'string' ? corpo.code : ''))) || '';
  throw erro;
}

/* ═══════════════════════════════════════════════════════════════════════════
   A SESSÃO PRECISA SER RENOVADA — E NÃO ERA

   O token de acesso do Supabase vale UMA HORA. Junto dele vem um
   `refresh_token`, que existe para trocar o token vencido por um novo sem
   pedir a senha de novo. Nós guardávamos esse refresh desde o primeiro dia e
   NUNCA o usávamos.

   O que isso fazia, uma hora depois do login:

     · toda requisição ao banco voltava 401 (`PGRST301`, "JWT expired");
     · o `baixar()` tratava 401 como "esta pessoa não alcança esta tabela —
       é o RLS funcionando" e devolvia lista vazia;
     · o painel abria inteiro, bonito, e dizia "Nenhum restaurante nesta conta"
       para quem tem restaurante, agenda, clientes e caixa lá dentro.

   Nenhum teste pegava porque na bancada o token não vencia nunca. Foi
   preciso fazê-lo vencer lá (e ganhar a porta `/_expirar`) para o defeito
   aparecer em segundos em vez de em uma hora.

   `renovando` guarda a promessa em curso: o painel dispara umas quinze
   requisições na abertura, e sem isso as quinze pediriam renovação ao mesmo
   tempo. O refresh do Supabase é de uso único — a primeira renovação
   funcionaria e as outras quatorze derrubariam a sessão.
   ═══════════════════════════════════════════════════════════════════════════ */
let renovando = null;

function quandoVence(r){
  if(r && r.expires_at) return Number(r.expires_at) * 1000;
  return Date.now() + (Number((r && r.expires_in) || 3600) * 1000);
}

// Um minuto de folga: renovar em cima da hora perde a corrida com a rede.
function perto_de_vencer(){
  return !!(sessao && sessao.expiraEm && Date.now() > sessao.expiraEm - 60000);
}

async function renovarSessao(){
  if(!sessao || !sessao.refresh) return false;
  if(renovando) return renovando;
  // Outra aba já renovou? Então o par bom é o guardado, e o da memória está
  // gasto. Usá-lo derrubaria a sessão das duas (ver "DUAS ABAS").
  // "Outra" sessão quer dizer token E refresh diferentes: o mesmo token com
  // outro refresh não é renovação de ninguém, é só um par que não serve.
  const outraSessao = x => !!(x && x.token && x.refresh
    && x.token !== sessao.token && x.refresh !== sessao.refresh);
  const guardada = sessaoGuardada();
  if(outraSessao(guardada)){
    sessao = guardada;
    if(!perto_de_vencer()) return true;
  }
  const usado = sessao.refresh;
  renovando = (async () => {
    try{
      const r = await auth('token?grant_type=refresh_token',
                           { refresh_token: usado });
      guardarSessao({ token: r.access_token, refresh: r.refresh_token,
        usuarioId: (r.user && r.user.id) || (sessao && sessao.usuarioId) || null,
        expiraEm: quandoVence(r) });
      return true;
    }catch(e){
      /* ⚠ SÓ SE O SERVIDOR RECUSOU. Sem internet o `fetch` nem chega lá, e
         apagar a sessão aqui deslogava quem só abriu o painel sem sinal depois
         de uma hora parado — e sem sinal ela nem consegue entrar de novo. A
         sessão fica, e a próxima tentativa com rede renova. */
      if(!(e && e.status >= 400 && e.status < 500)){
        console.info('[dados] renovação adiada (sem resposta do servidor): ' + e.message);
        return false;
      }
      /* Refresh recusado é a sessão acabando de verdade — passou do prazo, ou
         a pessoa saiu noutro aparelho. Apagar é o certo: guardada, ela faria
         cada tela seguinte tentar e falhar de novo, calada. */
      /* Mas antes de apagar: se outra aba renovou enquanto esta tentava, o
         refresh recusado era só o velho. A sessão está viva, guardada. */
      const agora = sessaoGuardada();
      if(outraSessao(agora)){
        sessao = agora;
        return true;
      }
      console.info('[dados] a sessão terminou: ' + e.message);
      marcarFim('recusada');
      guardarSessao(null);
      avisarFimDaSessao('recusada');
      return false;
    }finally{ renovando = null; }
  })();
  return renovando;
}

/* Faz a requisição com a sessão viva: renova ANTES se está no fim, e renova
   DEPOIS se o servidor recusou por token vencido. Uma tentativa a mais, só
   uma — repetir sem limite transformaria uma sessão morta em laço infinito. */
async function comSessaoViva(tentar){
  if(sessao && sessao.token && perto_de_vencer()) await renovarSessao();
  let resp = await tentar();
  if(resp.status === 401 && sessao && sessao.refresh){
    if(await renovarSessao()) resp = await tentar();
  }
  return resp;
}

async function rest(caminho, opcoes){
  // ⚠ Os cabeçalhos são montados DEPOIS da cópia das opções, de propósito.
  //
  // A primeira versão fazia `Object.assign({headers: cabecalhos(...)}, opcoes)`
  // — e quando a chamada trazia o próprio `headers` (o `Prefer` do insert),
  // ele substituía o objeto inteiro em vez de somar. Resultado: a requisição
  // saía SEM o Authorization, o banco tratava o dono como visitante anônimo
  // e devolvia "permission denied".
  //
  // O erro só aparecia na gravação, nunca na leitura, e a mensagem apontava
  // para permissão de tabela — o lugar errado. Quem pegou foi o teste contra
  // um Postgres de verdade (tests/nuvem.test.mjs).
  //
  // E são montados A CADA TENTATIVA: depois de renovar a sessão, o token é
  // outro. Reaproveitar o objeto de cabeçalhos mandaria o token vencido de
  // novo, e a renovação não teria servido para nada.
  const o = Object.assign({}, opcoes || {});
  const extras = o.headers;
  const tentar = () => fetch(cfg.url + '/rest/v1/' + caminho,
    Object.assign({}, o, { headers: cabecalhos(extras) }));

  const resp = await comSessaoViva(tentar);
  await conferir(resp);
  const txt = await resp.text();
  return txt ? JSON.parse(txt) : null;
}

async function auth(caminho, corpo, metodo){
  // Mesma regra do `cabecalhos()` logo acima: a chave do projeto só no
  // `apikey`, e o `Authorization` só quando há uma pessoa logada. Entrar e
  // criar conta acontecem JUSTAMENTE quando não há — mandar a chave ali
  // faria o login falhar antes de tentar.
  const h = { 'apikey': cfg.chave, 'Content-Type': 'application/json' };
  if(sessao && sessao.token) h['Authorization'] = 'Bearer ' + sessao.token;
  const resp = await fetch(cfg.url + '/auth/v1/' + caminho, {
    method: metodo || 'POST',
    headers: h,
    body: corpo ? JSON.stringify(corpo) : undefined,
  });
  await conferir(resp);
  const txt = await resp.text();
  return txt ? JSON.parse(txt) : null;
}

/* ── As operações que as telas usam ──────────────────────────────────── */

const Nuvem = {
  modo: 'nuvem',

  // ── Autenticação ──
  /* `volta`: para onde o link de confirmação do e-mail devolve a pessoa.
     Sem ele, vale o "Site URL" do projeto — que é o painel. A cliente que
     cria conta no link do restaurante tem que voltar para o link do restaurante. */
  async criarConta({ email, senha, nome, telefone, nascimento, volta }){
    const r = await auth('signup' + (volta ? '?redirect_to=' + encodeURIComponent(volta) : ''),
      { email, password: senha,
        data: Object.assign({ nome, telefone }, nascimento ? { nascimento } : {}) });
    if(r.access_token){
      guardarSessao({ token: r.access_token, refresh: r.refresh_token,
                      usuarioId: r.user && r.user.id, expiraEm: quandoVence(r) });
    }
    return r;
  },

  async entrar({ email, senha }){
    const r = await auth('token?grant_type=password', { email, password: senha });
    guardarSessao({ token: r.access_token, refresh: r.refresh_token,
                    usuarioId: r.user && r.user.id, expiraEm: quandoVence(r) });
    return r;
  },

  /* ── O E-MAIL DE CONFIRMAÇÃO, DE NOVO ───────────────────────────────────
     Quando o projeto exige confirmação, a conta nasce e não entra: o login
     devolve `email_not_confirmed`. Sem um jeito de reenviar, a única saída
     é achar uma mensagem de dias atrás — ou criar outra conta, que esbarra
     em "e-mail já cadastrado". É um beco, e a porta custa quatro linhas.

     `redirect_to` precisa estar nas Redirect URLs do projeto, igual ao de
     recuperar senha. E aqui também não dizemos se o e-mail existe. */
  async reenviarConfirmacao(email, destino){
    const volta = destino || new URL('entrar.html', location.href).href;
    await auth('resend?redirect_to=' + encodeURIComponent(volta),
               { type: 'signup', email, gotrue_meta_security: {} });
    return { redirect: volta };
  },

  /* ── ENTRAR COM O GOOGLE ─────────────────────────────────────────────
     O endereço do Supabase Auth que leva ao Google e volta para `volta` com
     a sessão no #fragmento — o mesmo caminho da confirmação de e-mail, que
     as telas já leem (`entrarComToken`). O Client ID e o Client Secret do
     Google ficam no painel do Supabase: nada disso passa pelo navegador.

     `volta` precisa estar nas Redirect URLs do projeto, como as outras. */
  urlDoGoogle(volta){
    return cfg.url + '/auth/v1/authorize?provider=google&redirect_to='
      + encodeURIComponent(volta || location.href);
  },

  /* O botão só aparece com o Google LIGADO no painel do Supabase. Antes
     disso, clicar daria a página de erro do Supabase ("provider is not
     enabled") — um botão que quebra. Quem diz é o próprio Supabase, no
     endereço público /auth/v1/settings (o mesmo que o painel dele usa):
     ligou lá, o botão aparece aqui, sem publicar nada. Na dúvida (sem rede,
     resposta estranha), não mostra: e-mail e senha continuam ali. */
  async googleLigado(){
    if(googleLigadoMemo) return googleLigadoMemo;
    googleLigadoMemo = (async () => {
      try{
        const r = await fetch(cfg.url + '/auth/v1/settings', { headers: { 'apikey': cfg.chave } });
        if(!r.ok) return false;
        const j = await r.json();
        return !!(j && j.external && j.external.google === true);
      }catch(_){ return false; }
    })();
    return googleLigadoMemo;
  },

  /* A sessão que chega pelo #fragmento de um link de e-mail (confirmação de
     cadastro). Guardar é tudo o que falta: quem criou o token foi o próprio
     Supabase, ao validar o link — ele JÁ é uma sessão. */
  entrarComToken({ token, refresh, usuarioId }){
    guardarSessao({ token, refresh: refresh || null, usuarioId: usuarioId || null });
  },

  // Código no WhatsApp: quem gera, valida e expira é o Supabase Auth. A
  // entrega passa pelo Send SMS Hook, que chama a Edge Function. Nada disso
  // acontece aqui — é justamente o ponto: o navegador nunca vê o código.
  /* ── ESQUECI MINHA SENHA ────────────────────────────────────────────
     O Supabase manda o e-mail; nós só pedimos. O `redirect_to` é para onde
     o link do e-mail devolve a pessoa, e ele PRECISA estar na lista de
     "Redirect URLs" do projeto — fora dela o Supabase manda para a home e a
     pessoa clica no link, chega no lugar certo sem o token, e conclui que o
     sistema está quebrado.

     Nunca dizemos se o e-mail existe. Uma tela que responde "não achamos
     esse e-mail" é um verificador de contas de graça para quem quiser saber
     quem usa o sistema — e este é o mesmo motivo de o Supabase também
     responder 200 para endereço que não existe. */
  /* ⚠ `redirect_to` vai na QUERY, não no corpo. Estava sendo calculado e
     NÃO ENVIADO — o comentário acima dizia para onde o link devolvia a
     pessoa, e o Supabase nunca ficou sabendo. Sem ele o link do e-mail cai
     no "Site URL" do projeto: a raiz do site, ou `localhost:3000` num
     projeto recém-criado. Ou seja, a pessoa clica no link, chega numa
     página que não tem nada a ver, e "esqueci minha senha" simplesmente não
     funciona — sem erro nenhum, que é o pior jeito de não funcionar. */
  /* `depois`: para onde a tela de senha nova manda a pessoa depois de
     trocar. Sem ele, o painel; a cliente do link volta para o link (a
     nova-senha.html só aceita um endereço do próprio site — ver lá). */
  async pedirNovaSenha(email, depois){
    const pagina = new URL('nova-senha.html', location.href);
    if(depois) pagina.searchParams.set('volta', depois);
    const volta = pagina.href;
    await auth('recover?redirect_to=' + encodeURIComponent(volta),
               { email, gotrue_meta_security: {} });
    return { redirect: volta };
  },

  /* ── O LINK QUE ANTIVÍRUS NÃO GASTA ─────────────────────────────────────
     O link padrão do e-mail é gasto no PRIMEIRO acesso: quem chega depois
     leva "link inválido ou vencido". E o primeiro acesso nem sempre é da
     pessoa — antivírus e leitores de e-mail (Outlook, Hotmail) visitam os
     links para conferir se são seguros, e gastam o link antes dela.

     Com o modelo de e-mail que usa `{{ .TokenHash }}` (ver o README), o
     link só leva o código até a nova-senha.html, e ele é gasto AQUI, quando
     ela toca em Salvar. Abrir o link, ou um robô abri-lo, não gasta nada.

     `fetch` direto, e não o `auth()`: este pedido não pode levar a sessão
     velha que por acaso esteja guardada no aparelho — quem prova quem é a
     pessoa aqui é o código do e-mail, e só ele. */
  async abrirLinkDeSenha(tokenHash){
    const resp = await fetch(cfg.url + '/auth/v1/verify', {
      method: 'POST',
      headers: { 'apikey': cfg.chave, 'Content-Type': 'application/json' },
      body: JSON.stringify({ type: 'recovery', token_hash: tokenHash }),
    });
    await conferir(resp);
    const r = await resp.json().catch(() => null);
    if(!r || !r.access_token){
      const e = new Error('O link não trouxe sessão.');
      e.codigo = 'otp_expired';
      throw e;
    }
    return { token: r.access_token, refresh: r.refresh_token || null };
  },

  /* Troca a senha de quem chegou pelo link do e-mail. O token de recuperação
     vem no #fragmento da URL e já É uma sessão — por isso `guardarSessao()`
     antes: sem Authorization, o PUT em /user é recusado. */
  async trocarSenha({ token, refresh, senha }){
    if(token) guardarSessao({ token, refresh: refresh || null, usuarioId: null });
    const r = await auth('user', { password: senha }, 'PUT');
    if(r && r.id) guardarSessao({ token, refresh: refresh || null, usuarioId: r.id });
    return r;
  },

  /* ═════════════════════════════════════════════════════════════════════
     A CONTA DE QUEM ESTÁ LOGADO

     Devolve o e-mail com que a pessoa ENTRA. Não é o `perfis.email`: aquele
     é uma cópia, gravada pelo gatilho `perfil_ao_criar_conta` no dia do
     cadastro, e ele não acompanha uma troca feita depois no painel do
     Supabase. Aqui a resposta vem de quem decide — o `auth.users`.

     A diferença importa porque esta é a informação que a pessoa vai usar
     para entrar quando esquecer a senha. Mostrar uma cópia desatualizada é
     mandá-la tentar entrar com um endereço que não funciona mais.
     ═════════════════════════════════════════════════════════════════════ */
  async minhaConta(){
    const u = await auth('user', null, 'GET');
    return u ? { id: u.id, email: u.email || '', telefone: u.phone || '' } : null;
  },

  /* ═════════════════════════════════════════════════════════════════════
     TROCAR A PRÓPRIA SENHA, DE DENTRO DO PAINEL

     ⚠ A SENHA ATUAL É CONFERIDA PELO SERVIDOR, e não por nós.

     O `PUT /user { password }` do Supabase aceita a troca só com a sessão
     aberta — não pergunta a senha de antes. Numa recepção isso é um buraco
     real: basta o computador ficar destravado um minuto para alguém trocar
     a senha da dona e trancá-la para fora do próprio restaurante.

     A conferência aqui é um login de verdade (`grant_type=password`) com a
     senha digitada. Quem responde sim ou não é o Supabase, contando as
     tentativas e aplicando os limites dele. Não é validação de tela: uma
     validação de tela seria contornada por qualquer pessoa que abrisse o
     console, e o `PUT` continuaria passando.

     ⚠ E A SESSÃO NOVA É GUARDADA. O login devolve um par de tokens fresco;
     ignorá-lo deixaria o painel com o token velho e um refresh órfão do
     lado do servidor. Usar o novo também evita o caso chato de o token
     estar a segundos de vencer bem na hora da troca.
     ═════════════════════════════════════════════════════════════════════ */
  async trocarMinhaSenha({ atual, nova }){
    const eu = await this.minhaConta();
    if(!eu || !eu.email){
      const e = new Error('Esta conta não tem e-mail, então não dá para '
        + 'conferir a senha atual.');
      e.codigo = 'sem_email';
      throw e;
    }
    const r = await auth('token?grant_type=password',
                         { email: eu.email, password: atual });
    guardarSessao({ token: r.access_token, refresh: r.refresh_token,
                    usuarioId: (r.user && r.user.id) || eu.id,
                    expiraEm: quandoVence(r) });
    return auth('user', { password: nova }, 'PUT');
  },

  async pedirCodigo(telefone){
    return auth('otp', { phone: telefone, create_user: true });
  },

  async conferirCodigo(telefone, codigo){
    const r = await auth('verify', { type: 'sms', phone: telefone, token: codigo });
    guardarSessao({ token: r.access_token, refresh: r.refresh_token,
                    usuarioId: r.user && r.user.id, expiraEm: quandoVence(r) });
    return r;
  },

  /* ⚠ SAIR DESTE APARELHO, NÃO DE TODOS. O `/logout` do Supabase, sem
     dizer o alcance, encerra TODAS as sessões da conta. O dono saía do painel
     no celular e, até uma hora depois, o computador do balcão com Pedidos
     aberto perdia o acesso no meio do expediente: o token de lá vencia, a
     renovação era recusada, e a tela passava a mostrar "permission denied".
     `scope=local` encerra só esta sessão, no servidor também. */
  async sair(){
    try{ await auth('logout?scope=local', {}); }catch(e){ /* token já morto, tudo bem */ }
    fimAvisado = true;   // saiu porque quis: não é "a sessão terminou"
    marcarFim('saiu');
    guardarSessao(null);
  },

  sessao(){ return sessao; },

  // ── Leitura ──
  async lista(tabela, filtro, ordem){
    const q = new URLSearchParams();
    q.set('select', '*');
    for(const k of Object.keys(filtro || {})){
      const mapa = COLUNAS[tabela] || {};
      q.set(mapa[k] || k, 'eq.' + filtro[k]);
    }
    if(ordem) q.set('order', ordem);
    const linhas = await rest(tabela + '?' + q.toString());
    return (linhas || []).map(l => paraTela(tabela, l));
  },

  async inserir(tabela, obj){
    const linhas = await rest(tabela, {
      method: 'POST',
      headers: { 'Prefer': 'return=representation' },
      body: JSON.stringify(paraBanco(tabela, obj)),
    });
    return linhas && linhas[0] ? paraTela(tabela, linhas[0]) : null;
  },

  async atualizar(tabela, id, mudancas){
    const chave = tabela === 'assinaturas' ? 'salao_id' : 'id';
    const linhas = await rest(tabela + '?' + chave + '=eq.' + id, {
      method: 'PATCH',
      headers: { 'Prefer': 'return=representation' },
      body: JSON.stringify(paraBanco(tabela, mudancas)),
    });
    return linhas && linhas[0] ? paraTela(tabela, linhas[0]) : null;
  },

  async apagar(tabela, id){
    await rest(tabela + '?id=eq.' + id, { method: 'DELETE' });
  },

  async chamar(funcao, argumentos){
    return rest('rpc/' + funcao, {
      method: 'POST', body: JSON.stringify(argumentos || {}) });
  },

  /* ── FUNÇÃO DE BORDA ──────────────────────────────────────────────────────
     `chamar()` fala com o PostgREST: função dentro do banco, que só enxerga o
     banco. Isto aqui fala com uma função de borda (Deno), que roda num
     servidor e é o único lugar do sistema que enxerga credencial de terceiro
     — o token do Mercado Pago, o do WhatsApp.

     É por isso que existe como caminho separado, e não como mais uma linha do
     `chamar()`: o que passa por aqui sai do banco. E é por isso que manda o
     token da SESSÃO no `Authorization` — a borda não confia no que o corpo
     diz sobre quem está pedindo; ela verifica o token contra o próprio
     Supabase e usa o uuid que voltar de lá.

     O erro vem de `{ erro }`, e é ele que chega na tela. A borda nunca
     devolve a mensagem crua do Mercado Pago: ela ecoa parte do pedido, e o
     pedido carrega e-mail de quem está pagando.
     ─────────────────────────────────────────────────────────────────────── */
  async borda(nome, corpo){
    if(!LIGADO) throw new Error('Sem servidor configurado.');
    if(!sessao || !sessao.token) throw new Error('Faça login de novo.');
    const base = (window.PEDIHUB.url || '').replace(/\/+$/, '');
    /* ⚠ PELO `comSessaoViva()`, COMO O BANCO E O STORAGE.

       "Assinar com Pix" dava erro no primeiro clique e funcionava no
       segundo. Era a sessão: o token vale uma hora, e esta era a única porta
       que mandava o token do jeito que estava, sem renovar. Painel aberto há
       mais de uma hora → a borda recusava ("Faça login de novo.", 401) → a
       janela mostrava "Não consegui abrir a cobrança". Enquanto isso,
       qualquer leitura do painel renovava a sessão pelo caminho certo — e o
       segundo clique já saía com o token novo.

       Agora renova antes se está no fim, e renova e tenta UMA vez de novo se
       a borda recusar por sessão. O token é lido a cada tentativa: reusar o
       cabeçalho montado antes mandaria o vencido outra vez. Repetir o pedido
       é seguro: a cobrança aberta é reaproveitada no banco, e o Mercado
       Pago recebe a mesma chave de idempotência (o id da cobrança). */
    const tentar = () => fetch(base + '/functions/v1/' + nome, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        apikey: window.PEDIHUB.chave,
        Authorization: 'Bearer ' + ((sessao && sessao.token) || ''),
      },
      body: JSON.stringify(corpo || {}),
    });
    let r;
    try{
      r = await comSessaoViva(tentar);
    }catch(e){
      // Rede caiu, ou a função nem existe ainda. As duas coisas são "tente de
      // novo", e nenhuma delas é culpa de quem clicou.
      throw new Error('Não consegui falar com o servidor. Tente de novo.');
    }
    const dados = await r.json().catch(() => ({}));
    if(!r.ok){
      const erro = new Error(dados.erro || dados.message || dados.msg || ('Falhou (' + r.status + ')'));
      erro.status = r.status;
      throw erro;
    }
    return dados;
  },

  /* ── A BORDA PÚBLICA (81): o link da cliente, sem login ───────────────
     O Pix online do pedido. Sem `Authorization`: a cliente não tem sessão,
     e a chave pública vai só no `apikey` (no `Authorization` a plataforma a
     recusaria, como diz a bancada). A porta da função é o token do pedido. */
  async bordaPublica(nome, corpo){
    if(!LIGADO) throw new Error('Sem servidor configurado.');
    const base = (window.PEDIHUB.url || '').replace(/\/+$/, '');
    let r;
    try{
      r = await fetch(base + '/functions/v1/' + nome, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', apikey: window.PEDIHUB.chave },
        body: JSON.stringify(corpo || {}),
      });
    }catch(e){ throw new Error('Não consegui falar com o servidor. Tente de novo.'); }
    const dados = await r.json().catch(() => ({}));
    if(!r.ok){
      const erro = new Error(dados.erro || dados.message || ('Falhou (' + r.status + ')'));
      erro.status = r.status;
      throw erro;
    }
    return dados;
  },

  /* ── A vitrine, que abre sem login ────────────────────────────────────
     Antes isto lia a vista `saloes_publicos` filtrando pelo apelido. Lia bem,
     e vazava do lado que ninguém olha: quem tirasse o filtro recebia TODOS os
     restaurantes da plataforma, com nome, endereço e WhatsApp. Não é dado de
     cliente — é a lista de clientes DO NEGÓCIO, entregue numa requisição a
     qualquer concorrente com a chave publicável, que fica à vista no código
     da página de propósito.

     Agora é uma função que só responde a quem já sabe o apelido. E vem tudo
     de uma vez — restaurante, serviços e profissionais — em vez de três idas ao
     servidor: no 3G da cliente, é a diferença entre abrir e demorar.
     ──────────────────────────────────────────────────────────────────── */
  async vitrine(slug){
    const r = await rest('rpc/vitrine', {
      method: 'POST', body: JSON.stringify({ p_slug: slug }) });
    // Função que devolve escalar vem crua; a de conjunto vem em lista.
    const v = Array.isArray(r) ? r[0] : r;
    return v && v.salao ? v : null;
  },

  /* ── A FICHA DE CADA SERVIÇO (62_ficha_servico.sql) ─────────────────────
     O que é, o que está incluso, as dúvidas: o texto que o dono escreveu para
     a cliente ler. Vem à parte da vitrine, num objeto { id do serviço: ficha },
     e só dos serviços que o link já mostra. Banco que ainda não recebeu o 62
     responde erro — e a página segue sem fichas, como era antes. */
  async fichasDosServicos(slug){
    const r = await rest('rpc/fichas_dos_servicos', {
      method: 'POST', body: JSON.stringify({ p_slug: slug }) });
    const v = Array.isArray(r) ? r[0] : r;
    return v && typeof v === 'object' && !Array.isArray(v) ? v : {};
  },

  /* As dúvidas frequentes da casa (63_duvidas_casa.sql): [{p, r}]. Vem num
     objeto { duvidas: [...] } para não se confundir com "uma linha por
     resultado"; aqui sai só a lista. */
  async duvidasDaCasa(slug){
    const r = await rest('rpc/duvidas_da_casa', {
      method: 'POST', body: JSON.stringify({ p_slug: slug }) });
    const v = Array.isArray(r) ? r[0] : r;
    return v && Array.isArray(v.duvidas) ? v.duvidas : [];
  },

  /* ── O FUSO DO RESTAURANTE, AGORA (58_fuso.sql) ───────────────────────────────
     Uma coluna de uma linha. O painel pergunta a cada sincronização porque
     ele ESCREVE os horários com o fuso que tem na memória ('14:00 America/
     Sao_Paulo'): se o dono trocou o fuso em outro aparelho, a tela aberta
     aqui passaria a gravar com uma hora de erro sem ninguém notar. Com a
     resposta diferente da memória, a tela se recarrega inteira.
     Nulo = não deu para saber (sem acesso à linha); a tela segue como está. */
  async fusoDoSalao(id){
    const r = await rest('saloes?id=eq.' + encodeURIComponent(id) + '&select=fuso');
    return (Array.isArray(r) && r[0] && r[0].fuso) || null;
  },

  /* ── O QUE É DELA ─────────────────────────────────────────────────────
     Marcar devolve um SEGREDO daquela marcação, e é ele que abre "meus
     horários", cancelar e a lista de espera. Quem tem o segredo é quem
     marcou — ninguém mais o viu passar.

     Os segredos ficam no navegador, e por isso a lista é por APARELHO. É uma
     limitação honesta: quem marcou no computador do trabalho precisa do link
     para cancelar do celular. No dia em que houver SMS, ela cai. */
  /* ── UMA ARMADILHA DO POSTGREST ────────────────────────────────────────
     Função que devolve escalar vem CRUA, sem linha em volta. Estas devolvem
     um array jsonb, então a resposta JÁ É a lista.

     A primeira versão fazia `Array.isArray(r) ? r[0] : r`, copiado do
     `vitrine()` — que devolve um OBJETO e por isso precisa desembrulhar.
     Aqui isso pegava a primeira marcação e chamava de lista: a tela dizia
     "nenhum horário" para quem tinha acabado de marcar. O mesmo padrão, o
     resultado oposto, porque o tipo por dentro é outro. */
  async meusAgendamentos(tokens){
    return listaJsonb(await rest('rpc/meus_agendamentos', {
      method: 'POST', body: JSON.stringify({ p_tokens: tokens || [] }) }));
  },
  async cancelarAgendamento(token){
    return rest('rpc/cancelar_agendamento', {
      method: 'POST', body: JSON.stringify({ p_token: token }) });
  },
  async entrarNaFila(dados){
    // Esta devolve um OBJETO jsonb, e aí sim o desembrulho faz sentido.
    const r = await rest('rpc/entrar_na_fila', {
      method: 'POST', body: JSON.stringify(dados) });
    return (Array.isArray(r) ? r[0] : r) || {};
  },
  async minhaFila(tokens){
    return listaJsonb(await rest('rpc/minha_fila', {
      method: 'POST', body: JSON.stringify({ p_tokens: tokens || [] }) }));
  },
  async sairDaFila(token){
    return rest('rpc/sair_da_fila', {
      method: 'POST', body: JSON.stringify({ p_token: token }) });
  },

  // Compatibilidade: quem só quer o restaurante continua chamando isto.
  async salaoPorSlug(slug){
    const v = await this.vitrine(slug);
    return v ? v.salao : null;
  },
};

/* ── Modo demonstração ───────────────────────────────────────────────────
   Mesma API, guardando no navegador. Existe para o sistema poder ser
   conhecido sem instalar nada — e para o dia em que o Supabase estiver fora
   do ar durante uma apresentação.
   ──────────────────────────────────────────────────────────────────────── */
const CHAVE_DEMO = 'pedihub.demo.v1';

function lerDemo(){
  try{
    const cru = localStorage.getItem(CHAVE_DEMO);
    return cru ? JSON.parse(cru) : {};
  }catch(e){
    console.error('[dados] dados de demonstração corrompidos:', e);
    return {};
  }
}
function gravarDemo(d){
  try{ localStorage.setItem(CHAVE_DEMO, JSON.stringify(d)); }
  catch(e){ console.error('[dados] não consegui gravar:', e); throw e; }
}
/* ── IDENTIFICADOR NOVO, VÁLIDO NOS DOIS MUNDOS ───────────────────────────
   Isto era `'x' + Math.random().toString(36).slice(2,10)` — algo como
   "xxe7qkwou". No navegador funciona: é só uma chave de objeto. No Postgres,
   não: as colunas `id` são `uuid`, e o que voltava era

       clientes: invalid input syntax for type uuid: "xxe7qkwou"

   Quer dizer que NADA criado pelo painel — cliente, serviço, agendamento,
   comanda, profissional, jornada — conseguia ser gravado no banco. A tela
   mostrava a linha, o `subir()` era recusado, e o aviso dizia a verdade que
   ninguém quer ler: "o que está na tela ainda não foi gravado".

   Nenhum teste pegou porque todos abrem o painel em `?demo=1`, e lá o id vive
   no localStorage, onde qualquer texto serve. É a terceira vez que o defeito
   mora exatamente no modo que os testes não visitavam.

   UUID de verdade resolve dos dois lados: o Postgres aceita, e para o
   localStorage continua sendo só um texto único. Não dá para deixar o banco
   gerar (`gen_random_uuid()`), porque a tela usa o id no mesmo instante em
   que cria a linha — `clienteId: cli.id` acontece antes de qualquer viagem
   até o servidor.
   ──────────────────────────────────────────────────────────────────────── */
function novoId(){
  // Caminho normal em https e em localhost.
  try{
    if(typeof crypto !== 'undefined' && crypto.randomUUID) return crypto.randomUUID();
  }catch(e){}

  // `crypto.randomUUID` exige contexto seguro, e as cópias avulsas de dist/
  // abrem em file://. Aqui o mesmo formato, montado à mão.
  try{
    if(typeof crypto !== 'undefined' && crypto.getRandomValues){
      const b = crypto.getRandomValues(new Uint8Array(16));
      b[6] = (b[6] & 0x0f) | 0x40;        // versão 4
      b[8] = (b[8] & 0x3f) | 0x80;        // variante RFC 4122
      const h = [...b].map(x => x.toString(16).padStart(2, '0')).join('');
      return h.slice(0,8) + '-' + h.slice(8,12) + '-' + h.slice(12,16)
           + '-' + h.slice(16,20) + '-' + h.slice(20);
    }
  }catch(e){}

  // Último recurso, para navegador antigo. Colide muito menos do que os oito
  // caracteres de antes, e continua sendo um uuid válido para o Postgres.
  return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, c => {
    const r = Math.random() * 16 | 0;
    return (c === 'x' ? r : (r & 0x3 | 0x8)).toString(16);
  });
}

const Demo = {
  modo: 'demo',

  async criarConta({ nome, telefone, email }){
    const d = lerDemo();
    d.perfis = d.perfis || [];
    const p = { id: novoId(), nome, telefone, email };
    d.perfis.push(p); gravarDemo(d);
    guardarSessao({ token: null, usuarioId: p.id });
    return { user: { id: p.id } };
  },
  async entrar(){ throw new Error('Login por senha só existe no modo nuvem.'); },
  async pedirNovaSenha(){ throw new Error('Recuperação de senha só existe no modo nuvem.'); },
  async trocarSenha(){ throw new Error('Recuperação de senha só existe no modo nuvem.'); },
  async abrirLinkDeSenha(){ throw new Error('Recuperação de senha só existe no modo nuvem.'); },
  /* Na demonstração não existe conta nem servidor: o `bd` mora no navegador
     e qualquer pessoa que abra a página já está dentro. Devolver um e-mail
     de mentira aqui faria a tela prometer uma segurança que não existe. */
  async minhaConta(){ return null; },
  async trocarMinhaSenha(){
    throw new Error('Trocar senha só existe no modo nuvem, na demonstração '
      + 'não há conta nem servidor.');
  },
  async reenviarConfirmacao(){ throw new Error('Confirmação de e-mail só existe no modo nuvem.'); },
  entrarComToken(){ /* na demonstração não há token nem sessão */ },
  urlDoGoogle(){ return null; },
  async googleLigado(){ return false; },
  async pedirCodigo(){ return { demo: true }; },
  async conferirCodigo(telefone){
    const d = lerDemo();
    d.perfis = d.perfis || [];
    let p = d.perfis.find(x => x.telefone === telefone);
    if(!p){ p = { id: novoId(), nome: '', telefone }; d.perfis.push(p); gravarDemo(d); }
    guardarSessao({ token: null, usuarioId: p.id });
    return { user: { id: p.id } };
  },
  async sair(){ guardarSessao(null); },
  sessao(){ return sessao; },

  async lista(tabela, filtro){
    const d = lerDemo();
    let linhas = d[tabela] || [];
    for(const k of Object.keys(filtro || {})) linhas = linhas.filter(x => x[k] === filtro[k]);
    return linhas.slice();
  },
  async inserir(tabela, obj){
    const d = lerDemo();
    d[tabela] = d[tabela] || [];
    const novo = Object.assign({ id: obj.id || novoId() }, obj);
    d[tabela].push(novo); gravarDemo(d);
    return novo;
  },
  async atualizar(tabela, id, mudancas){
    const d = lerDemo();
    const chave = tabela === 'assinaturas' ? 'salaoId' : 'id';
    const alvo = (d[tabela] || []).find(x => x[chave] === id);
    if(alvo) Object.assign(alvo, mudancas);
    gravarDemo(d);
    return alvo || null;
  },
  async apagar(tabela, id){
    const d = lerDemo();
    d[tabela] = (d[tabela] || []).filter(x => x.id !== id);
    gravarDemo(d);
  },
  async chamar(funcao, args){
    // As funções do banco não existem aqui; as telas têm a versão de tela.
    console.info('[dados] rpc "' + funcao + '" ignorada no modo demonstração.');
    return null;
  },
  async borda(nome, corpo){
    // Sem servidor não há Mercado Pago. A tela trata isto e explica.
    throw new Error('Na demonstração não há cobrança de verdade.');
  },
  async salaoPorSlug(slug){
    return (lerDemo().saloes || []).find(s => s.slug === slug) || null;
  },
  // A demonstração vive no relógio do aparelho: não há fuso para conferir.
  async fusoDoSalao(){ return null; },
};

/* ===========================================================================
   A PONTE — como as telas existentes falam com o banco sem serem reescritas
   ---------------------------------------------------------------------------
   As três telas trabalham com um objeto `bd` inteiro na memória e chamam
   `salvar()` quando algo muda. Reescrever isso para "uma chamada por
   alteração" seria mexer em cada botão dos três arquivos — muito risco para
   pouco ganho.

   Em vez disso: `baixar()` monta o `bd` a partir do banco, e `subir()`
   compara o `bd` de agora com o que foi baixado e grava só a diferença.
   As telas continuam iguais; quem sabe de banco é este arquivo.

   O que a comparação faz: linha nova (id que não existia) vira INSERT,
   linha diferente vira UPDATE só dos campos que mudaram, linha que sumiu
   vira DELETE. Campo calculado pelo banco (número da comanda, total,
   comissão) fica fora, porque escrever de volta o que o banco calculou é
   pedir divergência.
   =========================================================================== */

const TABELAS_SINCRONIZADAS = [
  'saloes','profissionais','servicos','servicos_profissionais',
  /* Depois de `servicos` e de `profissionais` pela chave estrangeira: a regra
     de preço aponta para os dois. Mesma razão de `agendamento_servicos` vir
     logo depois do agendamento. */
  'precos_regras',
  /* Depois de `servicos` pela chave estrangeira: o procedimento pode apontar
     para um serviço, e o serviço novo tem de chegar primeiro. */
  'procedimentos',
  'jornadas',
  'bloqueios','clientes',
  /* Logo depois de `clientes`, pela chave estrangeira: o lembrete aponta para
     a ficha, e a ficha nova tem de chegar primeiro. */
  'clientes_lembretes',
  'agendamentos',
  // Logo depois do pai, e não em qualquer lugar: a chave estrangeira exige
  // que o agendamento exista antes das linhas de serviço dele.
  'agendamento_servicos',
  'lista_espera','produtos',
  /* Logo depois de `produtos`, e pelo mesmo motivo de `agendamento_servicos`:
     a chave estrangeira exige que o produto exista antes da linha de comissão
     dele. Gravar um produto novo junto com a comissão de alguém, na mesma
     leva, falharia se esta linha viesse antes. */
  'produtos_profissionais',
  /* Os pacotes ANTES de `pacote_servicos` e `pacote_clientes`: as duas
     apontam para ele, e a chave estrangeira exige que o pai já esteja lá.
     Mesma razão de `agendamento_servicos` vir logo depois do agendamento. */
  'pacotes','pacote_servicos','pacote_clientes',
  /* Os cupons não apontam para nada sincronizado além do restaurante; quem aponta
     para eles é o agendamento (`cupom_id`), que só o banco preenche — na
     função `agendar`. Por isso a posição aqui não importa para a chave
     estrangeira, e sim para a leitura: ficam junto dos pacotes, que é onde o
     painel os mostra. */
  'cupons',
  /* `caixas` ANTES de `pagamentos`, e não é arrumação: o gatilho
     `tg_pagamento_caixa` procura o caixa aberto para carimbar o pagamento.
     Se o pagamento subisse primeiro, o caixa recém-aberto ainda não estaria
     no banco e o pagamento nasceria órfão de gaveta — sem erro nenhum, só
     faltando na conferência do fim do dia. */
  'caixas',
  'comandas','comanda_itens','pagamentos',
  // Depois de `caixas` pela chave estrangeira, e depois de `pagamentos`
  // porque o estorno aponta para um.
  'caixa_movimentos','estornos',
];

// Só leitura: quem manda nelas é a plataforma, não a tela.
const TABELAS_SO_LEITURA = ['planos','assinaturas','perfis','vinculos'];

function mesmaCoisa(a, b){
  return JSON.stringify(a) === JSON.stringify(b);
}

// O que mudou de `antes` para `agora`, campo a campo.
function diferenca(tabela, antes, agora){
  const soDaTela = SO_DA_TELA[tabela] || [];
  const d = {};
  for(const k of Object.keys(agora)){
    if(k === 'id') continue;
    /* Campo que só existe na tela não pode DECIDIR uma gravação. A jornada de
       um profissional mora aqui como `p.jornada` e no banco como linhas da
       tabela `jornadas`; mudá-la marcava o profissional como "diferente", e o
       update que saía disso ficava vazio depois de o `paraBanco()` remover o
       campo — um PATCH sem nada para mudar, recusado pelo servidor. */
    if(soDaTela.includes(k)) continue;
    if(!mesmaCoisa(antes[k], agora[k])) d[k] = agora[k];
  }
  return d;
}

/* ── UMA TABELA, SEM DERRUBAR AS OUTRAS ───────────────────────────────────
   Tabela que esta pessoa não alcança não é erro: é o RLS funcionando, e
   seguir com lista vazia é o certo. Mas "não alcança" e "a pergunta estava
   malfeita" chegavam com a mesma cara, e foi assim que quatro 400 passaram
   anos parecendo permissão. Agora o segundo caso grita — porque é defeito
   nosso, e some se ninguém olhar. `falhas` é preenchido por referência para
   sobreviver ao `Promise.all` de baixo. */
/* O servidor não respondeu: sem internet, rede caindo, Supabase fora do ar.
   Erro de HTTP traz o `status` (o `conferir()` põe); o `fetch` que nem chegou
   lá não traz. 5xx também é "agora não", não "você não pode". */
const semResposta = e => !(e && e.status) || e.status >= 500;

async function buscarTabela(t, filtro, falhas){
  try{
    return await Dados.lista(t, filtro);
  }catch(e){
    /* ⚠ SEM REDE NÃO É "SEM ACESSO". Engolido como os outros, o celular sem
       sinal recebia tudo vazio, e o painel abria dizendo "Nenhum restaurante nesta
       conta — crie o seu" para quem tem restaurante, agenda e caixa lá dentro. Sobe,
       e o `baixar()` inteiro falha: retrato pela metade é pior que nenhum. */
    if(semResposta(e)){
      const erro = new Error('Sem conexão com o servidor agora. Confira a internet e '
                           + 'tente de novo, seus dados continuam guardados.');
      erro.semRede = true;
      throw erro;
    }
    const cru = String(e.message || '');
    if(/does not exist|malformed|invalid input|400/i.test(cru)){
      console.error('[dados] pergunta malfeita para "' + t + '", isto é '
        + 'defeito do código, não permissão: ' + cru);
      // E agora sobe até a tela. Este ramo é defeito NOSSO, e ele passou anos
      // parecendo permissão justamente por morrer no console — que ninguém
      // abre no celular, que é onde o restaurante trabalha.
      falhas.push({ tabela: t, motivo: cru });
    } else {
      console.info('[dados] sem acesso a "' + t + '": ' + cru);
    }
    return [];
  }
}

/* ═══════════════════════════════════════════════════════════════════════════
   TABELA POR TABELA, UMA ATRÁS DA OUTRA — E ERA ESSE O BLANK

   Até quinze requisições, cada uma esperando a anterior terminar para só
   então começar. Numa rede de celular, com uns 150ms de ida e volta cada
   uma, a soma vira dois ou três segundos de tela em branco antes do
   primeiro pixel da agenda: exatamente o "demora, fica em branco e depois
   carrega".

   `perfis` e `vinculos` continuam vindo primeiro, sozinhos: é deles que sai
   quem é a pessoa e a QUAIS restaurantes ela pertence — e só sabendo isso dá para
   decidir, com segurança, o filtro das outras treze. Essas treze, pedidas
   juntas, levam o tempo da mais lenta, não a soma de todas.

   Isto é seguro em paralelo por causa do trabalho já feito na renovação de
   sessão: `comSessaoViva()` deduplica a renovação (`renovando`), então
   quinze requisições simultâneas nunca disparam quinze renovações — no
   máximo uma, e as outras catorze esperam ela. ═══════════════════════════════════════════════════════════════════════════ */
async function baixar(salaoId){
  // Sem sessão não há o que buscar: cada tabela responderia 400 e o console
  // encheria de erro para dizer "você não está logado", que a tela já sabe.
  const vazio = () => {
    const v = {};
    for(const t of TABELAS_SO_LEITURA.concat(TABELAS_SINCRONIZADAS)) v[t] = [];
    return v;
  };
  if(LIGADO && !(sessao && sessao.token)){
    const v = vazio(); v.semSessao = true;
    return v;
  }

  const falhas = [];
  const [perfis, vinculos] = await Promise.all([
    buscarTabela('perfis', {}, falhas),
    buscarTabela('vinculos', {}, falhas),
  ]);

  // Pode ter morrido durante essas duas: a renovação foi tentada e o refresh
  // também foi recusado. Sem esta saída, as treze requisições da fase
  // seguinte sairiam todas sem token — e falhariam todas.
  if(LIGADO && !(sessao && sessao.token)){
    const v = vazio(); v.semSessao = true; v.sessaoExpirou = true;
    return v;
  }

  /* ── A CONTA DA PLATAFORMA NÃO BAIXA O RESTAURANTE DOS OUTROS ──────────────────
     `is_super()` está em toda policy de leitura: quem administra o PediHub
     enxerga, pelo banco, TODO restaurante. É de propósito — sem isso não há como
     dar suporte nem cobrar. Mas sem filtro nenhum, a primeira leitura do
     painel arrastava para dentro do navegador dele a lista de clientes de
     todos os restaurantes, com telefone e observação, de uma vez só. Medido numa
     base de teste: 27 restaurantes e 15 clientes que não são dele.

     Isso não é acesso a mais — o acesso ele tem de qualquer jeito. É
     exposição à toa: dado que ninguém pediu, num aparelho, para uma tela que
     nem vai mostrá-lo (o `sohMeusSaloes()` do app.html descarta tudo logo em
     seguida, e o painel dele é o admin.html, que passa por RPC).

     Então, depois de saber quem é a pessoa, as tabelas de restaurante só descem
     para os restaurantes a que ela está de fato vinculada. Se não há nenhum — o
     caso da conta de plataforma pura — não desce nada. */
  const eu = sessao && sessao.usuarioId;
  const souDaPlataforma = perfis.some(p => p.id === eu && p.superAdmin);
  /* No modo suporte (o admin abriu o painel de um restaurante cliente), o restaurante a
     baixar é aquele e só aquele — nem os da própria plataforma vêm junto. */
  const emSuporte = souDaPlataforma && suporteDe;
  const sohDe = emSuporte ? [suporteDe]
    : souDaPlataforma
    ? vinculos.filter(v => v.perfilId === eu && v.status === 'ativo').map(v => v.salaoId)
    : [];   // dono comum: o RLS já entrega só o que é dele

  if(souDaPlataforma && !sohDe.length){
    const bd = { perfis, vinculos };
    for(const t of TABELAS_SO_LEITURA.concat(TABELAS_SINCRONIZADAS)){
      if(t !== 'perfis' && t !== 'vinculos') bd[t] = [];
    }
    bd.contaDaPlataforma = true;
    return bd;
  }

  /* ── QUEM PODE SER FILTRADA POR RESTAURANTE ────────────────────────────────────
     Aqui havia uma lista escrita à mão — `['saloes','planos','perfis',
     'vinculos']` — com as tabelas que não têm `salao_id`. A lista estava
     incompleta, e faltavam quatro: `jornadas`, `servicos_profissionais`,
     `comanda_itens` e `pagamentos`.

     Nessas quatro o filtro saía como `salaoId=eq.…`, o PostgREST punha em
     minúsculas, procurava a coluna `salaoid`, não achava e devolvia 400. O
     `catch` engolia o 400 e devolvia lista vazia — então o painel na nuvem
     abria sem jornada de trabalho, sem o vínculo serviço↔profissional, e
     com o Caixa zerado. Nenhum teste pegou porque todos abrem o painel em
     `?demo=1`, e no navegador o campo se chama `salaoId` mesmo.

     Lista escrita à mão envelhece calada. O mapa COLUNAS já sabe quem tem
     `salao_id` — e é conferido contra o schema de verdade pelo
     colunas.test.js. Perguntando a ele, tabela nova entra certa sozinha.

     `vinculos` já foi buscada acima, sem filtro de propósito: é por ela que
     se descobre a QUAIS restaurantes a pessoa pertence — filtrar pelo restaurante atual
     esconderia os outros dela. */
  const alvo = emSuporte ? suporteDe : (salaoId || (sohDe.length ? sohDe[0] : null));
  const resto = TABELAS_SO_LEITURA.concat(TABELAS_SINCRONIZADAS)
    .filter(t => t !== 'perfis' && t !== 'vinculos');

  const respostas = await Promise.all(resto.map(t => {
    const temSalao = !!(COLUNAS[t] && COLUNAS[t].salaoId);
    const filtro = (alvo && temSalao) ? { salaoId: alvo } : {};
    return buscarTabela(t, filtro, falhas);
  }));

  // A sessão também pode ter morrido DURANTE a fase paralela — mesma saída,
  // com o que já veio de `perfis`/`vinculos` descartado: é tudo ou nada, para
  // a tela nunca misturar um retrato pela metade com um "sua sessão venceu".
  if(LIGADO && !(sessao && sessao.token)){
    const v = vazio(); v.semSessao = true; v.sessaoExpirou = true;
    return v;
  }

  const bd = { perfis, vinculos };
  resto.forEach((t, i) => { bd[t] = respostas[i]; });
  if(alvo) soDoAlvo(bd);
  /* `saloes`, `perfis` e `vinculos` descem sem filtro de restaurante — para a conta
     da plataforma, isso é a plataforma inteira. No suporte, fica o restaurante
     aberto, a equipe dele e a própria conta. */
  if(emSuporte){
    bd.saloes = (bd.saloes || []).filter(s => s.id === suporteDe);
    bd.vinculos = vinculos.filter(v => v.salaoId === suporteDe || v.perfilId === eu);
    const daCasa = new Set(bd.vinculos.map(v => v.perfilId).concat([eu]));
    bd.perfis = perfis.filter(p => daCasa.has(p.id));
  }
  if(falhas.length) bd.falhas = falhas;
  return bd;
}

/* O restaurante que a plataforma abriu em modo suporte. Quem liga é o app.html,
   e só depois de o banco aceitar `iniciar_suporte()` — que recusa quem não é
   da plataforma. Para qualquer outra conta isto não muda nada: o `baixar()`
   só olha para ele quando a conta é `super_admin`. */
let suporteDe = null;
function modoSuporte(salaoId){ suporteDe = salaoId || null; }

/* ── A FILHA VEM PELA MÃE, OU APAGA A CASA DO LADO ──────────────────────────
   As tabelas sem `salao_id` descem SEM filtro (não há coluna por onde
   filtrar), e o RLS entrega todas as linhas que a pessoa alcança. Para quem
   tem dois restaurantes, isso é a jornada, o item de comanda e o pagamento dos
   DOIS — com a profissional, a comanda e o agendamento de um só.

   E a tela reconstrói essas filhas a partir das mães (`desmontarJornadas()`,
   `desmontarAgenda()`). Na gravação seguinte, o `subir()` via as linhas do
   outro restaurante no retrato e não as via na tela: "sumiram" — e mandava apagar.
   Medido na bancada: dona de Casa A e Casa B, abriu o painel na A, salvou, e
   as cinco faixas de jornada da profissional da B foram apagadas. Sem erro
   nenhum: ela é gestora das duas, o banco obedeceu.

   Filtrar pela mãe já carregada deixa os dois lados da comparação falando do
   mesmo restaurante. Toda tabela sincronizada sem `salao_id` precisa estar aqui —
   o sincronia-saloes.test.mjs confere, para tabela nova não entrar calada. */
const FILHAS = {
  jornadas:               ['profissionalId', 'profissionais'],
  servicos_profissionais: ['servicoId',      'servicos'],
  produtos_profissionais: ['produtoId',      'produtos'],
  agendamento_servicos:   ['agendamentoId',  'agendamentos'],
  pacote_servicos:        ['pacoteId',       'pacotes'],
  pacote_clientes:        ['pacoteId',       'pacotes'],
  comanda_itens:          ['comandaId',      'comandas'],
  pagamentos:             ['comandaId',      'comandas'],
};
function soDoAlvo(bd){
  for(const [t, [coluna, mae]] of Object.entries(FILHAS)){
    if(!Array.isArray(bd[t])) continue;
    const daCasa = new Set((bd[mae] || []).map(x => x.id));
    bd[t] = bd[t].filter(x => daCasa.has(x[coluna]));
  }
  return bd;
}

async function subir(antes, agora){
  const problemas = [];
  for(const t of TABELAS_SINCRONIZADAS){
    /* ⚠ LINHA SEM `id` NÃO PODE PASSAR CALADA.

       Esta função inteira compara os dois retratos por `id`. Linha sem id
       vira a chave `undefined` no Map — e duas linhas sem id viram a MESMA
       chave: a segunda sobrescreve a primeira, e sobe uma só.

       Sem erro. Sem aviso. A tela mostra as duas, o banco fica com uma.

       Foi medido em `servicos_profissionais`, que não tinha coluna `id`:
       pedi para gravar dois pares, o `subir()` não reclamou de nada, e o
       banco ficou com um. Se a tela do par tivesse sido escrita sem essa
       medição, o dono cadastraria a comissão de cinco serviços e uma seria
       salva — em silêncio, que é o pior jeito de perder dado.

       Recusar aqui transforma perda silenciosa em erro na cara, para toda
       tabela, para sempre. O conserto de quem escreve tela continua sendo o
       mesmo de sempre: cunhar o id na hora de criar a linha, como o
       `somarItem()` faz. */
    for(const [rotulo, lista] of [['anterior', antes[t]], ['atual', agora[t]]]){
      const sem = (lista || []).filter(x => !x || !x.id).length;
      if(sem){
        problemas.push(t + ': ' + sem + ' linha(s) sem id no retrato '
          + rotulo + ', a gravação perderia linha em silêncio');
      }
    }
    if(problemas.length) continue;

    const velhas = new Map((antes[t] || []).map(x => [x.id, x]));
    const novas  = new Map((agora[t] || []).map(x => [x.id, x]));

    for(const [id, linha] of novas){
      try{
        if(!velhas.has(id)){
          await Dados.inserir(t, linha);
        } else {
          const d = diferenca(t, velhas.get(id), linha);
          if(Object.keys(d).length) await Dados.atualizar(t, id, d);
        }
      }catch(e){ problemas.push(t + ': ' + e.message); }
    }
    for(const id of velhas.keys()){
      if(!novas.has(id)){
        try{ await Dados.apagar(t, id); }
        catch(e){ problemas.push(t + ' (apagar): ' + e.message); }
      }
    }
  }
  // Erro aqui NÃO pode passar calado: a tela mostraria o dado salvo enquanto
  // o banco não recebeu nada. Foi um dos vícios do AdminPro que este projeto
  // se propôs a não repetir.
  if(problemas.length) throw new Error(problemas.join(' | '));
}

/* ── Imagens ──────────────────────────────────────────────────────────
   O Storage do Supabase não é o PostgREST: outro caminho, outro verbo, e o
   corpo vai binário, não JSON. Por isso não passa pelo `rest()`.

   `x-upsert: true` porque trocar a logo é o caso normal — sem isso o segundo
   envio devolveria "resource already exists" e o dono ficaria preso na
   primeira foto que escolheu.

   O caminho é sempre `<salao_id>/<arquivo>`: é dele que a policy do balde tira
   de quem é o arquivo. Mudar essa convenção aqui sem mudar lá abre a porta
   para um dono sobrescrever a logo do restaurante vizinho.
   ──────────────────────────────────────────────────────────────────────── */
async function enviarImagem(salaoId, nomeArquivo, blob){
  if(!salaoId) throw new Error('Sem restaurante: não sei em que pasta guardar.');
  const caminho = salaoId + '/' + nomeArquivo;

  // Pelo `comSessaoViva()` como todo o resto: enviar a foto é justamente o
  // tipo de coisa que se faz depois de uma hora de painel aberto, e um 401
  // aqui apagaria a logo do restaurante sem explicar por quê.
  const resp = await comSessaoViva(() =>
    fetch(cfg.url + '/storage/v1/object/salao/' + caminho, {
      method: 'POST',
      headers: {
        'apikey': cfg.chave,
        'Authorization': 'Bearer ' + ((sessao && sessao.token) || cfg.chave),
        'Content-Type': blob.type || 'image/jpeg',
        'x-upsert': 'true',
      },
      body: blob,
    }));
  if(!resp.ok){
    const txt = await resp.text().catch(() => '');
    throw new Error('Falha ao enviar a imagem (' + resp.status + '): ' + txt);
  }

  // `?v=` derruba o cache do navegador e da CDN. Sem isso, trocar a logo não
  // muda nada na tela: o endereço é o mesmo e o navegador devolve a antiga.
  return cfg.url + '/storage/v1/object/public/salao/' + caminho + '?v=' + Date.now();
}

async function apagarImagem(salaoId, nomeArquivo){
  const caminho = salaoId + '/' + nomeArquivo;
  const resp = await comSessaoViva(() =>
    fetch(cfg.url + '/storage/v1/object/salao/' + caminho, {
      method: 'DELETE',
      headers: {
        'apikey': cfg.chave,
        'Authorization': 'Bearer ' + ((sessao && sessao.token) || cfg.chave),
      },
    }));
  // 404 não é erro: o arquivo já não estava lá, que é o estado desejado.
  if(!resp.ok && resp.status !== 404){
    throw new Error('Falha ao apagar a imagem (' + resp.status + ').');
  }
}

/* ── A PASTA INTEIRA DE UM RESTAURANTE (o Excluir conta) ────────────────────
   O banco não apaga arquivo do Storage — o Supabase só deixa pela API dele.
   Então, antes de a conta sair, a tela apaga a pasta `<salao_id>/` arquivo
   por arquivo, pelo mesmo `apagarImagem` de sempre, ENQUANTO ainda é gestora
   (a policy `img_apagar` exige; depois do excluir_minha_conta não seria).

   Os nomes vêm de dois lugares: a listagem da pasta, que acha até foto
   trocada e esquecida, e os endereços que a tela conhece (logo, capa,
   fotos). Se a listagem falhar, os conhecidos ainda saem. Um arquivo que
   não sai é ERRO, e quem chamou não segue: foto de restaurante apagado no ar é
   exatamente o que excluir a conta promete que não fica. */
async function apagarPastaDoSalao(salaoId, conhecidos){
  if(!salaoId) throw new Error('Sem restaurante: não sei que pasta apagar.');
  const nomes = new Set();
  try{
    const resp = await comSessaoViva(() =>
      fetch(cfg.url + '/storage/v1/object/list/salao', {
        method: 'POST',
        headers: {
          'apikey': cfg.chave,
          'Authorization': 'Bearer ' + ((sessao && sessao.token) || cfg.chave),
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ prefix: salaoId, limit: 1000, offset: 0 }),
      }));
    if(resp.ok){
      const lista = await resp.json();
      // `id` nulo é subpasta, não arquivo: o caminho aqui é sempre plano.
      if(Array.isArray(lista)) for(const o of lista) if(o && o.name && o.id !== null) nomes.add(o.name);
    }
  }catch(e){ console.warn('[PediHub] listar a pasta do restaurante:', e.message); }
  const marca = '/storage/v1/object/public/salao/' + salaoId + '/';
  for(const u of conhecidos || []){
    const t = String(u || ''), i = t.indexOf(marca);
    if(i >= 0) nomes.add(decodeURIComponent(t.slice(i + marca.length).split('?')[0]));
  }
  for(const n of nomes) await apagarImagem(salaoId, n);
  return nomes.size;
}

/* ── O que as telas enxergam ─────────────────────────────────────────── */
const Dados = LIGADO ? Nuvem : Demo;
Dados.baixar = baixar;
Dados.subir = subir;
Dados.TABELAS_SINCRONIZADAS = TABELAS_SINCRONIZADAS;
Dados.FILHAS = FILHAS;        // conferido pelo sincronia-saloes.test.mjs
Dados.modoSuporte = modoSuporte;

Dados.enviarImagem = enviarImagem;
Dados.apagarImagem = apagarImagem;
Dados.apagarPastaDoSalao = apagarPastaDoSalao;

/* Quem está logado, se é que alguém está. Existe porque uma tela precisa
   saber a diferença entre "ninguém entrou" e "entrou, mas não pode".

   Sem isto, o admin.html olhava só a recusa do banco — que é a mesma nos dois
   casos, `insufficient_privilege` — e dizia "esta conta não é da plataforma"
   para quem não tinha conta nenhuma na jogada. A pessoa vai conferir o
   super_admin, encontra tudo certo, e perde a tarde procurando o que não
   está quebrado. */
Dados.sessaoAtual = () => (sessao && sessao.token) ? sessao : null;

/* As telas cunham id antes de gravar, e o formato tem que ser o mesmo em
   todas — foi por elas terem cada uma a sua cópia que o painel ficou meses
   mandando "xxe7qkwou" para uma coluna uuid. Uma implementação só, aqui. */
Dados.novoId = novoId;
Dados.VAZIO_E_NULO = VAZIO_E_NULO;   // conferido contra o schema pelo colunas.test.js
Dados.NUMERICAS   = NUMERICAS;       // idem

Dados.ligado = LIGADO;
Dados.ambiente = cfg.ambiente || (LIGADO ? 'nuvem' : 'demonstração');
Dados.COLUNAS = COLUNAS;      // exposto para o teste de colunas
Dados.paraBanco = paraBanco;
Dados.paraTela = paraTela;

lerSessao();

global.Dados = Dados;

if(!LIGADO){
  console.info('[PediHub] Modo demonstração, os dados ficam neste navegador. '
             + 'Para ligar no Supabase, preencha url e chave em config.js.');
} else {
  console.info('[PediHub] Ligado em ' + cfg.url);
}

})(window);
