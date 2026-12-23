/* ===========================================================================
   PediHub — o aviso "saiu para entrega" no WhatsApp do cliente

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/zap-saiu-tela.test.mjs

   "Quando sair pra entrega, é possível aparecer uma mensagem para eu enviar
   no WhatsApp do cliente com a informação saiu para entrega." Nas três
   telas de Pedidos (Lista, Quadro e Simples):
     1. aceito: a moldura de sempre ("Avise o cliente no WhatsApp");
     2. saiu para entrega: a moldura volta, azul, "Avise que saiu para
        entrega", mesmo depois do primeiro aviso enviado;
     3. a mensagem é CURTA: saiu, o entregador, o endereço, o total, o
        pagamento (Pix sem pagar leva a chave) e o link; sem os itens;
     4. enviado, vira "✓ Avisado que saiu para entrega" (lembrado à parte
        do primeiro aviso);
     5. retirada e mesa não têm o aviso de saída;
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
await dono.criarConta({ email:`saiu-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono do Saiu',
  telefone:'+5511' + (960000000 + (Date.now() % 10000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Pizzaria do Saiu ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3311', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id, SLUG = cr[0].slug;
await dono.inserir('produtos', { salaoId, nome:'Pizza Grande', preco:50, custo:0, estoque:0, ativo:true, vendaOnline:true, categoria:'Pizzas' });
await dono.atualizar('saloes', salaoId, { whatsapp:'(11) 98111-3311',
  cfg:{ pagamentos:{ formas:['pix', 'dinheiro'], pix:'pix@pizzaria.com' },
        pedidos:{ tempo:'50 min', pagamentos:['pix', 'dinheiro'], taxaPadrao: 7, segmento:'pizzaria' } } });
const pizza = (await dono.lista('produtos', { salaoId }))[0].id;
const cli = aba();
const ped = await cli.chamar('fazer_pedido', { p_slug: SLUG, p_pedido: { nome:'Joana Lima', telefone:'11977002002',
  entrega:'entrega', pagamento:'dinheiro', troco: 150,
  endereco:{ rua:'Rua das Flores', numero:'45', bairro:'Centro' }, itens:[{ produto: pizza, quantidade: 2 }] } });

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
verdade('"Avise o cliente no WhatsApp", sem o aviso de saída',
  /Avise o cliente no WhatsApp/.test(limpo(await p.textContent('.pd-zap'))) && !(await p.$('.pd-zap-saiu')));
await p.waitForTimeout(1200);   // o código do pedido chega do banco
await tocar('.pd-zap a.pd-zap-b');
await p.waitForTimeout(1000);
verdade('enviado o primeiro: "✓ Enviado no WhatsApp"', /Enviado no WhatsApp/.test(limpo(await p.textContent('.pd-zap'))));

secao('2. Saiu para entrega: a moldura volta, azul');
await p.evaluate(i => mudarPedido(i, 'saiu'), id);
await p.waitForSelector('.pd-zap-saiu a.pd-zap-b', { timeout: 8000 });
verdade('"Avise que saiu para entrega", com o botão', /Avise que saiu para entrega/.test(limpo(await p.textContent('.pd-zap-saiu'))));
igual('uma moldura só no cartão', await p.$$eval('.pedido-cartao .pd-zap', e => e.length), 1);
await p.waitForTimeout(1000);
if(process.env.SAIDA){
  await p.evaluate(() => document.querySelector('.pd-zap-saiu').scrollIntoView({ block: 'center' }));
  await p.waitForTimeout(300);
  await (await p.$('.pedido-cartao')).screenshot({ path: process.env.SAIDA + '/zap-saiu-lista.png' });
}
const href = await p.getAttribute('.pd-zap-saiu a.pd-zap-b', 'href');
verdade('abre o WhatsApp do cliente (com o 55)', href.startsWith('https://wa.me/5511977002002?text='), href.slice(0, 60));

secao('3. A mensagem é curta');
const msg = decodeURIComponent(href.split('?text=')[1]);
verdade('o título', /^🛵 \*Seu pedido saiu para entrega!\*/.test(msg), msg.slice(0, 60));
verdade('o nome, o número e a casa', new RegExp('Olá, Joana! O pedido \\*#' + ped.numero + '\\* da \\*Pizzaria do Saiu').test(msg), msg);
verdade('o endereço', /\*Entrega em:\* Rua das Flores, 45 · Centro/.test(msg), msg);
verdade('o total', /\*Total:\* R\$\s*107,00/.test(msg), msg);
verdade('o pagamento com o troco', /\*Pagamento:\* Dinheiro, troco para R\$\s*150,00/.test(msg), msg);
verdade('o link do pedido', /Acompanhe aqui:\n\S+&pedido=[0-9a-f-]{36}/.test(msg), msg.slice(-160));
verdade('sem repetir os itens', !/Pizza Grande/.test(msg) && !/RESUMO/.test(msg), msg);
verdade('sem travessão', !/—/.test(msg));
const variantes = await p.evaluate(base => {
  const um = o => mensagemSaiuZap(Object.assign({}, base, o), '');
  return {
    entregador: um({ entregador: 'Carlos' }),
    pix: um({ pagamento: 'pix', troco: null }),
    pago: um({ pagamento: 'pix', pagoOnline: true }),
    semNome: um({ nome: '' }),
  };
}, await p.evaluate(() => pedidosLista[0]));
verdade('com entregador: "Entregador: Carlos"', /\*Entregador:\* Carlos/.test(variantes.entregador), variantes.entregador);
verdade('Pix sem pagar: vai a chave, para pagar antes de chegar', /\*Pagamento:\* Pix\n\*Chave Pix:\* pix@pizzaria\.com/.test(variantes.pix), variantes.pix);
verdade('pago no Pix online: "Já está pago", sem a chave',
  /✅ Já está pago pelo Pix/.test(variantes.pago) && !/Chave Pix|\*Pagamento:\*/.test(variantes.pago), variantes.pago);
verdade('sem nome: "Olá! O pedido"', /Olá! O pedido/.test(variantes.semNome), variantes.semNome);

secao('4. Enviado: "✓ Avisado que saiu para entrega"');
await tocar('.pd-zap-saiu a.pd-zap-b');
await p.waitForTimeout(1000);
verdade('"✓ Avisado", com "Enviar de novo"', /Avisado que saiu para entrega/.test(limpo(await p.textContent('.pd-zap-saiu')))
  && !!(await p.$('.pd-zap-saiu a.pd-zap-de-novo')));
igual('lembrado à parte do primeiro aviso', await p.evaluate(i => { const z = zapEnviados(); return [!!z[i], !!z[i + ':saiu']]; }, id), [true, true]);

secao('5. Retirada e mesa: sem o aviso de saída');
igual('retirada pronta e mesa: a moldura de sempre', await p.evaluate(base => [
  caixaZapDoPedido(Object.assign({}, base, { status: 'pronto', entrega: 'retirada' })).includes('pd-zap-saiu'),
  caixaZapDoPedido(Object.assign({}, base, { status: 'pronto', entrega: 'mesa' })).includes('pd-zap-saiu'),
  caixaZapDoPedido(Object.assign({}, base, { telefone: '' }))], await p.evaluate(() => pedidosLista[0])), [false, false, '']);

secao('6. No Quadro e na Simples');
const desmarcar = () => p.evaluate(i => { const z = zapEnviados(); delete z[i + ':saiu'];
  localStorage.setItem('pedihub.pedidos.zap', JSON.stringify(z)); }, id);
await desmarcar();
await p.evaluate(() => trocarModoPedidos('quadro'));
await p.waitForTimeout(1200);
await p.evaluate(i => P2.detalhes(i), id);
await p.waitForSelector('#modalCorpo .pd-zap-saiu a.pd-zap-b', { timeout: 8000 });
ok('Quadro: a janela do pedido tem "Avise que saiu para entrega"');
await tocar('#modalCorpo .pd-zap-saiu a.pd-zap-b');
await p.waitForTimeout(1200);
verdade('Quadro: enviado, a janela mostra "✓ Avisado"', /Avisado que saiu para entrega/.test(limpo(await p.textContent('#modalCorpo .pd-zap-saiu'))));
await p.evaluate(() => fecharModal());

await desmarcar();
await p.evaluate(() => trocarModoPedidos('simples'));
await p.waitForSelector(`#tela-pedidos3 .ps-card[data-pedido="${id}"] a.ps-zap`, { timeout: 8000 });
const sz = await p.$eval(`#tela-pedidos3 .ps-card[data-pedido="${id}"] a.ps-zap`, a => ({ txt: a.innerText.trim(), href: a.href, svg: !!a.querySelector('svg') }));
verdade('Simples: o botão verde "Avisar que saiu, no WhatsApp"', /Avisar que saiu, no WhatsApp/.test(sz.txt) && sz.svg, JSON.stringify(sz));
verdade('Simples: a mesma mensagem', decodeURIComponent(sz.href.split('?text=')[1]).startsWith('🛵 *Seu pedido saiu para entrega!*'));
igual('Simples: o botão do passo continua um só', (await p.$$eval(`#tela-pedidos3 .ps-card[data-pedido="${id}"] .ps-acoes .ps-passo`, e => e.map(b => b.textContent))).map(limpo), ['Entregue']);
if(process.env.SAIDA) await (await p.$(`#tela-pedidos3 .ps-card[data-pedido="${id}"]`)).screenshot({ path: process.env.SAIDA + '/zap-saiu-simples.png' });
await tocar(`#tela-pedidos3 .ps-card[data-pedido="${id}"] a.ps-zap`);
await p.waitForTimeout(1200);
verdade('Simples: enviado, vira "✓ Avisado que saiu" com "Enviar de novo"',
  /Avisado que saiu/.test(limpo(await p.textContent(`#tela-pedidos3 .ps-card[data-pedido="${id}"] .ps-zap-feito`)))
  && !(await p.$(`#tela-pedidos3 .ps-card[data-pedido="${id}"] a.ps-zap`)));
await p.evaluate(() => trocarModoPedidos('lista'));

igual('nenhum erro de JavaScript', erros, []);
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
