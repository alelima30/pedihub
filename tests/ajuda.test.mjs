/* ===========================================================================
   PediHub — "Precisa de ajuda?": o botão Suporte do painel

     bash tests/bancada/subir.sh
     PLAYWRIGHT=… node tests/ajuda.test.mjs

   ── O PEDIDO ───────────────────────────────────────────────────────────────
   Quem trava e não tem a quem perguntar, desiste. Um botão que abre o
   chamado com o suporte do PediHub (96_chamados; o tests/chamados-tela
   cobre o caminho inteiro). Era o WhatsApp; o dono pediu "outra coisa".

   ── O QUE ESTE ARQUIVO PROTEGE ─────────────────────────────────────────────
     1. O botão está no topo, à vista no celular, e com tamanho de dedo.
     2. Abre o chamado (e não o WhatsApp), já dizendo o restaurante e a tela em
        que a pessoa está — e a tela é a de AGORA, não a de quando o painel abriu.
     3. Também está no menu, e não cobre nada da tela de Pedidos.
   =========================================================================== */
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const exigir = createRequire(import.meta.url);
const { chromium } = exigir(process.env.PLAYWRIGHT || 'playwright');
const CHROMIUM = process.env.CHROMIUM || '/opt/pw-browsers/chromium';
const RAIZ = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const BASE = process.env.BANCADA || 'http://127.0.0.1:8123';
const NUMERO = '5511963659620';

let passou = 0, falhou = 0;
const ok  = m => { console.log('  ✓ ' + m); passou++; };
const nao = (m, d) => { console.log('  ✗ ' + m + (d ? '\n      ' + d : '')); falhou++; };
const verdade = (m, c, d) => c ? ok(m) : nao(m, d);
const igual_ = (m, a, b) => a === b ? ok(m) : nao(m, `esperava ${JSON.stringify(b)}, veio ${JSON.stringify(a)}`);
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

const marca = Date.now().toString(36) + Math.floor(Math.random()*1000);
const d = novaAba();
await d.criarConta({ email:`ajuda-${marca}@teste.com`, senha:'minhasenhaboa',
  nome:'Dona Ajuda', telefone:'+5511' + (100000000 + Math.floor(Math.random()*89999999)) });
const NOME = 'Studio Ajuda ' + marca;
await d.chamar('criar_salao', { p_nome_salao: NOME, p_tipo:'salao',
  p_telefone:'(11) 3333-4444', p_documento:null, p_origem:null });

const nav = await chromium.launch({ executablePath: CHROMIUM });
const ctx = await nav.newContext({ viewport:{ width:390, height:844 }, isMobile:true, hasTouch:true });
const p = await ctx.newPage();
const erros = []; p.on('pageerror', e => erros.push(e.message));
await p.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  localStorage.setItem('pedihub.sessao', JSON.stringify(s));
}, [BASE, d.sessao()]);
await p.goto(BASE + '/app.html'); await p.waitForTimeout(3500);
await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); });
await p.waitForTimeout(1200);

// O botão abre a janela do chamado: o que se mede é o que ela diz que vai junto.
const abrir = async (sel) => {
  await p.evaluate(() => { try{ fecharModal(); }catch(e){} });
  await p.click(sel);
  await p.waitForFunction(() => /Vai junto|Chamado #|Suporte/.test(document.getElementById('modalTitulo').textContent || '')
    && document.querySelector('#modalCorpo .sup-vai, #modalCorpo .sup-lista'), null, { timeout: 10000 }).catch(() => {});
  return p.evaluate(() => ({ titulo: document.getElementById('modalTitulo').textContent.trim(),
    vai: ((document.querySelector('#modalCorpo .sup-vai') || {}).textContent || '').replace(/\s+/g, ' ').trim() }));
};
const abasNovas = [];
ctx.on('page', x => abasNovas.push(x.url()));

secao('1) No topo, à vista no celular');
const bt = await p.evaluate(() => {
  const a = document.getElementById('btAjuda');
  if(!a) return null;
  const r = a.getBoundingClientRect();
  return { visivel: a.offsetParent !== null, alto: r.height, topo: r.top,
           noTopo: !!a.closest('.topo'), txt: a.textContent.trim(),
           fone: !!a.querySelector('svg rect') && !a.querySelector('path[fill="currentColor"]') };
});
verdade('o botão "Suporte" existe e aparece, com o fone', bt && bt.visivel && /Suporte/.test(bt.txt) && bt.fone, JSON.stringify(bt));
verdade('mora no topo da tela (não flutua por cima da agenda)', bt && bt.noTopo && bt.topo < 80, JSON.stringify(bt));
verdade('com tamanho de dedo (44px)', bt && bt.alto >= 44, JSON.stringify(bt));

secao('2) Abre o chamado com o suporte, dizendo o restaurante e a tela');
let u = await abrir('#btAjuda');
igual_('abre a janela do chamado novo, no próprio painel', u.titulo, 'Novo chamado');
verdade('o chamado já leva o restaurante', u.vai.includes(NOME), u.vai);
verdade('e a tela em que a pessoa está', /tela Pedidos/.test(u.vai), u.vai);
await p.evaluate(() => { fecharModal(); irPara('clientes'); }); await p.waitForTimeout(900);
u = await abrir('#btAjuda');
verdade('trocou de tela, o chamado acompanha (Clientes)', /tela Clientes/.test(u.vai), u.vai);
verdade('e nada abriu o WhatsApp', abasNovas.length === 0, abasNovas.join(' '));
await p.evaluate(() => fecharModal());

secao('3) Também no menu');
await p.evaluate(() => alternarLateral()); await p.waitForTimeout(600);
const lat = await p.evaluate(() => {
  const a = document.getElementById('latAjuda');
  return a && { visivel: a.offsetParent !== null, txt: a.textContent.trim(), fone: !!a.querySelector('svg rect') };
});
verdade('"Suporte" no menu, com o fone', lat && lat.visivel && /Suporte/.test(lat.txt) && lat.fone, JSON.stringify(lat));
u = await abrir('#latAjuda');
verdade('e abre o mesmo chamado, com o restaurante', u.titulo === 'Novo chamado' && u.vai.includes(NOME), JSON.stringify(u));

verdade('sem erro de JavaScript', erros.length === 0, erros.slice(0, 3).join(' | '));
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} verificações do botão de ajuda${falhou ? `, ${falhou} falharam.` : '.'}`);
process.exit(falhou ? 1 : 0);
