/* ===========================================================================
   PediHub — "4 itens grátis no total", na tela (90_gratis_no_total)

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/gratis-total-tela.test.mjs

   "No açaí, o dono da Paivas falou que são 4 itens grátis no total, mas temos
   as caldas e a banana, que não pagam nada — e o sistema pega a lista dos 4,
   a calda e a banana. Como deixar configurável e correto?" O açaí de teste é
   o da Paivas: Adicionais grátis (até 4), Calda (1), Frutas (banana R$ 0,
   kiwi R$ 6) e Retirar (R$ 0, fora da conta).
     1. o editor do item: "Itens grátis no total" com o 4, e cada grupo com
        "Entra na conta dos 4 grátis" (o Retirar, desmarcado);
     2. no link: "Grátis: 0 de 4, somando Adicionais grátis, Calda e Frutas";
        3 da lista + calda = "4 de 4", e a banana e o resto da lista travam —
        o kiwi (pago) e o Retirar, não; com o kiwi, R$ 21;
     3. no Novo pedido do painel: o mesmo contador e a mesma trava;
     4. o editor grava: 5 no total e as Frutas fora da conta chegam ao banco.
   =========================================================================== */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';
import pg from './pg.mjs';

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
const limpo = t => String(t || '').replace(/\s+/g, ' ').trim();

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
await dono.criarConta({ email:`acai-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono do Açaí',
  telefone:'+5511' + (940000000 + (Date.now() % 9000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Açaí do Teste ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3390', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id, SLUG = cr[0].slug;
await dono.inserir('produtos', { salaoId, nome:'AÇAÍ 300 ML', preco:15, custo:0, estoque:0, ativo:true, vendaOnline:true, categoria:'Açaí' });
await dono.atualizar('saloes', salaoId, { whatsapp:'(11) 98111-3390', cfg:{ pedidos:{ tempo:'30 min' } } });
const acai = (await dono.lista('produtos', { salaoId }))[0].id;
const op = n => ({ nome: n, preco: '0' });
await dono.chamar('salvar_opcoes_do_produto', { p_produto: acai, p_gratis_total: 4, p_grupos: [
  { nome:'Adicionais grátis', min:0, max:4, regra:'soma', opcoes:['Leite condensado', 'Paçoca', 'Granola', 'Leite em pó', 'Aveia'].map(op) },
  { nome:'Calda', min:0, max:1, regra:'soma', opcoes:['Chocolate', 'Morango'].map(op) },
  { nome:'Frutas', min:0, max:4, regra:'soma', opcoes:[op('Banana'), { nome:'Kiwi', preco:'6' }] },
  { nome:'Retirar', min:0, max:3, regra:'soma', contaGratis:false, opcoes:[op('Sem granola')] }] });

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];

/* ── 2. O LINK ─────────────────────────────────────────────────────────── */
secao('2. No link do cliente');
const c = await (await nav.newContext({ viewport:{ width:412, height:900 }, isMobile:true, hasTouch:true })).newPage();
c.on('pageerror', e => erros.push('link: ' + e.message));
await c.addInitScript(b => { window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' }; }, BASE);
await c.goto(BASE + '/cardapio.html?salao=' + SLUG);
await c.waitForFunction(() => typeof abrirEscolhaDeOpcoes === 'function' && typeof gruposDoItem === 'function'
  && (bd.produtos || []).length && gruposDoItem(bd.produtos[0].id).length, null, { timeout: 20000 });
await c.evaluate(id => abrirEscolhaDeOpcoes(id), acai);
await c.waitForSelector('#opGratis');
igual('o contador começa em 0 de 4, e diz o que o cliente tem direito',
  limpo(await c.textContent('#opGratis')),
  'Grátis: 0 de 4 Você tem 4 itens grátis somando Adicionais grátis, Calda e Frutas. Do 5º em diante, cada um custa o preço ao lado.');
const tocar = nome => c.evaluate(n => {
  const b = [...document.querySelectorAll('#folhaOpcoesCorpo .op-item')].find(x => x.querySelector('.op-nome').textContent.trim() === n);
  if(b && !b.disabled) b.click();
}, nome);
for(const n of ['Leite condensado', 'Paçoca', 'Granola', 'Chocolate']) await tocar(n);
await c.waitForTimeout(200);
igual('3 da lista + calda: "4 de 4"', limpo(await c.textContent('#opGratis b')), '4 de 4');
const parados = await c.evaluate(() => [...document.querySelectorAll('#folhaOpcoesCorpo .op-item')]
  .filter(b => b.disabled).map(b => b.querySelector('.op-nome').textContent.trim()));
igual('a banana e o resto da lista travam (a outra calda, não: trocar uma pela outra não muda a conta)',
  parados.sort(), ['Aveia', 'Banana', 'Leite em pó'].sort());
await tocar('Banana');
igual('tocar na banana não passa dos 4', limpo(await c.textContent('#opGratis b')), '4 de 4');
await tocar('Kiwi'); await tocar('Sem granola');
const calc = await c.evaluate(id => calcularOpcoes(id, escolhaOpcoes.sel), acai);
igual('o kiwi (pago) e o "Sem granola" (fora da conta) entram: R$ 21, sem falta', [calc.preco, calc.falta], [21, null]);
if(process.env.SAIDA){
  await c.evaluate(() => document.getElementById('opGratis').scrollIntoView({ block: 'start' }));
  await c.screenshot({ path: process.env.SAIDA + '/gratis-link.png' });
}
await tocar('Paçoca');
/* 91: o kiwi, que está num grupo da conta, ocupa o lugar que sobrou (os
   grátis são os mais caros) e sai de graça; a banana destrava. */
igual('tirando um, o kiwi ocupa o lugar livre (4 de 4, R$ 15) e a banana destrava', [limpo(await c.textContent('#opGratis b')),
  await c.evaluate(id => calcularOpcoes(id, escolhaOpcoes.sel).preco, acai),
  await c.evaluate(() => [...document.querySelectorAll('#folhaOpcoesCorpo .op-item')]
    .find(b => b.querySelector('.op-nome').textContent.trim() === 'Banana').disabled)], ['4 de 4', 15, false]);

/* ── 1, 3 e 4. O PAINEL ────────────────────────────────────────────────── */
const p = await (await nav.newContext({ viewport:{ width:412, height:900 }, isMobile:true, hasTouch:true })).newPage();
p.on('pageerror', e => erros.push('painel: ' + e.message));
p.on('dialog', x => x.accept());
await p.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(location.pathname.endsWith('app.html')) localStorage.setItem('pedihub.sessao', JSON.stringify(s));
}, [BASE, dono.sessao()]);
await p.goto(BASE + '/app.html');
await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.produtos) && bd.produtos.length >= 1, null, { timeout: 20000 });
await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); irPara('produtos'); });

secao('1. O editor do item');
await p.evaluate(id => abrirProduto(id), acai);
await p.waitForFunction(() => document.querySelectorAll('#pGrupos .grupo-op').length === 4, null, { timeout: 10000 });
igual('"Itens grátis no total" com o 4', await p.inputValue('#pGratisTotal'), '4');
igual('cada grupo com "Entra na conta dos 4 grátis" (o Retirar, desmarcado)',
  await p.$$eval('#pGrupos .grp-conta-gratis input', e => e.map(x => x.checked)), [true, true, true, false]);

secao('4. O editor grava');
await p.fill('#pGratisTotal', '5');
await p.evaluate(() => { const ch = document.querySelectorAll('#pGrupos .grp-conta-gratis input')[2]; ch.click(); });
await p.evaluate(id => salvarProduto(id), acai);
await p.waitForTimeout(1500);
const banco = new pg.Client({ host: process.env.PGHOST || '/tmp', port: Number(process.env.PGPORT || 5444),
  user: process.env.PGUSER || 'postgres', database: process.env.PGBANCO || 'app' });
await banco.connect();
igual('o 5 chegou ao banco', (await banco.query(`select gratis_total from public.produtos where id = $1`, [acai])).rows[0].gratis_total, 5);
igual('e as Frutas, fora da conta', (await banco.query(`select string_agg(nome || '=' || conta_gratis, ' ' order by ordem)
  from public.produto_grupos where produto_id = $1`, [acai])).rows[0].string_agg,
  'Adicionais grátis=true Calda=true Frutas=false Retirar=false');
await banco.end();

secao('3. No Novo pedido do painel');
await p.evaluate(() => { fecharModal(); irPara('pedidos'); });
await p.waitForTimeout(500);
await p.evaluate(() => { for(const k in npGruposCache) delete npGruposCache[k]; abrirNovoPedido(); });
await p.waitForSelector('#npCardapio .np-item');
await p.evaluate(id => npAdicionar(id), acai);
await p.waitForSelector('#npGratis');
igual('o contador do painel: 0 de 5, somando Adicionais grátis e Calda (Frutas, à parte)',
  limpo(await p.textContent('#npGratis')), 'Grátis: 0 de 5 Você tem 5 itens grátis somando Adicionais grátis e Calda. Frutas é cobrado à parte.');
const npTocar = nome => p.evaluate(n => {
  const b = [...document.querySelectorAll('#npFolha .np-op')].find(x => x.querySelector('.np-op-nome').textContent.trim() === n);
  if(b && !b.disabled) b.click();
}, nome);
for(const n of ['Leite condensado', 'Paçoca', 'Granola', 'Leite em pó', 'Chocolate']) await npTocar(n);
igual('4 da lista + calda: "5 de 5"', limpo(await p.textContent('#npGratis b')), '5 de 5');
igual('a Aveia trava; a Banana (agora fora da conta) e o Kiwi, não',
  await p.evaluate(() => ['Aveia', 'Banana', 'Kiwi'].map(n => [...document.querySelectorAll('#npFolha .np-op')]
    .find(b => b.querySelector('.np-op-nome').textContent.trim() === n).disabled)), [true, false, false]);

igual('nenhum erro de JavaScript', erros, []);
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
