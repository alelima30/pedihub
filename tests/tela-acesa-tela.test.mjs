/* ===========================================================================
   PediHub — "Manter a tela acesa" na tela de Pedidos

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/tela-acesa-tela.test.mjs

   "Faz o botão manter a tela acesa": o aparelho do balcão apagava a tela, e
   com ela apagada o celular congela a página (nem o pedido aparece, nem o som
   toca). O botão pede ao navegador para segurar a tela acesa (Wake Lock).
   O navegador de teste não tem tela de verdade, então o Wake Lock é de mentira
   aqui: conta os pedidos e solta quando mandamos.
     1. o botão está na barra dos Pedidos, desligado de início;
     2. ligar segura a tela e fica guardado NESTE aparelho;
     3. o navegador soltou (outro app, tela bloqueada): ao voltar, segura de novo;
     4. reabrindo o painel, o botão continua ligado e a tela é segurada sozinha;
     5. desligar solta a tela;
     6. navegador sem Wake Lock: explica o caminho pelas configurações e não liga.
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
await dono.criarConta({ email:`acesa-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono da Tela',
  telefone:'+5511' + (920000000 + (Date.now() % 9000000)) });
await dono.chamar('criar_salao', { p_nome_salao: 'Lanche Aceso ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3393', p_documento:null, p_origem:null });

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
const ctx = await nav.newContext({ viewport:{ width:412, height:900 }, isMobile:true, hasTouch:true });
// O Wake Lock de mentira (com { semTrava: true } no sessionStorage, o navegador "não sabe").
await ctx.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(location.pathname.endsWith('app.html') && !localStorage.getItem('pedihub.sessao'))
    localStorage.setItem('pedihub.sessao', JSON.stringify(s));
  window.__pedidos = 0; window.__travas = [];
  const semTrava = sessionStorage.getItem('semTrava') === '1';
  Object.defineProperty(navigator, 'wakeLock', { configurable: true, value: semTrava ? undefined : {
    request: async tipo => {
      window.__pedidos++;
      const t = new EventTarget();
      t.type = tipo; t.released = false;
      t.release = async () => { if(t.released) return; t.released = true; t.dispatchEvent(new Event('release')); };
      window.__travas.push(t);
      return t;
    } } });
}, [BASE, dono.sessao()]);
const p = await ctx.newPage();
p.on('pageerror', e => erros.push(e.message));
const dialogos = [];
p.on('dialog', d => { dialogos.push(d.message()); d.accept(); });

async function abrir(){
  await p.goto(BASE + '/app.html');
  await p.waitForFunction(() => typeof irPara === 'function' && typeof bd !== 'undefined' && bd && Array.isArray(bd.saloes),
    null, { timeout: 20000 });
  await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); irPara('pedidos'); });
  await p.waitForTimeout(600);
}
const estado = () => p.evaluate(() => ({
  marcado: document.getElementById('pdTelaAcesa').checked,
  pedidos: window.__pedidos,
  segura: window.__travas.some(t => !t.released),
  guardado: localStorage.getItem('pedihub.telaAcesa'),
}));

secao('1. O botão');
await abrir();
const rot = await p.evaluate(() => (document.getElementById('pdTelaAcesaRot') || {}).textContent || '');
verdade('"Manter a tela acesa" na barra dos Pedidos', /Manter a tela acesa/.test(rot), rot);
igual('desligado de início, sem segurar nada', await estado(), { marcado: false, pedidos: 0, segura: false, guardado: null });

secao('2. Ligar');
await p.click('#pdTelaAcesa');
await p.waitForTimeout(200);
igual('segura a tela e guarda neste aparelho', await estado(), { marcado: true, pedidos: 1, segura: true, guardado: '1' });

secao('3. O navegador soltou (outro app, tela bloqueada)');
await p.evaluate(() => window.__travas.forEach(t => t.release()));
await p.waitForTimeout(100);
await p.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));
await p.waitForTimeout(200);
const e3 = await estado();
igual('ao voltar à tela, segura de novo', [e3.pedidos, e3.segura], [2, true]);

secao('4. Reabrindo o painel');
await abrir();
const e4 = await estado();
igual('o botão continua ligado, e a tela é segurada sozinha', [e4.marcado, e4.segura, e4.guardado], [true, true, '1']);

secao('5. Desligar');
await p.click('#pdTelaAcesa');
await p.waitForTimeout(200);
const e5 = await estado();
igual('solta a tela e guarda desligado', [e5.marcado, e5.segura, e5.guardado], [false, false, '0']);

secao('6. Navegador que não sabe segurar a tela');
await p.evaluate(() => sessionStorage.setItem('semTrava', '1'));
await abrir();
await p.click('#pdTelaAcesa');
await p.waitForTimeout(200);
verdade('explica o caminho pelas configurações do celular',
  dialogos.some(d => /Tempo limite da tela/.test(d) && /Bloqueio automático/.test(d)), JSON.stringify(dialogos));
igual('e o botão volta a desligado', (await estado()).marcado, false);

igual('nenhum erro de JavaScript', erros, []);
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
