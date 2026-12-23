/* ===========================================================================
   PediHub — a chave Pix do restaurante no pedido (o Pix de sempre)

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/pix-chave-pedido-tela.test.mjs

   "Já na hora do pedido de confirmar aparecer o número do Pix para copiar."
   Antes, quem escolhia Pix lia só "a lanchonete passa a chave Pix quando
   confirmar". Agora:
     1. escolheu Pix no pedido: a chave aparece logo embaixo, com o Copiar;
     2. taxa de entrega a combinar: pede para esperar o valor antes de pagar;
     3. confirmou: a tela do pedido mostra "Pague pelo Pix", o valor, a chave
        e o botão do comprovante no WhatsApp;
     4. sem chave cadastrada, fica o aviso de antes; pedido em dinheiro, ou
        já entregue, não mostra Pix nenhum.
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
const SAIDA = process.env.SAIDA || '';

let passou = 0, falhou = 0;
const ok  = m => { console.log('  ✓ ' + m); passou++; };
const nao = (m, d) => { console.log('  ✗ ' + m + (d ? '\n      ' + d : '')); falhou++; };
const igual = (m, a, b) => JSON.stringify(a) === JSON.stringify(b) ? ok(m)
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

secao('0. Uma lanchonete com Pix e chave cadastrada');
const m = Date.now().toString(36) + Math.floor(Math.random() * 1000);
const CHAVE = 'pix@lanche' + m + '.com.br';
const dono = aba();
await dono.criarConta({ email:`chave-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dona do Pix',
  telefone:'+5511' + (920000000 + (Date.now() % 9000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Lanche do Pix ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3260', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id, SLUG = cr[0].slug;
await dono.atualizar('saloes', salaoId, { whatsapp:'(11) 98111-3260', cfg:{
  pagamentos:{ formas:['pix', 'dinheiro'], pix: CHAVE },
  pedidos:{ tempo:'40 min', localizacao:'fora', taxas:[{ bairro:'Centro', taxa:5 }] } } });
const prod = (await dono.inserir('produtos', { salaoId, nome:'X-Salada', preco:28, custo:0, estoque:0,
  ativo:true, vendaOnline:true, categoria:'Lanches' })).id;
ok('X-Salada a R$ 28, Pix com a chave ' + CHAVE);

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
const ctx = await nav.newContext({ viewport:{ width:390, height:844 }, isMobile:true, hasTouch:true,
  permissions:['clipboard-read', 'clipboard-write'] });
const c = await ctx.newPage();
c.on('pageerror', e => erros.push(e.message));
c.on('dialog', d => d.dismiss());
await c.goto(BASE + '/cardapio.html?salao=' + SLUG);
await c.waitForFunction(() => typeof pedidosCasa !== 'undefined' && pedidosCasa && pedidosCasa.ligado, null, { timeout: 20000 });
await c.evaluate(id => mudarNoCarrinho(id, 1), prod);
await c.evaluate(() => irPara('pedido'));
await c.waitForSelector('#pdOpsPagamento');

secao('1. Escolheu Pix: a chave aparece, com o Copiar');
await c.click('.pd-op:has-text("Retirar no local")');
await c.fill('#pdNome', 'Bia Souza');
await c.fill('#pdTel', '11973330011');
verdade('antes de escolher, nenhuma chave na tela', !(await c.$('#pedidoCorpo .folha-pix')));
await c.click('#pdOpsPagamento .pd-op:has-text("Pix")');
await c.waitForSelector('#pedidoCorpo .folha-pix');
const linha = limpo(await c.innerText('#pedidoCorpo .folha-pix'));
verdade('"Chave Pix", a chave e o Copiar', linha.includes('Chave Pix') && linha.includes(CHAVE) && /Copiar$/.test(linha), linha);
verdade('e o que fazer: "Copie a chave e pague o total no app do seu banco"',
  /Copie a chave e pague o total no app do seu banco/.test(await c.innerText('#pedidoCorpo')));
await c.click('#pedidoCorpo .folha-pix .folha-copiar');
await c.waitForTimeout(300);
igual('o Copiar põe a chave na área de transferência', await c.evaluate(() => navigator.clipboard.readText()), CHAVE);
igual('e o botão diz "Copiada"', limpo(await c.innerText('#pedidoCorpo .folha-pix .folha-copiar')), 'Copiada');
if(SAIDA){ await c.evaluate(() => { const r = document.getElementById('pdOpsPagamento').getBoundingClientRect(); scrollBy(0, r.top - 120); });
  await c.waitForTimeout(300); await c.screenshot({ path: path.join(SAIDA, 'pix-chave-pedido.png') }); }

secao('2. Taxa de entrega a combinar: espera o valor');
await c.evaluate(() => { const f = formDoPedido(); f.entrega = 'entrega'; f.foraDaLista = true; f.bairro = 'Vila Nova'; desenhar(); });
await c.waitForTimeout(300);
verdade('com o bairro fora da lista: "pague depois que a lanchonete disser o valor"',
  /taxa de entrega ainda vai ser combinada: pague depois que/.test(await c.innerText('#pedidoCorpo')));
await c.evaluate(() => { const f = formDoPedido(); f.entrega = 'retirada'; f.foraDaLista = false; f.bairro = ''; desenhar(); });
await c.waitForTimeout(300);

secao('3. Confirmou: a tela do pedido mostra o Pix');
await c.click('#btPrincipal');
await c.waitForSelector('#acompanharCorpo .pix-pedido', { timeout: 15000 });
const caixa = limpo(await c.innerText('#acompanharCorpo .pix-pedido'));
verdade('"Pague pelo Pix" com o valor (R$ 28,00)', /Pague pelo Pix R\$ 28,00/.test(caixa), caixa);
verdade('a chave, com o Copiar', caixa.includes(CHAVE) && /Copiar/.test(caixa), caixa);
const zap = await c.$eval('#acompanharCorpo .pix-pedido .sinal-zap', a => a.href);
const numero = await c.evaluate(() => pedidoAcomp.dados.numero);
// "Não aparecer mensagem nenhuma, somente ir pro WhatsApp e o cliente enviar o comprovante do jeito dele."
igual('"Enviar o comprovante pelo WhatsApp" só abre a conversa com a casa, sem mensagem pronta',
  zap, 'https://wa.me/5511981113260');
verdade('o pedido tem número (para o cliente dizer qual é)', Number(numero) > 0, String(numero));
await c.evaluate(() => navigator.clipboard.writeText(''));
await c.click('#acompanharCorpo .pix-pedido .folha-copiar');
await c.waitForTimeout(300);
igual('o Copiar daqui também copia a chave', await c.evaluate(() => navigator.clipboard.readText()), CHAVE);
if(SAIDA){ await c.evaluate(() => { const r = document.querySelector('#acompanharCorpo .pix-pedido').getBoundingClientRect(); scrollBy(0, r.top - 140); });
  await c.waitForTimeout(300); await c.screenshot({ path: path.join(SAIDA, 'pix-chave-acompanhar.png') }); }

secao('4. Quando não aparece');
igual('pedido em dinheiro: nada de Pix',
  await c.evaluate(() => pixDoAcompanhar(Object.assign({}, pedidoAcomp.dados, { pagamento: 'dinheiro' }), '')), '');
igual('pedido já entregue: nada de Pix',
  await c.evaluate(() => pixDoAcompanhar(Object.assign({}, pedidoAcomp.dados, { status: 'entregue' }), '')), '');
igual('Pix online: o QR cuida disso',
  await c.evaluate(() => pixDoAcompanhar(Object.assign({}, pedidoAcomp.dados, { pixOnline: true }), '')), '');
verdade('taxa a combinar: "Pague quando o valor dela aparecer aqui" e o total "+ taxa"',
  await c.evaluate(() => { const h = pixDoAcompanhar(Object.assign({}, pedidoAcomp.dados, { taxaACombinar: true }), '');
    return /\+ taxa/.test(h) && /Pague quando o valor dela aparecer aqui/.test(h); }));
const semChave = await c.evaluate(() => {
  const pag = salao.pagamentos || (salao.cfg || {}).pagamentos; const antes = pag.pix; pag.pix = '';
  const r = [pixNoPedido(), pixDoAcompanhar(pedidoAcomp.dados, '')]; pag.pix = antes; return r;
});
verdade('sem chave cadastrada: volta o aviso "passa a chave Pix quando confirmar"',
  /passa a chave Pix quando confirmar/.test(semChave[0]) && !/folha-pix/.test(semChave[0]), semChave[0]);
igual('e a tela do pedido não mostra a caixa', semChave[1], '');
igual('o Copiar do Pix online continua sendo o do copia e cola', await c.evaluate(() => /copiaCola/.test(String(copiarPix))), true);

secao('5. Nenhum erro');
igual('nenhum erro de JavaScript', erros, []);
await nav.close();
console.log(`\n${passou} certos, ${falhou} errados`);
process.exit(falhou ? 1 : 0);
