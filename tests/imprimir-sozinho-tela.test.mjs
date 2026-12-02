/* ===========================================================================
   PediHub — "Imprimir sozinho": o passo a passo para sair direto na impressora

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/imprimir-sozinho-tela.test.mjs

   O dono ligou o "Imprimir sozinho" e o aviso dizia "abra o Chrome com a opção
   --kiosk-printing (no atalho do Chrome, em Propriedades → Destino…)". A
   pergunta dele: "como fazer? explica melhor na mensagem". Agora:
     1. no computador (Windows): uma janela com os passos, o comando do atalho
        pronto para copiar (com o endereço deste painel) e o teste de impressão;
     2. o "?" ao lado reabre o passo a passo;
     3. no Mac, o comando do Terminal;
     4. no celular, a janela diz que é no computador do balcão.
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
await dono.criarConta({ email:`imprime-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono da Impressora',
  telefone:'+5511' + (932000000 + (Date.now() % 9000000)) });
await dono.chamar('criar_salao', { p_nome_salao: 'Lanche Imprime ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3394', p_documento:null, p_origem:null });

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
const WIN = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36';
const MAC = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36';
const ANDROID = 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Mobile Safari/537.36';

async function painel(opcoes){
  const ctx = await nav.newContext(opcoes);
  await ctx.addInitScript(([b, s]) => {
    window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
    if(location.pathname.endsWith('app.html') && !localStorage.getItem('pedihub.sessao'))
      localStorage.setItem('pedihub.sessao', JSON.stringify(s));
  }, [BASE, dono.sessao()]);
  const p = await ctx.newPage();
  p.on('pageerror', e => erros.push(e.message));
  p.on('dialog', d => d.accept());
  await p.goto(BASE + '/app.html');
  await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.saloes), null, { timeout: 20000 });
  await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); irPara('pedidos'); });
  await p.waitForTimeout(600);
  return p;
}
const janela = p => p.evaluate(() => ({
  aberta: document.getElementById('fundo').classList.contains('on'),
  titulo: document.getElementById('modalTitulo').textContent,
  texto: document.getElementById('modalCorpo').textContent.replace(/\s+/g, ' '),
  passos: document.querySelectorAll('#modalCorpo .imp-passos li').length,
  comandos: [...document.querySelectorAll('#modalCorpo .imp-comando textarea')].map(t => t.value),
  botoes: [...document.querySelectorAll('#modalPe button')].map(b => b.textContent.trim()),
}));

secao('1. No computador (Windows)');
const pc = await painel({ viewport:{ width:1280, height:860 }, userAgent: WIN });
await pc.click('#pdAutoImprimir');
await pc.waitForSelector('#fundo.on .imp-passos');
const j1 = await janela(pc);
igual('ligar abre a janela "Imprimir sozinho"', [j1.aberta, j1.titulo], [true, 'Imprimir sozinho']);
igual('fica ligado neste aparelho', await pc.evaluate(() => localStorage.getItem('pedihub.autoimprimir')), '1');
igual('os 5 passos', j1.passos, 5);
verdade('explica a impressora padrão, o atalho, fechar o Chrome e o teste',
  ['Definir como padrão', 'Novo', 'Atalho', 'PediHub Balcão', 'Sair', 'Fixar na barra de tarefas', 'Imprimir um teste']
    .every(x => j1.texto.includes(x)), j1.texto);
igual('o comando do atalho, pronto, com o endereço deste painel', j1.comandos, [
  `"C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe" --kiosk-printing ${BASE}/app.html`,
  `"C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe" --kiosk-printing ${BASE}/app.html`]);
igual('e os botões de teste e de entendi', j1.botoes, ['Imprimir um teste', 'Entendi']);
if(process.env.SAIDA) await pc.screenshot({ path: process.env.SAIDA + '/imprimir-sozinho-pc.png' });
await pc.locator('#modalPe button', { hasText: 'Imprimir um teste' }).click();
await pc.waitForTimeout(300);
verdade('"Imprimir um teste" manda a folha de teste para a impressão',
  /TESTE DE IMPRESSÃO/.test(await pc.evaluate(() => {
    const q = document.getElementById('quadroImpressao');
    return q ? q.contentWindow.document.querySelector('pre').textContent : '';
  })));
await pc.locator('#modalPe button', { hasText: 'Entendi' }).click();

secao('2. O "?" reabre o passo a passo');
await pc.click('.imp-ajuda');
await pc.waitForSelector('#fundo.on .imp-passos');
igual('abre de novo, sem desligar nada', [(await janela(pc)).titulo,
  await pc.evaluate(() => document.getElementById('pdAutoImprimir').checked)], ['Imprimir sozinho', true]);

secao('3. No Mac');
const mac = await painel({ viewport:{ width:1280, height:860 }, userAgent: MAC });
await mac.click('#pdAutoImprimir');
await mac.waitForSelector('#fundo.on .imp-passos');
igual('o comando do Terminal', (await janela(mac)).comandos,
  [`open -na "Google Chrome" --args --kiosk-printing ${BASE}/app.html`]);

secao('4. No celular');
const cel = await painel({ viewport:{ width:412, height:900 }, isMobile:true, hasTouch:true, userAgent: ANDROID });
await cel.evaluate(() => { document.getElementById('pdAutoImprimir').click(); });
await cel.waitForSelector('#fundo.on');
const j4 = await janela(cel);
verdade('diz que no celular sempre pede confirmação, e que é no computador do balcão',
  /computador do balcão/.test(j4.texto) && j4.comandos.length === 0, j4.texto);
if(process.env.SAIDA) await cel.screenshot({ path: process.env.SAIDA + '/imprimir-sozinho-celular.png' });

igual('nenhum erro de JavaScript', erros, []);
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
