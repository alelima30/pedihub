/* ===========================================================================
   PediHub — a faixa de promoções da entrada anda sozinha

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/promo-faixa-anda-tela.test.mjs

   "Quando entrar no link ele consegue ver aparecendo todas as promoções sem
   precisar abrir o campo promoção... vai passando de um a um." Com seis
   itens em promoção, no celular:
     1. a cada 3 s a faixa passa UM cartão (0, 1, 2, 3: sem pular);
     2. o cliente encostou na faixa: ela para;
     3. no último cartão, volta ao começo;
     4. a capa se redesenha (o + do carrinho): a faixa fica onde estava;
     5. o "Ver todas" continua lá.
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
const SAIDA = process.env.SAIDA || '';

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

secao('0. Uma lanchonete com seis promoções');
const m = Date.now().toString(36) + Math.floor(Math.random() * 1000);
const dono = aba();
await dono.criarConta({ email:`faixa-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono da Faixa',
  telefone:'+5511' + (930000000 + (Date.now() % 9000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Faixa Andando ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3471', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id, SLUG = cr[0].slug;
await dono.atualizar('saloes', salaoId, { cfg:{ pedidos:{ tempo:'40 min' } } });
for(let i = 1; i <= 6; i++)
  await dono.inserir('produtos', { salaoId, nome:'PROMO ' + i, preco: 20 + i, precoPromo: 15 + i, custo:0, estoque:0,
    ativo:true, vendaOnline:true, categoria:'Lanches' });
await dono.inserir('produtos', { salaoId, nome:'SEM PROMO', preco: 30, custo:0, estoque:0,
  ativo:true, vendaOnline:true, categoria:'Lanches' });
ok('PROMO 1 a PROMO 6 com preço de promoção, e um item sem');

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
const c = await (await nav.newContext({ viewport:{ width:390, height:844 }, isMobile:true, hasTouch:true })).newPage();
c.on('pageerror', e => erros.push(e.message));
await c.goto(BASE + '/cardapio.html?salao=' + SLUG);
await c.waitForFunction(() => document.querySelectorAll('#capaPromo .promo-cartao').length === 6, null, { timeout: 20000 });
await c.evaluate(() => { for(const x of document.querySelectorAll('.intro-link, #introLink')) x.remove(); });

// O primeiro cartão que aparece inteiro (ou quase) na faixa.
const primeiro = () => c.evaluate(() => {
  const t = document.querySelector('#capaPromo .promo-trilho'); const r = t.getBoundingClientRect();
  return [...t.querySelectorAll('.promo-cartao')].findIndex(x => x.getBoundingClientRect().right > r.left + 20);
});

secao('1. Passa um cartão de cada vez');
igual('entra no primeiro', await primeiro(), 0);
verdade('o "Ver todas" continua na faixa', !!(await c.$('#capaPromo .promo-tit .link')));
const vistos = [];
const t0 = Date.now();
while(Date.now() - t0 < 10200){
  const i = await primeiro();
  if(vistos[vistos.length - 1] !== i) vistos.push(i);
  await c.waitForTimeout(150);
}
igual('em 10 s: 0, 1, 2, 3 (um a um, sem pular)', vistos, [0, 1, 2, 3]);
if(SAIDA){ await c.evaluate(() => { const r = document.getElementById('capaPromo').getBoundingClientRect(); scrollBy(0, r.top - 80); });
  await c.screenshot({ path: path.join(SAIDA, 'promo-faixa-anda.png') }); }

secao('2. O cliente encosta: para');
await c.evaluate(() => document.querySelector('#capaPromo .promo-trilho')
  .dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, pointerType: 'touch' })));
const parado = await primeiro();
await c.waitForTimeout(4000);
igual('4 s depois do toque, no mesmo cartão', await primeiro(), parado);

secao('3. No fim, volta ao começo');
await c.evaluate(() => { promoParadoAte = 0; const t = document.querySelector('#capaPromo .promo-trilho'); t.scrollLeft = t.scrollWidth; });
await c.waitForTimeout(300);
verdade('no fim da faixa, o último cartão aparece', await c.evaluate(() => {
  const t = document.querySelector('#capaPromo .promo-trilho'), r = t.getBoundingClientRect();
  const u = [...t.querySelectorAll('.promo-cartao')].pop().getBoundingClientRect();
  return u.right <= r.right + 1;
}));
// (O encaixe para o primeiro cartão fica a 12 px do zero: é a margem da faixa.)
await c.waitForFunction(() => { const t = document.querySelector('#capaPromo .promo-trilho');
  const r = t.getBoundingClientRect(); return [...t.querySelectorAll('.promo-cartao')].findIndex(x => x.getBoundingClientRect().right > r.left + 20) === 0; },
  null, { timeout: 5000 })
  .then(() => ok('e o passo seguinte volta para o primeiro'), () => nao('e o passo seguinte volta para o primeiro'));

secao('4. A capa se redesenha e a faixa fica onde estava');
await c.waitForFunction(() => { const t = document.querySelector('#capaPromo .promo-trilho');
  const r = t.getBoundingClientRect(); return [...t.querySelectorAll('.promo-cartao')].findIndex(x => x.getBoundingClientRect().right > r.left + 20) === 1; },
  null, { timeout: 5000 });
await c.evaluate(() => { promoParadoAte = Date.now() + 60000; });
await c.waitForTimeout(800);
const antes = await primeiro();
await c.evaluate(() => desenharPromoNaCapa());
igual('depois de redesenhar, o mesmo cartão', await primeiro(), antes);

secao('5. Fora da entrada, para');
await c.evaluate(() => { promoParadoAte = 0; irPara('loja'); });
const passos = await c.evaluate(() => new Promise(res => {
  const t = document.querySelector('#capaPromo .promo-trilho'); let n = 0;
  const orig = t.scrollTo.bind(t); t.scrollTo = (...a) => { n++; return orig(...a); };
  setTimeout(() => res(n), 3600);
}));
igual('no cardápio, a faixa da entrada não se mexe', passos, 0);

secao('6. Nenhum erro');
igual('nenhum erro de JavaScript', erros, []);
await nav.close();
console.log(`\n${passou} certos, ${falhou} errados`);
process.exit(falhou ? 1 : 0);
