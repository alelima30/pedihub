/* ===========================================================================
   PediHub — "Pix recebido": o Pix pela chave, conferido pela casa (100)

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/pix-recebido-tela.test.mjs

   "Quando copio a chave Pix e confirmo o pedido, tem algum atalho para dizer
   que já foi pago?" Vale para qualquer casa:
     1. na Lista, o pedido no Pix pela chave tem a caixa amarela "confira no
        seu banco" com o botão Pix recebido; o de dinheiro, não;
     2. tocou: a caixa fica verde, o pedido fica "✓ PAGO · Pix", o banco
        guarda, e a mensagem do WhatsApp diz "Pago pelo Pix" (sem a chave);
     3. o cliente vê "Pix recebido" no lugar da chave;
     4. Desfazer volta tudo;
     5. o mesmo no Quadro (na janela do pedido) e na Simples;
     6. o entregador vê "Já está pago. Não cobre nada."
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
const limpo = t => String(t || '').replace(/[\s\u00a0]+/g, ' ').trim();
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

secao('0. Uma pizzaria com Pix pela chave');
const m = Date.now().toString(36) + Math.floor(Math.random() * 1000);
const dono = aba();
await dono.criarConta({ email:`pixrec-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono do Pix',
  telefone:'+5511' + (950000000 + (Date.now() % 9000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Pizzaria do Pix ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3312', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id, SLUG = cr[0].slug;
await dono.inserir('produtos', { salaoId, nome:'Pizza Grande', preco:50, custo:0, estoque:0, ativo:true, vendaOnline:true, categoria:'Pizzas' });
await dono.atualizar('saloes', salaoId, { whatsapp:'(11) 98111-3312',
  cfg:{ pagamentos:{ formas:['pix', 'dinheiro'], pix:'pix@pizzaria.com' },
        pedidos:{ tempo:'50 min', pagamentos:['pix', 'dinheiro'], taxaPadrao: 7, segmento:'pizzaria', entregadores:['Beto'] } } });
const pizza = (await dono.lista('produtos', { salaoId }))[0].id;
const cli = aba();
const pedir = pagamento => cli.chamar('fazer_pedido', { p_slug: SLUG, p_pedido: { nome:'Joana Lima', telefone:'11977002002',
  entrega:'entrega', pagamento, endereco:{ rua:'Rua das Flores', numero:'45', bairro:'Centro' }, itens:[{ produto: pizza, quantidade: 2 }] } });
const pedDinheiro = await pedir('dinheiro');
const pedPix = await pedir('pix');
const banco = new pg.Client({ host: process.env.PGHOST || '/tmp', port: Number(process.env.PGPORT || 5444),
  user: process.env.PGUSER || 'postgres', database: process.env.PGBANCO || 'app' });
await banco.connect();
const idDe = async n => (await banco.query('select id from public.pedidos where salao_id = $1 and numero = $2', [salaoId, n])).rows[0].id;
const id = await idDe(pedPix.numero), idDinheiro = await idDe(pedDinheiro.numero);
const pagoNoBanco = async () => (await banco.query('select pago_em is not null as pago, pago_online from public.pedidos where id = $1', [id])).rows[0];
igual('o pedido no Pix nasce sem pago', await pagoNoBanco(), { pago: false, pago_online: false });

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
const p = await (await nav.newContext({ viewport:{ width:412, height:900 }, isMobile:true, hasTouch:true })).newPage();
p.on('pageerror', e => erros.push('painel: ' + e.message));
p.on('dialog', x => x.accept());
await p.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(location.pathname.endsWith('app.html')) localStorage.setItem('pedihub.sessao', JSON.stringify(s));
}, [BASE, dono.sessao()]);
await p.goto(BASE + '/app.html');
await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.produtos) && bd.produtos.length >= 1, null, { timeout: 20000 });
await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); window.tocarSomDePedido = () => {}; irPara('pedidos'); });
await p.waitForTimeout(500);
await p.evaluate(() => carregarPedidos());
await p.waitForFunction(() => (pedidosLista || []).length === 2, null, { timeout: 15000 });
const card = `.pedido-cartao[data-pedido="${id}"]`;

/* ── 1. A Lista ─────────────────────────────────────────────────────────── */
secao('1. Na Lista: "confira no seu banco"');
await p.waitForSelector(card + ' .pix-rec button.pix-rec-b', { timeout: 8000 });
verdade('a caixa amarela, com o valor', /Pix pela chave: confira no seu banco Chegou o Pix de R\$ 107,00\? Toque em Pix recebido\./
  .test(limpo(await p.textContent(card + ' .pix-rec'))), limpo(await p.textContent(card + ' .pix-rec')));
igual('o botão "Pix recebido"', limpo(await p.textContent(card + ' .pix-rec-b')), 'Pix recebido');
verdade('o pedido no dinheiro não tem a caixa', !(await p.$(`.pedido-cartao[data-pedido="${idDinheiro}"] .pix-rec`)));
verdade('e o pagamento ainda diz só "Pix"', /^Pix ·/.test(limpo(await p.textContent(card + ' .pedido-pag'))));
if(SAIDA){ await p.evaluate(s => document.querySelector(s).scrollIntoView({ block:'start' }), card);
  await p.waitForTimeout(300); await (await p.$(card)).screenshot({ path: SAIDA + '/pix-rec-lista-antes.png' }); }

secao('2. Tocou: pago');
await p.click(card + ' .pix-rec-b');
await p.waitForSelector(card + ' .pix-rec.feito', { timeout: 8000 });
verdade('a caixa fica verde: "✓ Pix recebido", com a hora e o Desfazer',
  /✓ Pix recebido Marcado às \d\d:\d\d\. O cliente já vê "Pix recebido" no pedido dele\. Desfazer/.test(limpo(await p.textContent(card + ' .pix-rec'))),
  limpo(await p.textContent(card + ' .pix-rec')));
verdade('o pagamento diz "✓ PAGO · Pix"', /^✓ PAGO · Pix ·/.test(limpo(await p.textContent(card + ' .pedido-pag'))),
  limpo(await p.textContent(card + ' .pedido-pag')));
igual('o banco guardou (sem virar Pix online)', await pagoNoBanco(), { pago: true, pago_online: false });
if(SAIDA){ await p.waitForTimeout(200); await (await p.$(card)).screenshot({ path: SAIDA + '/pix-rec-lista-depois.png' }); }
const zap1 = await p.evaluate(i => mensagemZapDoPedido ? mensagemZapDoPedido(pedidosLista.find(x => x.id === i)) : '', id).catch(() => '');
const zapHref = await p.evaluate(i => decodeURIComponent(hrefZapDoPedido(pedidosLista.find(x => x.id === i)).split('text=')[1] || ''), id);
verdade('a mensagem do WhatsApp diz "✅ Pago pelo Pix", sem a chave', /✅ Pago pelo Pix/.test(zapHref) && !/Chave Pix/.test(zapHref),
  zapHref.slice(-160) + (zap1 ? '' : ''));

secao('3. O cliente vê "Pix recebido"');
const c = await (await nav.newContext({ viewport:{ width:390, height:844 }, isMobile:true, hasTouch:true })).newPage();
c.on('pageerror', e => erros.push('cliente: ' + e.message));
await c.addInitScript(b => { window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' }; }, BASE);
const abrirAcompanhar = async () => {
  await c.goto(BASE + '/cardapio.html?salao=' + SLUG + '&pedido=' + encodeURIComponent(pedPix.token) + '&v=' + Date.now());
  await c.waitForFunction(() => typeof tela !== 'undefined' && tela === 'acompanhar'
    && document.querySelector('#acompanharCorpo .pd-bloco'), null, { timeout: 20000 });
  await c.waitForTimeout(400);
};
await abrirAcompanhar();
// "A pizzaria", "O restaurante", "A lanchonete": a frase do segmento da casa.
verdade('no lugar da chave: "Pix recebido. O restaurante confirmou o seu pagamento de R$ 107,00. Obrigado!"',
  /^✓ Pix recebido (A|O) [a-zà-ú ]+ confirmou o seu pagamento de R\$ 107,00\. Obrigado!$/.test(limpo(await c.textContent('#acompanharCorpo .pix-ok').catch(() => ''))),
  limpo(await c.textContent('#acompanharCorpo').catch(() => '')).slice(0, 300));
verdade('e a chave (com o "Enviar o comprovante") não aparece', !(await c.$('#acompanharCorpo .pix-pedido')));
if(SAIDA) await c.screenshot({ path: SAIDA + '/pix-rec-cliente.png' });

secao('4. Desfazer');
await p.click(card + ' .pix-rec-desfazer');
await p.waitForSelector(card + ' .pix-rec:not(.feito) .pix-rec-b', { timeout: 8000 });
ok('a caixa volta a amarela, com o botão');
igual('o banco desfez', await pagoNoBanco(), { pago: false, pago_online: false });
await abrirAcompanhar();
verdade('o cliente volta a ver a chave', !!(await c.$('#acompanharCorpo .pix-pedido')) && !(await c.$('#acompanharCorpo .pix-ok')));

/* ── 5. Quadro e Simples ────────────────────────────────────────────────── */
secao('5. No Quadro, na janela do pedido');
await p.evaluate(() => trocarModoPedidos('quadro'));
await p.waitForTimeout(1200);
await p.evaluate(i => P2.detalhes(i), id);
await p.waitForSelector('#modalCorpo .pix-rec .pix-rec-b', { timeout: 8000 });
ok('a janela tem a caixa com o botão "Pix recebido"');
await p.click('#modalCorpo .pix-rec-b');
await p.waitForSelector('#modalCorpo .pix-rec.feito', { timeout: 8000 });
verdade('tocou: a janela mostra "✓ Pix recebido" e "PAGO · Pix"',
  /PAGO · Pix/.test(limpo(await p.textContent('#modalCorpo'))) && /✓ Pix recebido/.test(limpo(await p.textContent('#modalCorpo .pix-rec'))));
await p.evaluate(() => fecharModal());
await p.waitForTimeout(300);
verdade('e o cartão do Quadro também diz "PAGO · Pix"',
  /PAGO · Pix/.test(limpo(await p.evaluate(i => { const e = document.querySelector(`#tela-pedidos2 [data-pedido="${i}"]`); return e ? e.textContent : ''; }, id))));
igual('o banco guardou', await pagoNoBanco(), { pago: true, pago_online: false });

secao('6. Na Simples');
await p.evaluate(() => trocarModoPedidos('simples'));
const ps = `#tela-pedidos3 .ps-card[data-pedido="${id}"]`;
await p.waitForSelector(ps + ' .ps-pix.feito', { timeout: 8000 });
verdade('já recebido: "✓ Pix recebido" com Desfazer, e "Pago no Pix"',
  /✓ Pix recebido Desfazer/.test(limpo(await p.textContent(ps + ' .ps-pix'))) && /Pago no Pix/.test(limpo(await p.textContent(ps))));
await p.click(ps + ' .ps-pix-desfazer');
await p.waitForSelector(ps + ' .ps-pix .ps-pix-b', { timeout: 8000 });
verdade('desfeito: "Pix: confira no banco" com o botão', /Pix: confira no banco Pix recebido/.test(limpo(await p.textContent(ps + ' .ps-pix'))));
if(SAIDA) await (await p.$(ps)).screenshot({ path: SAIDA + '/pix-rec-simples.png' });
await p.click(ps + ' .ps-pix-b');
await p.waitForSelector(ps + ' .ps-pix.feito', { timeout: 8000 });
ok('tocou: verde de novo');
igual('o banco guardou', await pagoNoBanco(), { pago: true, pago_online: false });
verdade('o pedido no dinheiro, na Simples, sem a faixa', !(await p.$(`#tela-pedidos3 .ps-card[data-pedido="${idDinheiro}"] .ps-pix`)));
await p.evaluate(() => trocarModoPedidos('lista'));

/* ── 6. Saiu para entrega e o entregador ────────────────────────────────── */
secao('7. Saiu para entrega: a mensagem e o entregador');
await dono.chamar('mudar_status_pedido', { p_pedido: id, p_status: 'em_preparo' });
await dono.chamar('definir_entregador', { p_pedido: id, p_nome: 'Beto' });
await dono.chamar('mudar_status_pedido', { p_pedido: id, p_status: 'saiu' });
await p.evaluate(() => carregarPedidos());
await p.waitForFunction(i => (pedidosLista.find(x => x.id === i) || {}).status === 'saiu', id, { timeout: 10000 });
const saiu = await p.evaluate(i => mensagemSaiuZap(pedidosLista.find(x => x.id === i), ''), id);
verdade('a mensagem "saiu para entrega" diz "✅ Já está pago pelo Pix", sem a chave',
  /✅ Já está pago pelo Pix/.test(saiu) && !/Chave Pix/.test(saiu), saiu);
const lk = await dono.chamar('link_do_entregador', { p_salao: salaoId, p_nome: 'Beto' });
const e = await (await nav.newContext({ viewport:{ width:390, height:844 }, isMobile:true, hasTouch:true })).newPage();
e.on('pageerror', x => erros.push('entregador: ' + x.message));
await e.addInitScript(b => { window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' }; }, BASE);
await e.goto(BASE + '/entregador.html?t=' + lk.token);
await e.waitForSelector('.ent-cartao .ent-pag', { timeout: 10000 }).catch(() => {});
igual('o entregador: "Já está pago (R$ 107,00). Não cobre nada."',
  limpo(await e.textContent('.ent-cartao .ent-pag').catch(() => '')), 'Já está pago (R$ 107,00). Não cobre nada.');
if(SAIDA) await e.screenshot({ path: SAIDA + '/pix-rec-entregador.png' });

secao('8. O banco ainda sem o script: um aviso claro');
const alertas = [];
p.on('dialog', x => alertas.push(x.message()));
await p.evaluate(i => {
  const antes = Dados.chamar;
  Dados.chamar = (nome, ...r) => nome === 'marcar_pix_recebido'
    ? Promise.reject(new Error('Could not find the function public.marcar_pix_recebido(p_pedido, p_recebido) in the schema cache'))
    : antes.call(Dados, nome, ...r);
  return marcarPixRecebido(i, false);
}, id);
await p.waitForTimeout(400);
verdade('"O Pix recebido ainda não está ligado no banco. Rode o script..."',
  alertas.some(a => /O Pix recebido ainda não está ligado no banco\.\s+Rode o script do Pix recebido no Supabase/.test(a)), JSON.stringify(alertas));

igual('nenhum erro de JavaScript', erros, []);
await banco.end();
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
