/* ===========================================================================
   PediHub — "2x leite em pó" e os grátis que, passado o limite, cobram (91)

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/gratis-quantidade-tela.test.mjs

   O dono da Paivas, depois do 90: "Explica o que o cliente tem direito. Ao
   invés de selecionar aparecer 1, o cliente pode pedir duas vezes o leite em
   pó. E colocar R$ 2 em cada um: atingiu os 4 do 300 ml, aí sim cobra a mais.
   Tira o kiwi, banana R$ 2, as outras frutas no Premium." O açaí de teste:
   Adicionais (R$ 2, repete), Calda (R$ 2, uma), Frutas (banana R$ 2, repete)
   e Premium (Nutella R$ 8, Manga R$ 3, repete, fora da conta). 4 grátis.
     1. no link: a frase do que o cliente tem direito; − 0 + nos que repetem;
        2x leite em pó + paçoca + calda = "4 de 4" e R$ 16 (tudo grátis);
        a banana entra cobrando R$ 2 ("+ 1 cobrado", R$ 18); o Premium cobra
        à parte (R$ 26); o carrinho diz "2x Leite em pó";
     2. o pedido de verdade, com as escolhas do link, sai pelo mesmo preço;
     3. no Novo pedido do painel: o mesmo contador, a mesma frase, o mesmo
        preço e "2x" no item;
     4. o editor mostra e grava o "pode repetir".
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
await dono.criarConta({ email:`acai91-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono do Açaí 91',
  telefone:'+5511' + (950000000 + (Date.now() % 9000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Açaí 91 ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3391', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id, SLUG = cr[0].slug;
await dono.inserir('produtos', { salaoId, nome:'AÇAÍ 300 ML', preco:16, custo:0, estoque:0, ativo:true, vendaOnline:true, categoria:'Açaí' });
await dono.atualizar('saloes', salaoId, { whatsapp:'(11) 98111-3391', cfg:{ pedidos:{ tempo:'30 min' } } });
const acai = (await dono.lista('produtos', { salaoId }))[0].id;
const op = (n, p) => ({ nome: n, preco: String(p) });
await dono.chamar('salvar_opcoes_do_produto', { p_produto: acai, p_gratis_total: 4, p_grupos: [
  { nome:'Adicionais', min:0, max:20, regra:'soma', repetir:true, contaGratis:true,
    opcoes:[op('Leite em pó', 2), op('Paçoca', 2), op('Granola', 2)] },
  { nome:'Calda', min:0, max:1, regra:'soma', contaGratis:true, opcoes:[op('Chocolate', 2), op('Morango', 2)] },
  { nome:'Frutas', min:0, max:4, regra:'soma', repetir:true, contaGratis:true, opcoes:[op('Banana', 2)] },
  { nome:'Premium', min:0, max:11, regra:'soma', repetir:true, contaGratis:false,
    opcoes:[op('Nutella', 8), op('Manga', 3)] }] });

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];

/* ── 1. O LINK ─────────────────────────────────────────────────────────── */
secao('1. No link do cliente');
const c = await (await nav.newContext({ viewport:{ width:412, height:900 }, isMobile:true, hasTouch:true })).newPage();
c.on('pageerror', e => erros.push('link: ' + e.message));
await c.addInitScript(b => { window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' }; }, BASE);
await c.goto(BASE + '/cardapio.html?salao=' + SLUG);
await c.waitForFunction(() => typeof abrirEscolhaDeOpcoes === 'function' && typeof gruposDoItem === 'function'
  && (bd.produtos || []).length && gruposDoItem(bd.produtos[0].id).length, null, { timeout: 20000 });
await c.evaluate(id => abrirEscolhaDeOpcoes(id), acai);
await c.waitForSelector('#opGratis');
igual('a frase do que o cliente tem direito',
  limpo(await c.textContent('#opGratis .op-gratis-direito')),
  'Você tem 4 itens grátis somando Adicionais, Calda e Frutas. Do 5º em diante, cada um custa R$ 2,00. Premium é cobrado à parte.');
const linha = nome => c.evaluate(n => {
  const l = [...document.querySelectorAll('#folhaOpcoesCorpo .op-item')].find(x => x.querySelector('.op-nome').textContent.trim() === n);
  if(!l) return null;
  const q = l.querySelector('.op-qtd b');
  return { rep: l.classList.contains('op-rep'), qtd: q ? q.textContent.trim() : null,
           preco: l.querySelector('.op-preco').textContent.replace(/\s+/g, ' ').trim() };
}, nome);
igual('o leite em pó tem − 0 +, e "grátis" ao lado', await linha('Leite em pó'), { rep: true, qtd: '0', preco: 'grátis' });
igual('a calda (só uma) continua de tocar', (await linha('Chocolate')).rep, false);
igual('o Premium mostra o preço', (await linha('Nutella')).preco, '+ R$ 8,00');
const mais = nome => c.evaluate(n => {
  const l = [...document.querySelectorAll('#folhaOpcoesCorpo .op-item')].find(x => x.querySelector('.op-nome').textContent.trim() === n);
  const b = l && l.querySelectorAll('.op-qtd button')[1];
  if(b && !b.disabled) b.click();
}, nome);
const tocar = nome => c.evaluate(n => {
  const b = [...document.querySelectorAll('#folhaOpcoesCorpo button.op-item')].find(x => x.querySelector('.op-nome').textContent.trim() === n);
  if(b && !b.disabled) b.click();
}, nome);
const conta = () => c.evaluate(id => calcularOpcoes(id, escolhaOpcoes.sel), acai);
await mais('Leite em pó'); await mais('Leite em pó'); await mais('Paçoca'); await tocar('Chocolate');
igual('2x leite em pó: o contador mostra 2', (await linha('Leite em pó')).qtd, '2');
igual('2x leite em pó + paçoca + calda = "4 de 4", e R$ 16 (tudo grátis)',
  [limpo(await c.textContent('#opGratis .op-gratis-conta')), (await conta()).preco], ['Grátis: 4 de 4', 16]);
igual('acabados os grátis, o preço aparece ao lado', (await linha('Banana')).preco, '+ R$ 2,00');
await mais('Banana');
igual('a banana entra cobrando: "+ 1 cobrado", R$ 18',
  [limpo(await c.textContent('#opGratis .op-gratis-conta')), (await conta()).preco], ['Grátis: 4 de 4 + 1 cobrado', 18]);
await mais('Nutella');
const calc = await conta();
igual('a Nutella (Premium) cobra à parte: R$ 26', calc.preco, 26);
igual('e o texto diz "2x"', calc.texto,
  'Adicionais: 2x Leite em pó, Paçoca · Calda: Chocolate · Frutas: Banana · Premium: Nutella');
if(process.env.SAIDA){
  await c.evaluate(() => document.getElementById('opGratis').scrollIntoView({ block: 'start' }));
  await c.screenshot({ path: process.env.SAIDA + '/gratis-quantidade-link.png' });
}
await c.click('.op-confirmar');
await c.waitForTimeout(300);
igual('no carrinho, a linha com "2x Leite em pó" e R$ 26',
  await c.evaluate(() => linhasComOpcoes().map(l => [l.nome, l.preco])),
  [['AÇAÍ 300 ML · Adicionais: 2x Leite em pó, Paçoca · Calda: Chocolate · Frutas: Banana · Premium: Nutella', 26]]);

/* ── 2. O PEDIDO DE VERDADE ────────────────────────────────────────────── */
secao('2. O pedido de verdade');
const cliente = aba();
const r = await cliente.chamar('fazer_pedido', { p_slug: SLUG, p_pedido: {
  nome: 'Bia', telefone: '1196' + String(Date.now() % 10000000).padStart(7, '0'), entrega: 'retirada', pagamento: 'pix',
  itens: [{ produto: acai, quantidade: 1, opcoes: calc.ids }] } });
const pedido = Array.isArray(r) ? r[0] : r;
igual('o banco cobra o mesmo que o link mostrou: R$ 26', Number(pedido.total), 26);
const banco = new pg.Client({ host: process.env.PGHOST || '/tmp', port: Number(process.env.PGPORT || 5444),
  user: process.env.PGUSER || 'postgres', database: process.env.PGBANCO || 'app' });
await banco.connect();
igual('e grava o item com "2x Leite em pó"',
  (await banco.query(`select i.nome from public.pedido_itens i join public.pedidos p on p.id = i.pedido_id
                       where p.salao_id = $1 order by p.criado_em desc limit 1`, [salaoId])).rows[0].nome,
  'AÇAÍ 300 ML — Adicionais: 2x Leite em pó, Paçoca · Calda: Chocolate · Frutas: Banana · Premium: Nutella');

/* ── 3 e 4. O PAINEL ───────────────────────────────────────────────────── */
const p = await (await nav.newContext({ viewport:{ width:412, height:900 }, isMobile:true, hasTouch:true })).newPage();
p.on('pageerror', e => erros.push('painel: ' + e.message));
p.on('dialog', x => x.accept());
await p.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(location.pathname.endsWith('app.html')) localStorage.setItem('pedihub.sessao', JSON.stringify(s));
}, [BASE, dono.sessao()]);
await p.goto(BASE + '/app.html');
await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.produtos) && bd.produtos.length >= 1, null, { timeout: 20000 });
await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); irPara('pedidos'); });
await p.waitForTimeout(400);

secao('3. No Novo pedido do painel');
await p.evaluate(() => { for(const k in npGruposCache) delete npGruposCache[k]; abrirNovoPedido(); });
await p.waitForSelector('#npCardapio .np-item');
await p.evaluate(id => npAdicionar(id), acai);
await p.waitForSelector('#npGratis');
igual('a mesma frase do direito', limpo(await p.textContent('#npGratis .np-gratis-direito')),
  'Você tem 4 itens grátis somando Adicionais, Calda e Frutas. Do 5º em diante, cada um custa R$ 2,00. Premium é cobrado à parte.');
const npMais = nome => p.evaluate(n => {
  const l = [...document.querySelectorAll('#npFolha .np-op')].find(x => x.querySelector('.np-op-nome').textContent.trim() === n);
  const b = l && l.querySelectorAll('.np-qtd-op button')[1];
  if(b && !b.disabled) b.click();
}, nome);
const npTocar = nome => p.evaluate(n => {
  const b = [...document.querySelectorAll('#npFolha button.np-op')].find(x => x.querySelector('.np-op-nome').textContent.trim() === n);
  if(b && !b.disabled) b.click();
}, nome);
for(const n of ['Leite em pó', 'Leite em pó', 'Paçoca']) await npMais(n);
await npTocar('Chocolate'); await npMais('Banana'); await npMais('Nutella');
const npc = await p.evaluate(() => npCalcular());
igual('o mesmo preço (R$ 26) e o mesmo texto', [npc.preco, npc.texto],
  [26, 'Adicionais: 2x Leite em pó, Paçoca · Calda: Chocolate · Frutas: Banana · Premium: Nutella']);
igual('o contador do painel: "4 de 4 + 1 cobrado"', limpo(await p.textContent('#npGratis .np-gratis-conta')), 'Grátis: 4 de 4 + 1 cobrado');

secao('4. O editor');
await p.evaluate(() => { npEscolha = null; npPintarEscolha(); fecharModal(); irPara('produtos'); });
await p.waitForTimeout(400);
await p.evaluate(id => abrirProduto(id), acai);
await p.waitForFunction(() => document.querySelectorAll('#pGrupos .grupo-op').length === 4, null, { timeout: 10000 });
igual('o "pode repetir" aparece marcado em Adicionais, Frutas e Premium (a Calda, não)',
  await p.$$eval('#pGrupos .grp-repetir input', e => e.map(x => x.checked)), [true, false, true, true]);
await p.evaluate(() => document.querySelectorAll('#pGrupos .grp-repetir input')[1].click());   // a Calda passa a repetir
await p.evaluate(() => { const g = gruposEmEdicao[1]; g.max = 3; gruposMexidos = true; });
await p.evaluate(id => salvarProduto(id), acai);
await p.waitForTimeout(1500);
igual('e grava (a Calda repete, até 3)',
  (await banco.query(`select string_agg(nome || '=' || repetir, ' ' order by ordem) from public.produto_grupos where produto_id = $1`, [acai])).rows[0].string_agg,
  'Adicionais=true Calda=true Frutas=true Premium=true');
await banco.end();

igual('nenhum erro de JavaScript', erros, []);
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
