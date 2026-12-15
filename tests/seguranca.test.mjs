/* ===========================================================================
   PediHub — texto de gente não vira código

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     PLAYWRIGHT=/caminho/node_modules/playwright node tests/seguranca.test.mjs

   ── O QUE ESTAVA ABERTO ────────────────────────────────────────────────────
   `fazer_pedido()` é liberada para `anon` de propósito: o cliente pede sem
   criar conta, e é isso que faz o link funcionar. O nome, a observação e a
   observação de cada item vão direto para o pedido.
   (Escrito para a agenda do salão; no PediHub, o mesmo risco é o pedido.)

   Do outro lado, o painel do dono desenhava a agenda com

       html += `<b>${hm(a.inicio)} ${nomeCliente(a.clienteId)}</b>`

   e jogava tudo em `innerHTML`. Então quem marcasse um horário com o nome

       <img src=x onerror="...">

   não estava escolhendo um nome: estava mandando código para rodar dentro da
   sessão do dono — a mesma sessão que lê a agenda inteira, a lista de
   clientes, o faturamento, e cujo token está no `localStorage` ao lado.

   Sem conta. Sem senha. Só marcar um horário.

   O segundo furo não pedia nem isso: `cardapio.html?salao=XXX`, quando o
   apelido não existe, escrevia o XXX de volta na tela — também em innerHTML.
   Um link pronto, mandado por WhatsApp, rodava no navegador de quem abrisse.

   Os dois estão reproduzidos aqui, com a carga de verdade, e a asserção é a
   única que importa: o script NÃO rodou. Conferir se o texto "está escapado"
   seria conferir a minha própria ideia de como se escapa.

   ── E POR QUE O VARREDOR NO FIM ────────────────────────────────────────────
   Fechar os dois furos é fácil. O que é difícil é continuar fechado: são mais
   de cem interpolações nos dois arquivos, e a próxima linha que alguém
   escrever vai ser copiada de uma vizinha. A última seção lê o código-fonte e
   reprova nome, observação ou endereço que entre em HTML sem passar pelo
   `escapar()` — assim o furo volta a aparecer no CI, e não num painel.
   =========================================================================== */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

const exigir = createRequire(import.meta.url);
const { chromium } = exigir(process.env.PLAYWRIGHT || 'playwright');
const CHROMIUM = process.env.CHROMIUM || '/opt/pw-browsers/chromium';
const RAIZ = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const BASE = process.env.BANCADA || 'http://127.0.0.1:8123';

let passou = 0, falhou = 0;
const ok = m => { console.log('  ✓ ' + m); passou++; };
const nao = (m, d) => { console.log('  ✗ ' + m + (d ? '\n      ' + d : '')); falhou++; };
const verdade = (m, c, d) => c ? ok(m) : nao(m, d);
const igual = (m, a, b) => a === b ? ok(m)
  : nao(m, `esperava ${JSON.stringify(b)}, veio ${JSON.stringify(a)}`);
const secao = t => console.log('\n' + t);

function novaAba(){
  const g = {};
  const j = { PEDIHUB:{ url:BASE, chave:'k', ambiente:'bancada' },
    localStorage:{ getItem:k=>(k in g?g[k]:null), setItem:(k,v)=>{g[k]=String(v)},
                   removeItem:k=>{delete g[k]} } };
  new Function('window','console','fetch','localStorage',
    fs.readFileSync(path.join(RAIZ,'dados.js'),'utf8'))(
    j, { info(){}, error(){}, log(){} }, fetch, j.localStorage);
  return j.Dados;
}

/* A carga. `onerror` do <img> é a mais honesta para um teste: dispara sozinha,
   sem clique e sem espera, então "não rodou" aqui quer mesmo dizer não rodou.
   Um <script> injetado por innerHTML NÃO executa — usá-lo daria um teste
   verde sobre um painel furado. */
const CARGA = nome => `<img src=x onerror="window.INVADIDO='${nome}'">`;

const marca = Date.now().toString(36) + Math.floor(Math.random()*1000);
const d = novaAba();
await d.criarConta({ email:`seg-${marca}@teste.com`, senha:'minhasenhaboa',
  nome:'Dona do Restaurante', telefone:'+5511' + (100000000 + (Date.now() % 89999999)) });
const criado = await d.chamar('criar_salao', { p_nome_salao:'Restaurante ' + marca,
  p_tipo:'restaurante', p_telefone:'(11) 3333-4444', p_documento:null, p_origem:null });
const salaoId = criado[0].salao_id, SLUG = criado[0].slug;
const lanche = await d.inserir('produtos', { salaoId, nome:'X-Burger', preco:20, custo:0, estoque:0,
  ativo:true, vendaOnline:true });

const nav = await chromium.launch({ executablePath: CHROMIUM });

/* ══════════════════════════════════════════════════════════════════════════
   1. QUEM FAZ UM PEDIDO NÃO ESCREVE NA SESSÃO DO DONO

   O caminho completo, sem atalho: chamada anônima ao `fazer_pedido()` — só
   com a chave publicável, a mesma que está à vista no config.js — e depois o
   painel do dono aberto de verdade, no navegador, com a sessão dele.
   ══════════════════════════════════════════════════════════════════════════ */
secao('O cliente faz um pedido com um nome hostil');

const pedir = (nome, extra = {}) => fetch(BASE + '/rest/v1/rpc/fazer_pedido', {
  method:'POST', headers:{ apikey:'k', 'Content-Type':'application/json' },
  body: JSON.stringify({ p_slug: SLUG, p_pedido: Object.assign({ nome, telefone:'11977665544',
    entrega:'retirada', pagamento:'pix',
    itens:[{ produto: lanche.id, quantidade: 1, observacao: CARGA('item') }] }, extra) }) });
const pedido = await pedir(CARGA('pedido') + 'Maria', { observacao: CARGA('obs') });
verdade('o banco aceita o pedido — é para aceitar, ele é um cliente',
  pedido.ok, 'se isto falhar o resto do teste não prova nada');

const painel = await nav.newContext().then(c => c.newPage());
const errosPainel = [];
painel.on('pageerror', e => errosPainel.push(e.message));
painel.on('dialog', x => x.dismiss());
await painel.addInitScript(([base, ses]) => {
  window.PEDIHUB = { url: base, chave:'k', ambiente:'bancada' };
  localStorage.setItem('pedihub.sessao', JSON.stringify(ses));
}, [BASE, d.sessao()]);
await painel.goto(BASE + '/app.html');
await painel.waitForTimeout(3500);
await painel.evaluate(() => { irPara('pedidos'); return carregarPedidos(); });
await painel.waitForTimeout(1200);

const naLista = await painel.evaluate(() => ({
  invadido: window.INVADIDO || null,
  cartoes: document.querySelectorAll('.pedido-cartao').length,
  texto: (document.querySelector('.pedido-cartao .pedido-quem b') || {}).textContent || '',
  imgs: document.querySelectorAll('.pedido-cartao img').length,
}));
verdade('o pedido aparece na tela de Pedidos', naLista.cartoes === 1, JSON.stringify(naLista));
igual('e o nome NÃO vira código na sessão do dono', naLista.invadido, null);
verdade('nenhuma tag entrou junto — é texto, e só',
  naLista.imgs === 0, `entraram ${naLista.imgs} <img>`);
/* E tem que continuar LEGÍVEL: escapar não pode virar "some com o nome".
   O dono precisa ver o que a pessoa digitou, inclusive para desconfiar. */
verdade('o dono lê o nome exatamente como foi digitado',
  naLista.texto.includes('<img src=x') && naLista.texto.includes('Maria'),
  JSON.stringify(naLista.texto));

/* ── E O ERRO QUE COSTUMA VIR JUNTO COM O CONSERTO ────────────────────────
   Escapar duas vezes transforma `&` em `&amp;` NA TELA. Ninguém percebe
   testando com `<script>`; percebe a dona da "Lanches & Cia" vendo o nome
   do cliente sair errado. Então: um nome comum, com os três caracteres que o
   escapar mexe, tem que aparecer letra por letra igual. */
const COMUM = `Ana D'Ávila & Cia "Lanches"`;
await pedir(COMUM, { telefone:'11966554433' });
await painel.evaluate(() => carregarPedidos());
await painel.waitForTimeout(1200);
igual('e um nome comum com & e aspas não vira &amp; na tela',
  await painel.evaluate(() => {
    const c = [...document.querySelectorAll('.pedido-cartao .pedido-quem b')]
      .find(x => x.textContent.includes('Ana'));
    return c ? c.textContent : null;
  }), COMUM);

// Os outros lugares onde o mesmo nome é desenhado, cada um com o seu innerHTML.
await painel.evaluate(() => { const c = [...document.querySelectorAll('.pedido-cartao')].find(x => /Maria/.test(x.textContent));
  const id = c && c.dataset.pedido; if(id) imprimirPedido(id); });
await painel.waitForTimeout(900);
igual('nem na impressão do pedido',
  await painel.evaluate(() => window.INVADIDO || null), null);
await painel.evaluate(() => irPara('clientes'));
await painel.waitForTimeout(900);
igual('nem na lista de clientes',
  await painel.evaluate(() => window.INVADIDO || null), null);
await painel.evaluate(() => irPara('aniversarios'));
await painel.waitForTimeout(1500);
igual('nem em Aniversariantes',
  await painel.evaluate(() => window.INVADIDO || null), null);

igual('e o painel não quebrou no caminho',
  errosPainel.length ? errosPainel.join(' | ') : 0, 0);
await painel.close();

/* ══════════════════════════════════════════════════════════════════════════
   2. UM LINK NÃO É UM PROGRAMA

   `?salao=` que não existe voltava para a tela dentro de innerHTML. Este é o
   mais fácil de explorar dos dois: não precisa marcar nada, não precisa que
   ninguém aceite nada — precisa que a pessoa clique num link.
   ══════════════════════════════════════════════════════════════════════════ */
secao('Um link com carga no endereço');

const pag = await nav.newContext().then(c => c.newPage());
await pag.addInitScript(b => { window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' }; }, BASE);
await pag.goto(BASE + '/cardapio.html?salao=' + encodeURIComponent(CARGA('link')));
await pag.waitForTimeout(2800);

const doLink = await pag.evaluate(() => ({
  invadido: window.INVADIDO || null,
  imgs: document.querySelectorAll('.recado img').length,
  diz: (document.querySelector('.recado') || {}).textContent || '',
}));
igual('o apelido do link não roda como código', doLink.invadido, null);
verdade('nem entra como tag na página', doLink.imgs === 0);
verdade('e a página ainda explica o que houve',
  /não encontrado/i.test(doLink.diz), JSON.stringify(doLink.diz.slice(0,80)));
await pag.close();

/* ══════════════════════════════════════════════════════════════════════════
   3. O RESTAURANTE TAMBÉM NÃO ESCREVE NO NAVEGADOR DA CLIENTE

   Menos grave que os dois de cima — aqui quem ataca é o dono, e as vítimas
   são as clientes dele. Mas é o mesmo furo, e um restaurante só precisa de um
   cadastro para existir. Vale também para o dia a dia: um restaurante chamado
   `Tesoura & Cia "O Corte"` quebrava o atributo `title` sem nenhuma má
   intenção — o mesmo conserto arruma os dois.
   ══════════════════════════════════════════════════════════════════════════ */
secao('O nome do restaurante, na tela da cliente');

await d.atualizar('saloes', salaoId, { nome: CARGA('salao') + 'Lanchonete' });
await d.atualizar('produtos', lanche.id, { nome: CARGA('produto') + 'X-Burger',
  descricao: CARGA('descricao') + 'Pão e carne' });

const cli = await nav.newContext().then(c => c.newPage());
await cli.addInitScript(b => { window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' }; }, BASE);
await cli.goto(BASE + '/cardapio.html?salao=' + SLUG);
await cli.waitForTimeout(2800);
igual('a capa mostra o nome sem executá-lo',
  await cli.evaluate(() => window.INVADIDO || null), null);

await cli.click('#btPrincipal');
await cli.waitForTimeout(1200);
igual('e o cardápio também (nome e descrição do item)',
  await cli.evaluate(() => window.INVADIDO || null), null);
await cli.evaluate(() => { const x = (bd.produtos || [])[0]; if(x) abrirProduto(x.id); });
await cli.waitForTimeout(800);
igual('e a tela do item aberto',
  await cli.evaluate(() => window.INVADIDO || null), null);
await cli.close();

await nav.close();

/* ══════════════════════════════════════════════════════════════════════════
   4. O VARREDOR — para não voltar na próxima linha escrita

   Lê os dois arquivos e procura texto de gente indo para HTML sem `escapar()`.
   Não é análise de verdade: é uma busca por padrão, e por isso as exceções
   abaixo são regras com motivo, não números de linha. Número de linha num
   teste envelhece na primeira edição do arquivo — e um varredor que aponta a
   linha errada é um varredor que alguém desliga.
   ══════════════════════════════════════════════════════════════════════════ */
secao('Nenhum campo de gente entra em HTML sem escapar');

const CAMPOS = /(nome|apelido|obs|motivo|legenda|descricao|categoria|telefone|logradouro|complemento|bairro|cidade|slug|atendido)/i;

/* Escapar aqui não protegeria — ou estragaria a tela. */
const PODE_CRU = [
  /* `nomeOrganizado()` (os complementos em etiquetas) escapa o produto, o
     grupo e cada escolha lá dentro, e devolve HTML. */
  { porque: 'o trecho já devolve HTML de propósito',
    vale: (e) => /\bmedidor\(|\bico\(|\bblocoComplementos\(|\bnomeOrganizado\(|<[a-z]/i.test(e) },
  /* "Segunda-feira", "Terça-feira"… — a lista fixa do funcionamento.js. O
     padrão casa por causa do "NOMES" no nome da constante, e não por ser
     texto de gente: ninguém digita o nome do dia. O `seletorHora()` entra
     aqui também porque recebe o nome do dia e devolve HTML já escapado. */
  { porque: 'nomes dos dias da semana, constante do código',
    vale: (e) => /\b(F|Funcionamento)\.NOMES\[/.test(e) },
  /* `Number(...)` só devolve número — nenhuma tag atravessa. Entrou pela
     opacidade da sombra dos atalhos: o "cidade" do padrão casa DENTRO de
     "opacidade". Vale só quando o Number() embrulha a expressão INTEIRA e
     sem outra chamada dentro: `${Number(a) + String(nome)}` não passa. */
  { porque: 'número, convertido na própria interpolação',
    vale: (e) => /^\$\{\s*Number\([^{}()]*\)\s*\}$/.test(e) },
];

const LINHA_PODE_CRU = [
  { porque: 'o título do abrirModal() vai por textContent, que não lê HTML',
    vale: (l) => /^\s*abrirModal\(`/.test(l) },
  /* PediHub (67): a conferência dos complementos junta as mensagens em
     `fora`, e a primeira vai para alert() — texto puro, não HTML. */
  { porque: 'mensagem de validação que vai para alert()',
    vale: (l) => /\bfora\.push\(`/.test(l) },
  /* O "falta" da escolha dos complementos sai na tela por escapar(calc.falta)
     (cardapio.html e o "+ Novo pedido"): é escapado onde aparece. */
  { porque: 'o falta dos complementos é escapado onde aparece',
    vale: (l) => /\bfalta = (Number\(g\.min\) === 1 \? )?`/.test(l) },
  /* O recado do link do entregador (75) vai para o WhatsApp por
     encodeURIComponent — não entra em HTML nenhum. */
  { porque: 'texto do recado do WhatsApp, que vai por encodeURIComponent',
    vale: (l) => /^\s*const texto = `Oi, \$\{nome\}! Este é o seu link de entregas/.test(l) },
];

/* String JS dentro de atributo (`onclick="f('${x}')"`): o parser de HTML
   desfaz a entidade ANTES de o JS ler, então &#39; volta a ser aspa e escapar
   não fecha nada. Ali quem protege é a forma do dado — `slug`, que o banco
   trava em `^[a-z0-9][a-z0-9-]{1,48}[a-z0-9]$`: aspa não entra. Por isso este
   varredor pula esta posição em vez de exigir um escapar que seria teatro —
   e o varredor logo abaixo é quem cuida dela, reprovando qualquer outro
   campo de gente ali dentro. */
const dentroDeEvento = (linha, pos) => {
  for(const a of linha.matchAll(/\son[a-z]+="[^"]*"/gi))
    if(pos > a.index && pos < a.index + a[0].length) return true;
  return false;
};

let crus = 0;
for(const arq of ['app.html', 'cardapio.html', 'pedidos2.js', 'pedidos-simples.js']){
  const linhas = fs.readFileSync(path.join(RAIZ, arq), 'utf8').split('\n');
  linhas.forEach((l, i) => {
    if(LINHA_PODE_CRU.some(r => r.vale(l))) return;
    for(const m of l.matchAll(/\$\{[^{}]*\}/g)){
      const e = m[0];
      if(!CAMPOS.test(e) || e.includes('escapar(')) continue;
      if(PODE_CRU.some(r => r.vale(e))) continue;
      if(dentroDeEvento(l, m.index)) continue;
      console.log(`      ${arq}:${i + 1}  ${e}`);
      crus++;
    }
  });
}
verdade('nenhuma interpolação de nome, observação ou endereço saiu crua',
  crus === 0, `${crus} sem escapar — a lista está acima`);

/* ── E O CONTRÁRIO: DADO DE GENTE DENTRO DE on*="…" ──────────────────────
   O varredor de cima pula essa posição, e o comentário dele dizia que ali só
   passava `slug`. Não era verdade: o botão "Tirar" do pacote levava
   `tirarDoPacote('id', '${escapar(nome)}')`. Com escapar e tudo — e o
   escapar não protege ali, porque o parser de HTML desfaz o &#39; antes de o
   JS ler. "Joana D'Arc" quebrava o botão; um nome montado no link de
   agendamento, onde qualquer pessoa escreve o próprio nome, rodava código no
   painel do dono. E na página da plataforma, o "Suspender" levava o nome do
   restaurante por JSON.stringify — aspas duplas dentro de um atributo de aspas
   duplas: o botão terminava no meio e não fazia nada.

   A regra: dentro de evento, só id, código e slug (formato travado no banco).
   Texto de gente vai num data-* (escapado como qualquer atributo) e o evento
   lê `this.dataset`. Lê o arquivo inteiro, e não linha a linha: atributo que
   quebra linha também conta. */
let emEvento = 0;
for(const arq of ['app.html', 'cardapio.html', 'admin.html', 'pedidos2.js', 'pedidos-simples.js']){
  const txt = fs.readFileSync(path.join(RAIZ, arq), 'utf8');
  for(const a of txt.matchAll(/\son[a-z]+="[^"]*"/gi)){
    for(const m of a[0].matchAll(/\$\{[^{}]*\}/g)){
      const e = m[0];
      if(!CAMPOS.test(e) || /^\$\{\s*[\w.]*\bslug\s*\}$/.test(e)) continue;
      const linha = txt.slice(0, a.index).split('\n').length;
      console.log(`      ${arq}:${linha}  ${e}  (dentro de ${a[0].trim().split('=')[0]})`);
      emEvento++;
    }
  }
}
verdade('nenhum nome, observação ou endereço escrito dentro de onclick/oninput… (lá o escapar não protege)',
  emEvento === 0, `${emEvento} caso(s) — passe por data-* e leia this.dataset`);

// A rede de segurança só vale se estiver armada. Se alguém apagar o
// `escapar()`, tudo acima passa a dar ReferenceError, não silêncio.
for(const arq of ['app.html', 'cardapio.html'])
  verdade(`${arq} define o escapar() que usa`,
    /const escapar = /.test(fs.readFileSync(path.join(RAIZ, arq), 'utf8')));

console.log('');
if(falhou){ console.log(`✗ ${falhou} de ${passou + falhou} falharam.`); process.exit(1); }
console.log(`✓ ${passou} verificações de segurança.`);
