/* ===========================================================================
   PediHub — o tamanho (Média, Grande) com o preço cheio

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/tamanho-preco-cheio-tela.test.mjs

   "Nos lanches média e grande fica aparecendo + 8 reais quando é grande.
   É bom aparecer só Grande, e não 30 + 8, e sim 38 reais. Fazer isso em
   todos que têm médio e grande." Vale para qualquer casa: o grupo chamado
   Tamanho, de uma escolha só, com alguma opção paga.
     1. no link, cada tamanho mostra o preço cheio (Média R$ 30,00, Grande
        R$ 38,00); os adicionais continuam "+ R$ 5,00";
     2. no carrinho e no pedido, a escolha sai só "Grande", sem "+ R$ 8,00",
        e sem a linha "R$ 30,00 + adicionais R$ 8,00";
     3. com adicionais de verdade: "CALAFRANGO Grande R$ 38,00 + adicionais
        R$ 5,00";
     4. a notinha e o WhatsApp do pedido, iguais;
     5. o Novo pedido do painel mostra o preço cheio, como o link;
     6. grupo de tamanho sem opção paga e grupo com outro nome: como sempre.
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
const SAIDA = process.env.SAIDA || '';

let passou = 0, falhou = 0;
const ok  = m => { console.log('  ✓ ' + m); passou++; };
const nao = (m, d) => { console.log('  ✗ ' + m + (d ? '\n      ' + d : '')); falhou++; };
// O dinheiro sai com espaço fino ("R$ 38,00"): compara com espaço comum, sem sobra nas pontas.
const norma = x => JSON.parse(JSON.stringify(x).replace(/\u00a0/g, ' ').replace(/ +"/g, '"').replace(/" +/g, '"'));
const igual = (m, a, b) => JSON.stringify(norma(a)) === JSON.stringify(norma(b)) ? ok(m)
  : nao(m, `esperava ${JSON.stringify(b)}, veio ${JSON.stringify(a)}`);
const verdade = (m, c, d) => c ? ok(m) : nao(m, d || 'esperava verdadeiro');
const secao = t => console.log('\n' + t);
const limpo = t => String(t || '').replace(/[\s\u00a0]+/g, ' ').trim();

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

secao('0. Uma lanchonete com lanches de dois tamanhos');
const m = Date.now().toString(36) + Math.floor(Math.random() * 1000);
const dono = aba();
await dono.criarConta({ email:`tamanho-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono do Tamanho',
  telefone:'+5511' + (930000000 + (Date.now() % 9000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Lanches Tamanho ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3393', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id, SLUG = cr[0].slug;
await dono.atualizar('saloes', salaoId, { whatsapp:'(11) 98111-3393', cfg:{ pedidos:{ tempo:'40 min' } } });
const produto = async (nome, preco) => (await dono.inserir('produtos', { salaoId, nome, preco, custo:0, estoque:0,
  ativo:true, vendaOnline:true, categoria:'Lanches' })).id;
const cala = await produto('CALAFRANGO', 30);
const porcao = await produto('PORÇÃO MISTA', 40);
const burguer = await produto('X-BURGUER', 20);
const op = (n, p) => ({ nome: n, preco: String(p) });
await dono.chamar('salvar_opcoes_do_produto', { p_produto: cala, p_gratis_total: null, p_grupos: [
  { nome:'Tamanho', min:1, max:1, regra:'soma', contaGratis:false, opcoes:[op('Média', 0), op('Grande', 8)] },
  { nome:'Adicionais', min:0, max:5, regra:'soma', contaGratis:false, opcoes:[op('Bacon', 5), op('Ovo', 3)] }] });
await dono.chamar('salvar_opcoes_do_produto', { p_produto: porcao, p_gratis_total: null, p_grupos: [
  { nome:'Tamanho', min:1, max:1, regra:'soma', contaGratis:false,
    opcoes:[op('Para 1 pessoa', 0), op('Para 2 pessoas', 14)] }] });
await dono.chamar('salvar_opcoes_do_produto', { p_produto: burguer, p_gratis_total: null, p_grupos: [
  { nome:'Ponto da carne', min:1, max:1, regra:'soma', contaGratis:false, opcoes:[op('Ao ponto', 0), op('Bem passada', 0)] },
  { nome:'Pão', min:1, max:1, regra:'soma', contaGratis:false, opcoes:[op('Comum', 0), op('Australiano', 3)] }] });

const banco = new pg.Client({ host: process.env.PGHOST || '/tmp', port: Number(process.env.PGPORT || 5444),
  user: process.env.PGUSER || 'postgres', database: process.env.PGBANCO || 'app' });
await banco.connect();
const ids = Object.fromEntries((await banco.query(
  `select g.produto_id || ':' || o.nome as k, o.id from public.produto_opcoes o join public.produto_grupos g on g.id = o.grupo_id
    where g.produto_id = any($1)`, [[cala, porcao, burguer]])).rows.map(r => [r.k, r.id]));
const cliente = aba();
const ped = await cliente.chamar('fazer_pedido', { p_slug: SLUG, p_pedido: {
  nome: 'Thais', telefone: '11975330887', entrega: 'retirada', pagamento: 'pix',
  itens: [
    { produto: cala, quantidade: 1, opcoes: [ids[cala + ':Grande']] },
    { produto: cala, quantidade: 1, opcoes: [ids[cala + ':Grande'], ids[cala + ':Bacon']] },
    { produto: cala, quantidade: 1, opcoes: [ids[cala + ':Média']] },
    { produto: burguer, quantidade: 1, opcoes: [ids[burguer + ':Ao ponto'], ids[burguer + ':Australiano']] },
  ] } });
const pedido = Array.isArray(ped) ? ped[0] : ped;
igual('o banco cobra igual: 38 + 43 + 30 + 23 = R$ 134', Number(pedido.total), 134);

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];

/* ── 1. O link ─────────────────────────────────────────────────────────── */
secao('1. No link: o preço cheio em cada tamanho');
const c = await (await nav.newContext({ viewport:{ width:390, height:844 }, isMobile:true, hasTouch:true })).newPage();
c.on('pageerror', e => erros.push('link: ' + e.message));
await c.addInitScript(b => { window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' }; }, BASE);
await c.goto(BASE + '/cardapio.html?salao=' + SLUG);
await c.waitForFunction(() => typeof abrirEscolhaDeOpcoes === 'function' && typeof produtosDaLoja === 'function'
  && produtosDaLoja().length >= 3 && typeof gruposDoItem === 'function', null, { timeout: 30000 });
await c.waitForFunction(id => gruposDoItem(id).length === 2, cala, { timeout: 15000 });
const precos = id => c.evaluate(pid => {
  abrirEscolhaDeOpcoes(pid);
  return [...document.querySelectorAll('#folhaOpcoesCorpo .op-grupo')].map(g => [
    g.querySelector('.op-cabeca b').textContent.trim(),
    [...g.querySelectorAll('.op-item')].map(o => o.querySelector('.op-nome').textContent.trim() + ' ' + o.querySelector('.op-preco').textContent.trim())]);
}, id);
igual('CALAFRANGO: Média R$ 30,00, Grande R$ 38,00; Bacon e Ovo "+ R$"', await precos(cala), [
  ['Tamanho', ['Média R$ 30,00', 'Grande R$ 38,00']], ['Adicionais', ['Bacon + R$ 5,00', 'Ovo + R$ 3,00']]]);
if(SAIDA){ await c.waitForTimeout(400); await c.screenshot({ path: SAIDA + '/tamanho-link.png' }); }
igual('PORÇÃO: Para 1 pessoa R$ 40,00, Para 2 pessoas R$ 54,00', (await precos(porcao))[0][1],
  ['Para 1 pessoa R$ 40,00', 'Para 2 pessoas R$ 54,00']);
igual('outro nome de grupo (Pão, Ponto da carne): como sempre', await precos(burguer), [
  ['Ponto da carne', ['Ao ponto', 'Bem passada']], ['Pão', ['Comum', 'Australiano + R$ 3,00']]]);

secao('2. No carrinho: "Grande", sem "+ R$ 8,00"');
const noCarrinho = await c.evaluate(id => {
  const g = gruposDoItem(id);
  const tam = g.find(x => x.nome === 'Tamanho'), adic = g.find(x => x.nome === 'Adicionais');
  const sel = o => ({ [tam.id]: [tam.opcoes.find(x => x.nome === 'Grande').id] , ...(o ? { [adic.id]: [adic.opcoes.find(x => x.nome === 'Bacon').id] } : {}) });
  const ver = s => {
    const d = Opcoes.detalheDaEscolha(g, s, 30, 'CALAFRANGO');
    const box = document.createElement('div');
    box.innerHTML = Opcoes.htmlDoDetalhe(d, escapar, real, 1);
    return { ops: [...box.querySelectorAll('.it-op')].map(e => e.textContent.replace(/[\s ]+/g, ' ').trim()),
      conta: (box.querySelector('.it-conta') || {}).textContent || '' };
  };
  return { so: ver(sel(false)), comBacon: ver(sel(true)) };
}, cala);
igual('só o tamanho: "Grande" e nenhuma conta embaixo', noCarrinho.so, { ops: ['Grande'], conta: '' });
igual('com Bacon: "Grande", "Bacon + R$ 5,00" e "CALAFRANGO Grande R$ 38,00 + adicionais R$ 5,00"',
  [noCarrinho.comBacon.ops, limpo(noCarrinho.comBacon.conta)],
  [['Grande', 'Bacon + R$ 5,00'], 'CALAFRANGO Grande R$ 38,00 + adicionais R$ 5,00']);

/* ── 3. O painel ───────────────────────────────────────────────────────── */
secao('3. No pedido do painel (Lista)');
const p = await (await nav.newContext({ viewport:{ width:412, height:900 }, isMobile:true, hasTouch:true })).newPage();
p.on('pageerror', e => erros.push('painel: ' + e.message));
p.on('dialog', x => x.accept());
await p.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(location.pathname.endsWith('app.html')) localStorage.setItem('pedihub.sessao', JSON.stringify(s));
}, [BASE, dono.sessao()]);
await p.goto(BASE + '/app.html');
await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.produtos) && bd.produtos.length >= 3, null, { timeout: 20000 });
await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); window.tocarSomDePedido = () => {}; irPara('pedidos'); });
await p.waitForSelector('.pedido-cartao', { timeout: 15000 });
const itens = await p.evaluate(() => [...document.querySelectorAll('.pedido-cartao .pedido-itens > li, .pedido-cartao li')]
  .filter(li => li.querySelector('.it-ops')).map(li => ({
    ops: [...li.querySelectorAll('.it-op')].map(e => e.textContent.replace(/[\s ]+/g, ' ').trim()),
    conta: ((li.querySelector('.it-conta') || {}).textContent || '').replace(/[\s ]+/g, ' ').trim(),
    preco: (li.querySelector(':scope > span:last-child') || {}).textContent || '' })));
igual('CALAFRANGO Grande: só "Grande", R$ 38,00, sem a conta', itens[0], { ops: ['Grande'], conta: '', preco: 'R$ 38,00' });
igual('CALAFRANGO Grande com Bacon: a conta só com o Bacon', itens[1],
  { ops: ['Grande', 'Bacon + R$ 5,00'], conta: 'CALAFRANGO Grande R$ 38,00 + adicionais R$ 5,00', preco: 'R$ 43,00' });
igual('CALAFRANGO Média: "Média", R$ 30,00', itens[2], { ops: ['Média'], conta: '', preco: 'R$ 30,00' });
igual('X-BURGUER com pão australiano: como sempre ("+ R$ 3,00")', itens[3].ops, ['Ao ponto', 'Australiano + R$ 3,00']);
verdade('em nenhum lugar do cartão "Grande + R$ 8,00" nem "adicionais R$ 8,00"',
  !/Grande \+ R\$\s*8|adicionais R\$\s*8,00/.test(limpo(await p.textContent('.pedido-cartao'))));
if(SAIDA){ await p.evaluate(() => document.querySelector('.pedido-cartao').scrollIntoView({ block:'start' }));
  await p.waitForTimeout(300); await (await p.$('.pedido-cartao')).screenshot({ path: SAIDA + '/tamanho-pedido.png' }); }

secao('4. A notinha e o WhatsApp');
const linhas = await p.evaluate(() => pedidosLista[0].itens.map(i => { const x = linhasDoItem(i); return [x.linhas, x.conta]; }));
igual('Grande: "Tamanho:" e "Grande", sem preço; sem conta', linhas[0], [['Tamanho:', '  Grande'], '']);
igual('Grande com Bacon: o Bacon com o preço, a conta só dele', linhas[1],
  [['Tamanho:', '  Grande', 'Adicionais:', '  Bacon (+ R$ 5,00)'], 'CALAFRANGO Grande R$ 38,00 + adicionais R$ 5,00']);

secao('5. O Novo pedido do painel: o preço cheio, como no link');
await p.evaluate(() => { for(const k in npGruposCache) delete npGruposCache[k]; abrirNovoPedido(); });
await p.waitForTimeout(600);
await p.evaluate(id => npAdicionar(id), cala);
await p.waitForSelector('.np-grupo .np-op', { timeout: 10000 });
igual('Tamanho: Média R$ 30,00, Grande R$ 38,00; Adicionais "+ R$"', await p.evaluate(() =>
  [...document.querySelectorAll('.np-grupo')].filter(g => g.querySelector('.np-op')).map(g => [...g.querySelectorAll('.np-op')]
    .map(o => o.querySelector('.np-op-nome').textContent.trim() + ' ' + o.querySelector('.np-op-preco').textContent.trim()))),
  [['Média R$ 30,00', 'Grande R$ 38,00'], ['Bacon + R$ 5,00', 'Ovo + R$ 3,00']]);
await p.evaluate(() => { npEscolha = null; if(typeof fecharModal === 'function') fecharModal(); });

igual('nenhum erro de JavaScript', erros, []);
await banco.end();
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} certos, ${falhou} errados`);
process.exit(falhou ? 1 : 0);
