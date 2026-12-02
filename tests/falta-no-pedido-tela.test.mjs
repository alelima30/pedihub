/* ===========================================================================
   PediHub — o link leva o cliente até o que falta para mandar o pedido

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/falta-no-pedido-tela.test.mjs

   O dono, fazendo um pedido de teste: "quando o endereço não está cadastrado
   e eu não rolei até o fim da tela, fico perdido, porque a mensagem aparece no
   fim. O certo é a tela ir até onde está faltando." Agora, ao tocar em
   "Confirmar pedido" com algo faltando:
     1. sem escolher entrega ou retirada: a tela vai até a escolha, marcada;
     2. entrega sem a rua: vai até a rua, marca de vermelho, escreve o aviso
        embaixo dela e põe o cursor lá;
     3. digitar tira o vermelho; o próximo que falta é o número, e o mesmo;
     4. o aviso perto do botão continua lá.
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
const ok  = m => { console.log('  ✓ ' + m); passou++; };
const nao = (m, d) => { console.log('  ✗ ' + m + (d ? '\n      ' + d : '')); falhou++; };
const igual = (m, a, b) => JSON.stringify(a) === JSON.stringify(b) ? ok(m)
  : nao(m, `esperava ${JSON.stringify(b)}, veio ${JSON.stringify(a)}`);
const verdade = (m, c, d) => c ? ok(m) : nao(m, d || 'esperava verdadeiro');
const secao = t => console.log('\n' + t);

function aba(){
  const g = {};
  const j = { PEDIHUB:{ url:BASE, chave:'k', ambiente:'bancada' },
    localStorage:{ getItem:k=>(k in g?g[k]:null), setItem:(k,v)=>{g[k]=String(v)},
                   removeItem:k=>{delete g[k]} } };
  new Function('window','console','fetch','localStorage',
    fs.readFileSync(path.join(RAIZ,'dados.js'),'utf8'))(
    j, { info(){}, error(){}, log(){} }, fetch, j.localStorage);
  return j.Dados;
}

const m = Date.now().toString(36) + Math.floor(Math.random()*1000);
const dono = aba();
await dono.criarConta({ email:`falta-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono do Lanche',
  telefone:'+5511' + (933000000 + (Date.now() % 9000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Lanche Falta ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3395', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id, SLUG = cr[0].slug;
const burger = (await dono.inserir('produtos', { salaoId, nome:'X-Burger', preco:20, custo:0, estoque:0,
  ativo:true, vendaOnline:true, categoria:'Lanches' })).id;
await dono.atualizar('saloes', salaoId, { whatsapp:'(11) 98111-3395', cfg:{ pedidos:{ tempo:'30 min' } } });

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
const c = await (await nav.newContext({ viewport:{ width:390, height:760 }, isMobile:true, hasTouch:true })).newPage();
c.on('pageerror', e => erros.push(e.message));
c.on('dialog', x => x.accept());
await c.addInitScript(b => { window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' }; }, BASE);
await c.goto(BASE + '/cardapio.html?salao=' + SLUG);
await c.waitForFunction(() => typeof salao !== 'undefined' && salao && typeof mudarNoCarrinho === 'function',
  null, { timeout: 15000 });
await c.waitForTimeout(800);
await c.evaluate(id => { mudarNoCarrinho(id, 1); irPara('pedido'); }, burger);
await c.waitForSelector('#pdOpsEntrega');

// O cliente está no ALTO da tela e toca no botão de baixo.
const tocarConfirmar = async () => {
  await c.evaluate(() => window.scrollTo(0, 0));
  await c.evaluate(() => document.querySelectorAll('*').forEach(e => { if(e.scrollTop) e.scrollTop = 0; }));
  await c.click('#btPrincipal');
  await c.waitForTimeout(900);
};
const estado = () => c.evaluate(() => {
  const marcado = document.querySelector('.falta-aqui');
  const r = marcado && marcado.getBoundingClientRect();
  return {
    marcado: marcado ? (marcado.id || (marcado.querySelector('input,select') || {}).id || '') : null,
    aviso: (document.querySelector('.falta-msg') || {}).textContent || null,
    naTela: !!r && r.top >= 0 && r.bottom <= innerHeight,
    cursor: document.activeElement && document.activeElement.id,
    lembrete: !!document.getElementById('pdErro'),
  };
});

secao('1. Sem escolher entrega ou retirada');
await tocarConfirmar();
const e1 = await estado();
igual('a tela vai até a escolha, marcada, com o aviso embaixo',
  [e1.marcado, e1.aviso, e1.naTela], ['pdOpsEntrega', 'Escolha entre entrega e retirada.', true]);

secao('2. Entrega, sem o endereço');
await c.evaluate(() => { escolherNoPedido('entrega', 'entrega'); });
await c.waitForSelector('#pdRua');
await tocarConfirmar();
const e2 = await estado();
igual('a tela vai até a RUA, em vermelho, com o aviso embaixo e o cursor nela',
  [e2.marcado, e2.aviso, e2.naTela, e2.cursor],
  ['pdRua', 'Para entregar, preencha a rua, o número e o bairro.', true, 'pdRua']);
verdade('e o aviso perto do botão continua', e2.lembrete);
if(process.env.SAIDA) await c.screenshot({ path: process.env.SAIDA + '/falta-no-pedido.png' });

secao('3. Digitou a rua: o vermelho sai, e o próximo é o número');
await c.type('#pdRua', 'Rua das Flores');
igual('digitar tira a marca e o aviso do campo', (await estado()).marcado, null);
await tocarConfirmar();
const e3 = await estado();
igual('agora vai até o NÚMERO', [e3.marcado, e3.naTela, e3.cursor], ['pdNumero', true, 'pdNumero']);

secao('4. Endereço completo: o próximo é o nome');
await c.type('#pdNumero', '120');
await c.evaluate(() => { const b = document.getElementById('pdBairro'); b.value = b.tagName === 'SELECT' ? b.options[1].value : 'Centro';
  b.dispatchEvent(new Event(b.tagName === 'SELECT' ? 'change' : 'input')); });
await tocarConfirmar();
const e4 = await estado();
igual('vai até o NOME', [e4.marcado, e4.aviso, e4.naTela], ['pdNome', 'Diga o seu nome para o pedido.', true]);

igual('nenhum erro de JavaScript', erros, []);
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
