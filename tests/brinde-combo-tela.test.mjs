/* ===========================================================================
   PediHub — o brinde do combo já vem marcado (opcoes.js: deSaida)

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/brinde-combo-tela.test.mjs

   O dono da Paivas: "quem pedir o combo ganha 1 Fanta 2L laranja". O combo
   ganha o grupo obrigatório "Brinde" com uma opção só, "Fanta Laranja 2L",
   de R$ 0. Não há o que escolher, então a folha já abre com ele marcado, no
   link e no Novo pedido do painel; e ele sai escrito no pedido. O COMBO 8 tem
   também "Escolha os 2 lanches" (pode repetir), que o cliente escolhe.
   Um grupo obrigatório com DUAS opções (o tamanho da batata) continua vazio.

   E o combo com brinde é promoção para o cliente: entra na faixa 🔥 PROMOÇÃO
   da entrada e no "Promoções" do cardápio, com o selo "+ BRINDE" e a linha
   do que vem junto, sem preço riscado. Não entra: o grupo de uma opção só
   que não se chama Brinde (o sabor do suco) e o "brinde" que se paga.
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
const igual = (m, a, b) => JSON.stringify(a) === JSON.stringify(b) ? ok(m)
  : nao(m, `esperava ${JSON.stringify(b)}, veio ${JSON.stringify(a)}`);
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

secao('0. Uma lanchonete com combos e brinde');
const m = Date.now().toString(36) + Math.floor(Math.random() * 1000);
const dono = aba();
await dono.criarConta({ email:`brinde-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono do Combo',
  telefone:'+5511' + (940000000 + (Date.now() % 9000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Combo e Brinde ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3392', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id, SLUG = cr[0].slug;
await dono.atualizar('saloes', salaoId, { cfg:{ pedidos:{ tempo:'40 min' } } });
const produto = async (nome, preco, categoria) => (await dono.inserir('produtos', { salaoId, nome, preco, custo:0, estoque:0,
  ativo:true, vendaOnline:true, categoria })).id;
const combo3 = await produto('COMBO 3', 75, 'Combos');
const combo8 = await produto('COMBO 8', 80, 'Combos');
const batata = await produto('BATATA-FRITA', 35, 'Porções');
const suco = await produto('SUCO', 9, 'Bebidas');
const combo9 = await produto('COMBO 9', 60, 'Combos');
const op = (n, p) => ({ nome: n, preco: String(p) });
const brinde = { nome:'Brinde', min:1, max:1, regra:'soma', contaGratis:false, opcoes:[op('Fanta Laranja 2L', 0)] };
await dono.chamar('salvar_opcoes_do_produto', { p_produto: combo3, p_gratis_total: null, p_grupos: [brinde] });
await dono.chamar('salvar_opcoes_do_produto', { p_produto: combo8, p_gratis_total: null, p_grupos: [
  { nome:'Escolha os 2 lanches', min:2, max:2, regra:'soma', repetir:true, contaGratis:false,
    opcoes:[op('X-Burguer', 0), op('X-Egg', 0), op('X-Salada', 0), op('X-Milho', 0)] }, brinde] });
await dono.chamar('salvar_opcoes_do_produto', { p_produto: batata, p_gratis_total: null, p_grupos: [
  { nome:'Tamanho', min:1, max:1, regra:'soma', contaGratis:false, opcoes:[op('Média', 0), op('Grande', 10)] }] });
await dono.chamar('salvar_opcoes_do_produto', { p_produto: suco, p_gratis_total: null, p_grupos: [
  { nome:'Sabor', min:1, max:1, regra:'soma', contaGratis:false, opcoes:[op('Laranja', 0)] }] });
await dono.chamar('salvar_opcoes_do_produto', { p_produto: combo9, p_gratis_total: null, p_grupos: [
  { nome:'Brinde', min:1, max:1, regra:'soma', contaGratis:false, opcoes:[op('Coca 2L', 5)] }] });
ok('COMBO 3 (só o brinde), COMBO 8 (2 lanches + brinde), a batata (média ou grande), o suco e o COMBO 9');

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];

/* ── 1. O LINK ─────────────────────────────────────────────────────────── */
secao('1. No link do cliente');
const c = await (await nav.newContext({ viewport:{ width:412, height:900 }, isMobile:true, hasTouch:true })).newPage();
c.on('pageerror', e => erros.push('link: ' + e.message));
await c.goto(BASE + '/cardapio.html?salao=' + SLUG);
await c.waitForFunction(id => typeof abrirEscolhaDeOpcoes === 'function' && typeof gruposDoItem === 'function'
  && gruposDoItem(id).length, combo8, { timeout: 20000 });
const marcadas = () => c.$$eval('#folhaOpcoesCorpo .op-item.on .op-nome', e => e.map(x => x.textContent.trim()));
const conta = id => c.evaluate(i => { const r = calcularOpcoes(i, escolhaOpcoes.sel); return { falta: !!r.falta, preco: r.preco, texto: r.texto }; }, id);

await c.evaluate(id => mudarNoCarrinho(id, 1), combo3);
await c.waitForSelector('#folhaOpcoesCorpo');
igual('COMBO 3: a folha abre com a Fanta já marcada', await marcadas(), ['Fanta Laranja 2L']);
igual('e já dá para pôr no pedido: R$ 75, "Brinde: Fanta Laranja 2L"', await conta(combo3),
  { falta: false, preco: 75, texto: 'Brinde: Fanta Laranja 2L' });
await c.click('.op-confirmar');
await c.waitForTimeout(300);

await c.evaluate(id => mudarNoCarrinho(id, 1), combo8);
await c.waitForSelector('#folhaOpcoesCorpo');
igual('COMBO 8: a Fanta marcada, e os lanches para escolher', await marcadas(), ['Fanta Laranja 2L']);
igual('sem os lanches ainda falta escolher', (await conta(combo8)).falta, true);
igual('ao lado dos grupos: "escolha 2" nos lanches e "Incluso" no brinde',
  await c.$$eval('#folhaOpcoesCorpo .op-cabeca span', e => e.map(x => x.textContent.replace(/\s+/g, ' ').trim())),
  ['Obrigatório · escolha 2', 'Incluso']);
const mais = nome => c.evaluate(n => {
  const l = [...document.querySelectorAll('#folhaOpcoesCorpo .op-item')].find(x => x.querySelector('.op-nome').textContent.trim() === n);
  const b = l && l.querySelectorAll('.op-qtd button')[1];
  if(b && !b.disabled) b.click();
}, nome);
await mais('X-Burguer'); await mais('X-Burguer');
const c8 = await conta(combo8);
igual('2x X-Burguer: R$ 80, com o brinde no texto', c8,
  { falta: false, preco: 80, texto: 'Escolha os 2 lanches: 2x X-Burguer · Brinde: Fanta Laranja 2L' });
if(SAIDA){ await c.waitForTimeout(2600); await c.screenshot({ path: path.join(SAIDA, 'brinde-combo-link.png') }); }
await c.click('.op-confirmar');
await c.waitForTimeout(300);
igual('no carrinho, os dois combos com o brinde', await c.evaluate(() => linhasComOpcoes().map(l => [l.nome, l.preco])),
  [['COMBO 3 · Brinde: Fanta Laranja 2L', 75], ['COMBO 8 · Escolha os 2 lanches: 2x X-Burguer · Brinde: Fanta Laranja 2L', 80]]);

await c.evaluate(id => mudarNoCarrinho(id, 1), batata);
await c.waitForSelector('#folhaOpcoesCorpo');
igual('a batata (duas opções): nada vem marcado, o cliente escolhe', await marcadas(), []);
await c.evaluate(() => fecharFolha());

/* ── 1b. A ENTRADA ─────────────────────────────────────────────────────── */
secao('1b. O combo com brinde aparece nas promoções');
const e = await (await nav.newContext({ viewport:{ width:390, height:844 }, isMobile:true, hasTouch:true })).newPage();
e.on('pageerror', x => erros.push('entrada: ' + x.message));
await e.goto(BASE + '/cardapio.html?salao=' + SLUG);
await e.waitForFunction(() => document.querySelectorAll('#capaPromo .promo-cartao').length > 0, null, { timeout: 20000 });
const faixa = await e.$$eval('#capaPromo .promo-cartao', l => l.map(x => x.innerText.replace(/[\s\u00a0]+/g, ' ').trim()));
igual('na faixa da entrada, só os dois combos com brinde', faixa,
  ['+ BRINDE COMBO 3 + Fanta Laranja 2L R$ 75,00', '+ BRINDE COMBO 8 + Fanta Laranja 2L R$ 80,00']);
igual('sem preço riscado (o preço é o mesmo)', await e.$$eval('#capaPromo s', l => l.length), 0);
if(SAIDA){ await e.evaluate(() => { const r = document.getElementById('capaPromo').getBoundingClientRect(); scrollBy(0, r.top - 80); });
  await e.waitForTimeout(400); await e.screenshot({ path: path.join(SAIDA, 'brinde-combo-entrada.png') }); }
await e.click('#capaPromo .promo-tit .link');
await e.waitForSelector('#lojaCats .loja-cat.on');
igual('"Ver todas" abre o cardápio no Promoções', limpo(await e.textContent('#lojaCats .loja-cat.on')), '🔥 Promoções');
const naLoja = await e.$$eval('#listaProdutos .loja-secao[data-k="__promo"] .abre-produto, #listaProdutos > .abre-produto',
  l => l.map(x => x.innerText.replace(/[\s\u00a0]+/g, ' ').trim()));
igual('a seção Promoções tem os dois combos, com "Brinde: Fanta Laranja 2L"',
  naLoja.map(t => t.replace(/ R\$.*/, '')), ['COMBO 3 + BRINDE Brinde: Fanta Laranja 2L', 'COMBO 8 + BRINDE Brinde: Fanta Laranja 2L']);
await e.evaluate(id => abrirProduto(id), combo3);
await e.waitForSelector('#produtoAberto .prod-promo');
igual('a tela do item: o selo e o que vem junto', limpo(await e.innerText('#produtoAberto .prod-promo')), '+ BRINDE Fanta Laranja 2L');
igual('o suco (Sabor, uma opção só) e o COMBO 9 (brinde pago) ficam fora',
  await e.evaluate(([a, b]) => [a, b].map(id => emPromocao(produtosDaLoja().find(p => p.id === id))), [suco, combo9]), [false, false]);
await e.close();

/* ── 2. O PEDIDO ───────────────────────────────────────────────────────── */
secao('2. O pedido sai com o brinde escrito');
const ids = await c.evaluate(() => linhasComOpcoes().map(l => ({ produto: l.produtoId || l.id.split('~')[0], opcoes: l.opcoes })));
const r = await aba().chamar('fazer_pedido', { p_slug: SLUG, p_pedido: {
  nome: 'Lia', telefone: '1197' + String(Date.now() % 10000000).padStart(7, '0'), entrega: 'retirada', pagamento: 'pix',
  itens: ids.map(i => ({ produto: i.produto, quantidade: 1, opcoes: i.opcoes })) } });
const pedido = Array.isArray(r) ? r[0] : r;
igual('o banco cobra R$ 155 (o brinde é R$ 0)', Number(pedido.total), 155);
const banco = new pg.Client({ host: process.env.PGHOST || '/tmp', port: Number(process.env.PGPORT || 5444),
  user: process.env.PGUSER || 'postgres', database: process.env.PGBANCO || 'app' });
await banco.connect();
igual('e grava "Brinde: Fanta Laranja 2L" em cada combo',
  (await banco.query(`select i.nome from public.pedido_itens i join public.pedidos p on p.id = i.pedido_id
                       where p.salao_id = $1 order by i.nome`, [salaoId])).rows.map(x => x.nome),
  ['COMBO 3 — Brinde: Fanta Laranja 2L', 'COMBO 8 — Escolha os 2 lanches: 2x X-Burguer · Brinde: Fanta Laranja 2L']);

/* ── 3. O PAINEL ───────────────────────────────────────────────────────── */
secao('3. No Novo pedido do painel');
const p = await (await nav.newContext({ viewport:{ width:1280, height:900 } })).newPage();
p.on('pageerror', e => erros.push('painel: ' + e.message));
p.on('dialog', x => x.accept());
await p.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(location.pathname.endsWith('app.html')) localStorage.setItem('pedihub.sessao', JSON.stringify(s));
}, [BASE, dono.sessao()]);
await p.goto(BASE + '/app.html');
await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.produtos) && bd.produtos.length >= 3, null, { timeout: 20000 });
await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); irPara('pedidos'); });
await p.waitForTimeout(400);
await p.evaluate(() => { for(const k in npGruposCache) delete npGruposCache[k]; abrirNovoPedido(); });
await p.waitForSelector('#npCardapio .np-item');
await p.evaluate(id => npAdicionar(id), combo3);
await p.waitForFunction(() => !!npEscolha, null, { timeout: 8000 }).catch(() => {});
const npc = await p.evaluate(() => { const r = npCalcular(); return { falta: !!r.falta, preco: r.preco, texto: r.texto }; });
igual('COMBO 3: a Fanta já vem marcada, e dá para pôr no pedido', npc, { falta: false, preco: 75, texto: 'Brinde: Fanta Laranja 2L' });
await p.evaluate(() => npConfirmarEscolha());
await p.waitForTimeout(200);
igual('entra na lista com o brinde', await p.evaluate(() => npItens.map(i => i.texto)), ['Brinde: Fanta Laranja 2L']);
await p.evaluate(id => npAdicionar(id), batata);
await p.waitForFunction(() => !!npEscolha, null, { timeout: 8000 }).catch(() => {});
igual('a batata: nada marcado', await p.evaluate(() => Object.values(npEscolha.sel).flat().length), 0);
igual('e o painel escreve "obrigatório · escolha 1"', limpo(await p.textContent('.np-grupo-t span')), 'obrigatório · escolha 1');
await p.evaluate(() => { npEscolha = null; if(typeof fecharModal === 'function') fecharModal(); });

secao('3b. No Cardápio: o botão "+ Brinde" e o passo a passo');
await p.evaluate(() => irPara('produtos'));
await p.evaluate(id => abrirProduto(id), batata);
await p.waitForFunction(() => document.querySelectorAll('#pGrupos .grupo-op').length === 1, null, { timeout: 10000 });
await p.click('button:has-text("+ Brinde")');
await p.waitForFunction(() => document.querySelectorAll('#pGrupos .grupo-op').length === 2);
igual('"+ Brinde" cria o grupo pronto: obrigatório, uma opção, R$ 0',
  await p.evaluate(() => { const g = gruposEmEdicao[1]; return [g.nome, g.min, g.max, g.opcoes.map(o => [o.nome, o.preco])]; }),
  ['Brinde', 1, 1, [['Refrigerante 2L', 0]]]);
const dica = limpo(await p.textContent('#pGrupos .grupo-op:nth-child(2) .grp-brinde'));
igual('e explica o que acontece no link', /já vem marcado no link/.test(dica) && /selo \+ BRINDE/.test(dica), true);
await p.evaluate(() => { gruposMexidos = false; fecharModal(); });
await p.evaluate(() => ppConferirServidor());
igual('o passo a passo vê o combo com brinde no link (✓ sozinho)', await p.evaluate(() => ppEstado.brinde), true);
await banco.end();

secao('4. Nenhum erro');
igual('nenhum erro de JavaScript', erros, []);
await nav.close();
console.log(`\n${passou} certos, ${falhou} errados`);
process.exit(falhou ? 1 : 0);
