/* ===========================================================================
   PediHub — o aviso "pronto para retirada" no WhatsApp do cliente

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/zap-pronto-tela.test.mjs

   "Quando o lanche tiver para retirada... tem que ter uma mensagem para
   enviar para o cliente que está pronto para retirada." Nas três telas de
   Pedidos (Lista, Quadro e Simples):
     1. aceito: a moldura de sempre ("Avise o cliente no WhatsApp");
     2. pronto para retirar: a moldura volta, roxa, "Avise que está pronto
        para retirada", mesmo depois do primeiro aviso enviado;
     3. a mensagem é CURTA: pronto, onde buscar (o endereço da casa), o
        total, o pagamento (Pix sem pagar leva a chave) e o número para
        dizer no balcão; sem os itens e sem link;
     4. enviado, vira "✓ Avisado que está pronto para retirada" (lembrado à
        parte do primeiro aviso);
     5. entrega e mesa não têm o aviso de pronto;
     6. no Quadro (janela de detalhes) e na Simples (um botão verde).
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
await dono.criarConta({ email:`pronto-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono do Pronto',
  telefone:'+5511' + (950000000 + (Date.now() % 10000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Lanchonete do Pronto ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3312', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id, SLUG = cr[0].slug;
await dono.inserir('produtos', { salaoId, nome:'X-Tudo', preco:30, custo:0, estoque:0, ativo:true, vendaOnline:true, categoria:'Lanches' });
await dono.atualizar('saloes', salaoId, { whatsapp:'(11) 98111-3312',
  endereco:{ logradouro:'Rua Bahia', numero:'120', bairro:'Centro', cidade:'São Paulo', uf:'SP' },
  cfg:{ pagamentos:{ formas:['pix', 'dinheiro'], pix:'pix@lanchonete.com' },
        pedidos:{ tempo:'30 min', pagamentos:['pix', 'dinheiro'], segmento:'lanchonete' } } });
const xtudo = (await dono.lista('produtos', { salaoId }))[0].id;
const cli = aba();
const r = await cli.chamar('fazer_pedido', { p_slug: SLUG, p_pedido: { nome:'Joana Lima', telefone:'11977002002',
  entrega:'retirada', pagamento:'dinheiro', troco: 100, itens:[{ produto: xtudo, quantidade: 2 }] } });
const ped = Array.isArray(r) ? r[0] : r;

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
await p.waitForSelector('.pedido-cartao');
const id = await p.evaluate(() => pedidosLista[0].id);

// Toca no link sem sair da página (o WhatsApp não abre no teste).
const tocar = sel => p.evaluate(s => { const a = document.querySelector(s); a.removeAttribute('target');
  a.addEventListener('click', e => e.preventDefault()); a.click(); }, sel);

secao('1. Aceito: a moldura de sempre');
await p.evaluate(i => mudarPedido(i, 'em_preparo'), id);
await p.waitForSelector('.pd-zap a.pd-zap-b', { timeout: 8000 });
verdade('"Avise o cliente no WhatsApp", sem o aviso de pronto',
  /Avise o cliente no WhatsApp/.test(limpo(await p.textContent('.pd-zap'))) && !(await p.$('.pd-zap-pronto')));
await p.waitForTimeout(1200);
await tocar('.pd-zap a.pd-zap-b');
await p.waitForTimeout(1000);
verdade('enviado o primeiro: "✓ Enviado no WhatsApp"', /Enviado no WhatsApp/.test(limpo(await p.textContent('.pd-zap'))));

secao('2. Pronto para retirar: a moldura volta, roxa');
await p.evaluate(i => mudarPedido(i, 'pronto'), id);
await p.waitForSelector('.pd-zap-pronto a.pd-zap-b', { timeout: 8000 });
verdade('"Avise que está pronto para retirada", com o botão',
  /Avise que está pronto para retirada/.test(limpo(await p.textContent('.pd-zap-pronto'))));
igual('uma moldura só no cartão', await p.$$eval('.pedido-cartao .pd-zap', e => e.length), 1);
const cor = await p.$eval('.pd-zap-pronto', e => getComputedStyle(e).borderTopColor);
igual('a borda é roxa', cor, 'rgb(167, 139, 250)');
await p.waitForTimeout(800);
if(process.env.SAIDA){
  await p.evaluate(() => document.querySelector('.pd-zap-pronto').scrollIntoView({ block: 'center' }));
  await p.waitForTimeout(300);
  await (await p.$('.pedido-cartao')).screenshot({ path: process.env.SAIDA + '/zap-pronto-lista.png' });
}
const href = await p.getAttribute('.pd-zap-pronto a.pd-zap-b', 'href');
verdade('abre o WhatsApp do cliente (com o 55)', href.startsWith('https://wa.me/5511977002002?text='), href.slice(0, 60));

secao('3. A mensagem é curta');
const msg = decodeURIComponent(href.split('?text=')[1]);
verdade('o título', /^✅ \*Seu pedido está pronto para retirada!\*/.test(msg), msg.slice(0, 60));
verdade('o nome, o número e a casa', new RegExp('Olá, Joana! O pedido \\*#' + ped.numero
  + '\\* da \\*Lanchonete do Pronto [^*]+\\* já está pronto\\. Pode vir buscar\\.').test(msg), msg);
verdade('onde buscar: o endereço da casa', /\*Retirar em:\* Rua Bahia, 120 · Centro · São Paulo\/SP/.test(msg), msg);
verdade('o total', /\*Total:\* R\$\s*60,00/.test(msg), msg);
verdade('o pagamento com o troco', /\*Pagamento:\* Dinheiro, troco para R\$\s*100,00/.test(msg), msg);
verdade('o número para dizer no balcão', new RegExp('No balcão, é só dizer o número do pedido: \\*#' + ped.numero + '\\*\\.$').test(msg), msg);
verdade('sem os itens e sem link', !/X-Tudo/.test(msg) && !/RESUMO/.test(msg) && !/https?:/.test(msg), msg);
verdade('sem travessão', !/—/.test(msg));
const variantes = await p.evaluate(base => {
  const um = o => mensagemProntoZap(Object.assign({}, base, o));
  const sl = acharSalao(salaoAtual); const end = sl.endereco; sl.endereco = null;
  const semEndereco = um({});
  sl.endereco = end;
  return {
    pix: um({ pagamento: 'pix', troco: null }),
    pago: um({ pagamento: 'pix', pagoEm: new Date().toISOString() }),
    online: um({ pagamento: 'pix', pagoOnline: true }),
    semNome: um({ nome: '' }),
    semEndereco,
  };
}, await p.evaluate(() => pedidosLista[0]));
verdade('Pix sem pagar: vai a chave', /\*Pagamento:\* Pix\n\*Chave Pix:\* pix@lanchonete\.com/.test(variantes.pix), variantes.pix);
verdade('Pix recebido: "Já está pago", sem a chave',
  /✅ Já está pago pelo Pix/.test(variantes.pago) && !/Chave Pix|\*Pagamento:\*/.test(variantes.pago), variantes.pago);
verdade('Pix online pago: "Já está pago"', /✅ Já está pago pelo Pix/.test(variantes.online), variantes.online);
verdade('sem nome: "Olá! O pedido"', /Olá! O pedido/.test(variantes.semNome), variantes.semNome);
verdade('casa sem endereço: sem a linha "Retirar em"', !/Retirar em/.test(variantes.semEndereco) && /\*Total:\*/.test(variantes.semEndereco), variantes.semEndereco);

secao('4. Enviado: "✓ Avisado que está pronto para retirada"');
await tocar('.pd-zap-pronto a.pd-zap-b');
await p.waitForTimeout(1000);
verdade('"✓ Avisado", com "Enviar de novo"', /Avisado que está pronto para retirada/.test(limpo(await p.textContent('.pd-zap-pronto')))
  && !!(await p.$('.pd-zap-pronto a.pd-zap-de-novo')));
igual('lembrado à parte do primeiro aviso', await p.evaluate(i => { const z = zapEnviados(); return [!!z[i], !!z[i + ':pronto']]; }, id), [true, true]);
verdade('"Enviar de novo" leva a mesma mensagem',
  decodeURIComponent((await p.getAttribute('.pd-zap-pronto a.pd-zap-de-novo', 'href')).split('?text=')[1]) === msg);

secao('5. Entrega e mesa: sem o aviso de pronto');
igual('entrega a caminho, mesa pronta, em preparo e sem telefone: nada de pronto', await p.evaluate(base => [
  caixaZapDoPedido(Object.assign({}, base, { status: 'saiu', entrega: 'entrega' })).includes('pd-zap-pronto'),
  caixaZapDoPedido(Object.assign({}, base, { status: 'pronto', entrega: 'mesa' })).includes('pd-zap-pronto'),
  caixaZapDoPedido(Object.assign({}, base, { status: 'em_preparo' })).includes('pd-zap-pronto'),
  caixaZapDoPedido(Object.assign({}, base, { telefone: '' }))], await p.evaluate(() => pedidosLista[0])), [false, false, false, '']);

secao('6. No Quadro e na Simples');
const desmarcar = () => p.evaluate(i => { const z = zapEnviados(); delete z[i + ':pronto'];
  localStorage.setItem('pedihub.pedidos.zap', JSON.stringify(z)); }, id);
await desmarcar();
await p.evaluate(() => trocarModoPedidos('quadro'));
await p.waitForTimeout(1200);
await p.evaluate(i => P2.detalhes(i), id);
await p.waitForSelector('#modalCorpo .pd-zap-pronto a.pd-zap-b', { timeout: 8000 });
ok('Quadro: a janela do pedido tem "Avise que está pronto para retirada"');
if(process.env.SAIDA){
  await p.evaluate(() => document.querySelector('#modalCorpo .pd-zap-pronto').scrollIntoView({ block: 'center' }));
  await p.waitForTimeout(300);
  await p.screenshot({ path: process.env.SAIDA + '/zap-pronto-quadro.png' });
}
await tocar('#modalCorpo .pd-zap-pronto a.pd-zap-b');
await p.waitForTimeout(1200);
verdade('Quadro: enviado, a janela mostra "✓ Avisado"', /Avisado que está pronto para retirada/.test(limpo(await p.textContent('#modalCorpo .pd-zap-pronto'))));
await p.evaluate(() => fecharModal());

await desmarcar();
await p.evaluate(() => trocarModoPedidos('simples'));
await p.waitForSelector(`#tela-pedidos3 .ps-card[data-pedido="${id}"] a.ps-zap`, { timeout: 8000 });
const sz = await p.$eval(`#tela-pedidos3 .ps-card[data-pedido="${id}"] a.ps-zap`, a => ({ txt: a.innerText.trim(), href: a.href, svg: !!a.querySelector('svg') }));
verdade('Simples: o botão verde "Avisar que está pronto, no WhatsApp"', /Avisar que está pronto, no WhatsApp/.test(sz.txt) && sz.svg, JSON.stringify(sz));
verdade('Simples: a mesma mensagem', decodeURIComponent(sz.href.split('?text=')[1]) === msg);
igual('Simples: o botão do passo continua um só', (await p.$$eval(`#tela-pedidos3 .ps-card[data-pedido="${id}"] .ps-acoes .ps-passo`, e => e.map(b => b.textContent))).map(limpo), ['Retirado']);
if(process.env.SAIDA) await (await p.$(`#tela-pedidos3 .ps-card[data-pedido="${id}"]`)).screenshot({ path: process.env.SAIDA + '/zap-pronto-simples.png' });
await tocar(`#tela-pedidos3 .ps-card[data-pedido="${id}"] a.ps-zap`);
await p.waitForTimeout(1200);
verdade('Simples: enviado, vira "✓ Avisado que está pronto" com "Enviar de novo"',
  /Avisado que está pronto/.test(limpo(await p.textContent(`#tela-pedidos3 .ps-card[data-pedido="${id}"] .ps-zap-feito`)))
  && !(await p.$(`#tela-pedidos3 .ps-card[data-pedido="${id}"] a.ps-zap`)));
await p.evaluate(() => trocarModoPedidos('lista'));

igual('nenhum erro de JavaScript', erros, []);
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
