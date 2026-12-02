/* ===========================================================================
   PediHub — o que saiu grátis e o que foi cobrado, para o atendente (92)

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/detalhe-gratis-tela.test.mjs

   O dono da Paivas, com o print do cartão do pedido: "tem que estar
   especificado para o atendente o que é grátis e o que é pago, sair até na
   notinha, tudo certinho detalhado, para não dar erro, e para puxar no
   relatório depois". O açaí de 500 ml (R$ 24, 5 grátis): Adicionais a R$ 2
   (repete, entra na conta) e Premium (Nutella R$ 8, fora da conta).
     1. o cartão do pedido: cada escolha com "grátis" ou "+ R$ 2,00", o grupo
        com a conta ("5 grátis, 2 cobrados") e de onde sai o preço do item;
        a escolha que saiu metade de graça diz "1 grátis, 1 a R$ 2,00";
     2. a notinha da cozinha e o resumo do WhatsApp dizem o mesmo;
     3. o pedido de antes do 92 (sem o detalhe) continua organizado;
     4. o relatório tem a parte dos adicionais: quantos, grátis, cobrados, R$;
     5. o cliente vê o mesmo no acompanhamento (94) e no carrinho, antes de pedir.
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
const limpo = t => String(t || '').replace(/[\s ]+/g, ' ').trim();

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
await dono.criarConta({ email:`acai92-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono do Açaí 92',
  telefone:'+5511' + (940000000 + (Date.now() % 9000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Açaí 92 ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3392', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id, SLUG = cr[0].slug;
await dono.inserir('produtos', { salaoId, nome:'AÇAÍ 500 ML', preco:24, custo:0, estoque:0, ativo:true, vendaOnline:true, categoria:'Açaí' });
await dono.atualizar('saloes', salaoId, { whatsapp:'(11) 98111-3392', cfg:{ pedidos:{ tempo:'30 min' } } });
const acai = (await dono.lista('produtos', { salaoId }))[0].id;
const op = (n, p) => ({ nome: n, preco: String(p) });
await dono.chamar('salvar_opcoes_do_produto', { p_produto: acai, p_gratis_total: 5, p_grupos: [
  { nome:'Adicionais', min:0, max:20, regra:'soma', repetir:true, contaGratis:true,
    opcoes:[op('Leite condensado', 2), op('Farinha láctea', 2), op('Paçoca', 2), op('Aveia', 2),
            op('Neston', 2), op('Sucrilhos', 2)] },
  { nome:'Premium', min:0, max:5, regra:'soma', repetir:true, contaGratis:false, opcoes:[op('Nutella', 8)] }] });

const banco = new pg.Client({ host: process.env.PGHOST || '/tmp', port: Number(process.env.PGPORT || 5444),
  user: process.env.PGUSER || 'postgres', database: process.env.PGBANCO || 'app' });
await banco.connect();
const ids = Object.fromEntries((await banco.query(
  `select o.nome, o.id from public.produto_opcoes o join public.produto_grupos g on g.id = o.grupo_id
    where g.produto_id = $1`, [acai])).rows.map(r => [r.nome, r.id]));
const cliente = aba();
const pedir = async (nome, escolhas) => {
  const r = await cliente.chamar('fazer_pedido', { p_slug: SLUG, p_pedido: {
    nome, telefone: '1196' + String((Date.now() + nome.length) % 10000000).padStart(7, '0'),
    entrega: 'retirada', pagamento: 'pix',
    itens: [{ produto: acai, quantidade: 1, opcoes: escolhas.map(n => ids[n]) }] } });
  const x = Array.isArray(r) ? r[0] : r;
  // fazer_pedido devolve o número e o token; o id vem do banco.
  x.id = (await banco.query('select id from public.pedidos where salao_id = $1 and numero = $2',
    [salaoId, x.numero])).rows[0].id;
  return x;
};
// O açaí do print: 7 adicionais (5 grátis) e uma Nutella.
const p1 = await pedir('Paiva', ['Leite condensado', 'Farinha láctea', 'Paçoca', 'Paçoca', 'Aveia',
  'Neston', 'Sucrilhos', 'Nutella']);
// 4x leite condensado e 2x sucrilhos: o 6º sai cobrado, e é um dos sucrilhos.
const p2 = await pedir('Bia', ['Leite condensado', 'Leite condensado', 'Leite condensado', 'Leite condensado',
  'Sucrilhos', 'Sucrilhos']);
// Um pedido "de antes do 92": a lista sem o detalhe.
const p3 = await pedir('Caio', ['Aveia']);
await banco.query(`update public.pedido_itens set opcoes = '[{"grupo":"Adicionais","opcoes":["Aveia"]}]'::jsonb
                    where pedido_id = $1`, [p3.id]);
igual('os preços do banco: R$ 36 (24 + 2 adicionais + Nutella), R$ 26 e R$ 24',
  [Number(p1.total), Number(p2.total), Number(p3.total)], [36, 26, 24]);

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
const p = await (await nav.newContext({ viewport:{ width:412, height:900 }, isMobile:true, hasTouch:true })).newPage();
p.on('pageerror', e => erros.push(e.message));
p.on('dialog', x => x.accept());
await p.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(location.pathname.endsWith('app.html')) localStorage.setItem('pedihub.sessao', JSON.stringify(s));
}, [BASE, dono.sessao()]);
await p.goto(BASE + '/app.html');
await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.saloes), null, { timeout: 20000 });
await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); irPara('pedidos'); });
await p.waitForFunction(n => document.querySelectorAll('.pedido-cartao').length >= n, 3, { timeout: 15000 });

const cartao = id => p.evaluate(pid => {
  const c = document.querySelector(`.pedido-cartao[data-pedido="${pid}"]`);
  if(!c) return null;
  const t = e => e ? e.textContent.replace(/[\s ]+/g, ' ').trim() : null;
  return {
    grupos: [...c.querySelectorAll('.it-op-grupo > em')].map(t),
    etiquetas: [...c.querySelectorAll('.it-op')].map(e => [t(e), (e.className.match(/it-(gratis|pago|misto)/) || [])[1] || '']),
    conta: t(c.querySelector('.it-conta')),
  };
}, id);

secao('1. O cartão do pedido, para o atendente');
const c1 = await cartao(p1.id);
igual('o grupo diz a conta, e o Premium (fora da conta) não',
  c1 && c1.grupos, ['Adicionais · 5 grátis, 2 cobrados', 'Premium']);
igual('cada escolha com "grátis" (verde) ou "+ R$ 2,00" (cobrada)', c1 && c1.etiquetas, [
  ['Leite condensado grátis', 'gratis'], ['Farinha láctea grátis', 'gratis'], ['2x Paçoca grátis', 'gratis'],
  ['Aveia grátis', 'gratis'], ['Neston + R$ 2,00', 'pago'], ['Sucrilhos + R$ 2,00', 'pago'],
  ['Nutella + R$ 8,00', 'pago']]);
igual('e de onde sai o preço: o açaí mais os adicionais cobrados',
  c1 && c1.conta, 'AÇAÍ 500 ML R$ 24,00 + adicionais R$ 12,00');
const c2 = await cartao(p2.id);
igual('a escolha que saiu metade de graça: "1 grátis, 1 a R$ 2,00"', c2 && c2.etiquetas, [
  ['4x Leite condensado grátis', 'gratis'], ['2x Sucrilhos 1 grátis, 1 a R$ 2,00', 'misto']]);
igual('o grupo: 5 grátis, 1 cobrado', c2 && c2.grupos, ['Adicionais · 5 grátis, 1 cobrado']);
if(process.env.SAIDA){
  await p.evaluate(id => document.querySelector(`.pedido-cartao[data-pedido="${id}"]`).scrollIntoView({ block: 'start' }), p1.id);
  await p.screenshot({ path: process.env.SAIDA + '/detalhe-gratis-cartao.png' });
}

secao('2. A notinha e o WhatsApp');
await p.evaluate(id => imprimirPedido(id), p1.id);
await p.waitForTimeout(150);
const nota = (await p.evaluate(() => {
  const q = document.getElementById('quadroImpressao');
  return q ? q.contentWindow.document.querySelector('pre').textContent : '';
})).replace(/ /g, ' ').split('\n');
const trecho = nota.slice(nota.findIndex(l => /^1x AÇAÍ/.test(l)), nota.findIndex(l => /^1x AÇAÍ/.test(l)) + 12);
igual('a notinha: o grupo com a conta, cada escolha com grátis ou o preço, e a conta do item', trecho, [
  '1x AÇAÍ 500 ML  R$ 36,00',
  '   Adicionais (5 grátis, 2 cobrados):',
  '     Leite condensado (grátis)',
  '     Farinha láctea (grátis)',
  '     2x Paçoca (grátis)',
  '     Aveia (grátis)',
  '     Neston (+ R$ 2,00)',
  '     Sucrilhos (+ R$ 2,00)',
  '   Premium:',
  '     Nutella (+ R$ 8,00)',
  '   = AÇAÍ 500 ML R$ 24,00 + adicionais R$ 12,00',
  '']);
const zap = (await p.evaluate(id => mensagemDoPedidoZap(pedidosLista.find(x => x.id === id), ''), p1.id))
  .replace(/ /g, ' ').split('\n');
const z0 = zap.findIndex(l => /AÇAÍ 500 ML_/.test(l));
igual('o WhatsApp: o mesmo detalhe', zap.slice(z0, z0 + 12), [
  '*1x* _AÇAÍ 500 ML_ *(R$ 36,00)*',
  '• Adicionais (5 grátis, 2 cobrados):',
  '   ◦ Leite condensado (grátis)',
  '   ◦ Farinha láctea (grátis)',
  '   ◦ 2x Paçoca (grátis)',
  '   ◦ Aveia (grátis)',
  '   ◦ Neston (+ R$ 2,00)',
  '   ◦ Sucrilhos (+ R$ 2,00)',
  '• Premium:',
  '   ◦ Nutella (+ R$ 8,00)',
  '_AÇAÍ 500 ML R$ 24,00 + adicionais R$ 12,00_',
  '']);

secao('3. O pedido de antes do 92');
const c3 = await cartao(p3.id);
igual('continua organizado, só sem as marcas', c3 && [c3.grupos, c3.etiquetas, c3.conta],
  [['Adicionais'], [['Aveia', '']], null]);
await p.evaluate(id => imprimirPedido(id), p3.id);
await p.waitForTimeout(150);
const nota3 = await p.evaluate(() => document.getElementById('quadroImpressao').contentWindow.document.querySelector('pre').textContent);
verdade('e a notinha dele, a de sempre', /\n   Adicionais: Aveia\n/.test(nota3), nota3);

secao('4. O relatório dos adicionais');
await banco.query(`update public.pedidos set status = 'entregue', entregue_em = now() where id = any($1::uuid[])`,
  [[p1.id, p2.id, p3.id]]);
await p.evaluate(() => irPara('relatorios'));
await p.waitForSelector('#relAdicionais', { timeout: 15000 });
const rel = await p.evaluate(() => {
  const h = document.getElementById('relAdicionais');
  const k = h.nextElementSibling, t = k.nextElementSibling;
  const txt = e => e.textContent.replace(/[\s ]+/g, ' ').trim();
  return {
    kpis: [...k.querySelectorAll('.kpi')].map(x => txt(x.querySelector('.v')) + ' ' + txt(x.querySelector('.r'))),
    linhas: [...t.querySelectorAll('tbody tr')].map(tr => [...tr.cells].map(txt)),
  };
});
igual('os números do período: 14 servidos, 10 de graça, 4 cobrados, R$ 14 a mais', rel.kpis,
  ['14 adicionais servidos', '10 de graça', '4 cobrados', 'R$ 14,00 rendeu nos adicionais']);
igual('a tabela: cada adicional com qtd, grátis, cobrados e R$ (o mais pedido primeiro)',
  rel.linhas.filter(l => /^(Leite condensado|Sucrilhos|Nutella|Paçoca)/.test(l[0])), [
    ['Leite condensado Adicionais', '5', '5', '0', 'R$ 0,00'],
    ['Sucrilhos Adicionais', '3', '1', '2', 'R$ 4,00'],
    ['Paçoca Adicionais', '2', '2', '0', 'R$ 0,00'],
    ['Nutella Premium', '1', '0', '1', 'R$ 8,00']]);
if(process.env.SAIDA){
  await p.evaluate(() => document.getElementById('relAdicionais').scrollIntoView({ block: 'start' }));
  await p.screenshot({ path: process.env.SAIDA + '/detalhe-gratis-relatorio.png' });
}

secao('5. O cliente vê o mesmo (94): no acompanhamento e no carrinho');
const c = await (await nav.newContext({ viewport:{ width:412, height:900 }, isMobile:true, hasTouch:true })).newPage();
c.on('pageerror', e => erros.push('link: ' + e.message));
await c.addInitScript(b => { window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' }; }, BASE);
const token1 = (await banco.query('select token from public.pedidos where id = $1', [p1.id])).rows[0].token;
await c.goto(BASE + '/cardapio.html?salao=' + SLUG + '&pedido=' + token1);
await c.waitForFunction(() => typeof tela !== 'undefined' && tela === 'acompanhar'
  && document.querySelector('#acompanharCorpo .it-op'), null, { timeout: 20000 });
const doCliente = await c.evaluate(() => {
  const t = e => e ? e.textContent.replace(/[\s\u00a0]+/g, ' ').trim() : null;
  const corpo = document.getElementById('acompanharCorpo');
  return { grupos: [...corpo.querySelectorAll('.it-op-grupo > em')].map(t),
           etiquetas: [...corpo.querySelectorAll('.it-op')].map(e => [t(e), (e.className.match(/it-(gratis|pago|misto)/) || [])[1] || '']),
           conta: t(corpo.querySelector('.it-conta')) };
});
igual('no acompanhamento: o grupo com a conta', doCliente.grupos, ['Adicionais · 5 grátis, 2 cobrados', 'Premium']);
igual('cada adicional com "grátis" ou "+ R$ 2,00", como o atendente vê', doCliente.etiquetas, [
  ['Leite condensado grátis', 'gratis'], ['Farinha láctea grátis', 'gratis'], ['2x Paçoca grátis', 'gratis'],
  ['Aveia grátis', 'gratis'], ['Neston + R$ 2,00', 'pago'], ['Sucrilhos + R$ 2,00', 'pago'],
  ['Nutella + R$ 8,00', 'pago']]);
igual('e de onde sai o preço', doCliente.conta, 'AÇAÍ 500 ML R$ 24,00 + adicionais R$ 12,00');
if(process.env.SAIDA){
  await c.evaluate(() => document.querySelector('#acompanharCorpo .it-ops').scrollIntoView({ block: 'center' }));
  await c.screenshot({ path: process.env.SAIDA + '/detalhe-gratis-cliente.png' });
}
// O carrinho: a mesma escolha do Bia (4x leite condensado e 2x sucrilhos), antes de pedir.
await c.evaluate(([pid, nomes]) => {
  abrirEscolhaDeOpcoes(pid);
  const grupos = gruposDoItem(pid), sel = {};
  for(const g of grupos) sel[g.id] = [];
  for(const n of nomes){
    const g = grupos.find(x => (x.opcoes || []).some(o => o.nome === n));
    sel[g.id].push(g.opcoes.find(o => o.nome === n).id);
  }
  escolhaOpcoes.sel = sel;
  confirmarOpcoes();
  irPara('pedido');
}, [acai, ['Leite condensado', 'Leite condensado', 'Leite condensado', 'Leite condensado', 'Sucrilhos', 'Sucrilhos']]);
await c.waitForSelector('.pd-item .it-op', { timeout: 10000 });
const noCarrinho = await c.evaluate(() => {
  const t = e => e ? e.textContent.replace(/[\s\u00a0]+/g, ' ').trim() : null;
  const item = document.querySelector('.pd-item.com-ops');
  return { grupos: [...item.querySelectorAll('.it-op-grupo > em')].map(t),
           etiquetas: [...item.querySelectorAll('.it-op')].map(e => [t(e), (e.className.match(/it-(gratis|pago|misto)/) || [])[1] || '']),
           conta: t(item.querySelector('.it-conta')), total: t(item.querySelector('.pd-item-total')) };
});
igual('no carrinho, antes de pedir: a mesma conta que o banco vai fazer', noCarrinho, {
  grupos: ['Adicionais · 5 grátis, 1 cobrado'],
  etiquetas: [['4x Leite condensado grátis', 'gratis'], ['2x Sucrilhos 1 grátis, 1 a R$ 2,00', 'misto']],
  conta: 'AÇAÍ 500 ML R$ 24,00 + adicionais R$ 2,00', total: 'R$ 26,00' });
if(process.env.SAIDA){
  await c.evaluate(() => document.querySelector('.pd-item.com-ops').scrollIntoView({ block: 'center' }));
  await c.screenshot({ path: process.env.SAIDA + '/detalhe-gratis-carrinho.png' });
}

igual('nenhum erro de JavaScript', erros, []);
await banco.end();
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
