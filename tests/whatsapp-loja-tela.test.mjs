/* ===========================================================================
   PediHub — o WhatsApp da lanchonete, conectado pela Meta (101), na tela

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/whatsapp-loja-tela.test.mjs

   "O que eu quero é conectar o WhatsApp da lanchonete." Meu negócio →
   Notificações. A Meta é de mentira (tests/bancada/postgrest.mjs), e a
   janela do Facebook também (o SDK e a mensagem da janela são trocados aqui).
     1. escondido: sem o modo de teste, nada muda (o cartão de sempre);
     2. ?whatsapp=teste: o cartão novo, com o que a casa vai precisar;
     3. sem o App ID no config.js: avisa, não quebra;
     4. a janela fechada sem terminar: "A conexão não terminou";
     5. conectar: a janela da Meta com a configuração certa, a mensagem
        falsa de outro site é ignorada, o número aparece, os quatro modelos
        em análise (sem "pedido novo"), a conta assinada, coexistência sem
        registrar o número;
     6. a Meta aprova: os quatro avisos com o interruptor, a conta do mês;
        desligar um aviso grava no banco;
     7. a mensagem de teste sai pelo número da loja;
     8. o pedido: o aviso sai NA HORA em que o botão é tocado (sem esperar
        o despertador), e o cartão mostra "Avisado sozinho" no lugar do
        botão (Lista, Quadro e Simples); "Enviar de novo pelo botão" traz o
        botão de sempre;
    8b. a casa conectada antes do 102: o completo ainda não existe, sai o
        curto, e os modelos completos são criados sozinhos;
    8c. o pedido completo (102): itens, valores, endereço, pagamento,
        total e o botão "Acompanhar o pedido", que abre o pedido no
        cardápio (o link sem o ?salao= também abre); outra casa não
        dispara o envio na hora;
     9. sem cartão: a casa para, o pedido volta ao botão, o cartão de
        Notificações pede o cartão; "Já cadastrei, conferir" religa;
    10. desconectar; ?whatsapp=fim esconde de novo.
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
const post = (url, corpo) => fetch(BASE + url, { method: 'POST', headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify(corpo || {}) }).then(r => r.json());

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

await post('/meta-falsa/estado', { zerar: true });
const m = Date.now().toString(36) + Math.floor(Math.random()*1000);
const dono = aba();
await dono.criarConta({ email:`zaploja-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono do Zap',
  telefone:'+5511' + (950000000 + (Date.now() % 10000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Lanchonete do Zap ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3310', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id, SLUG = cr[0].slug;
await dono.inserir('produtos', { salaoId, nome:'X-Tudo', preco:30, custo:0, estoque:0, ativo:true, vendaOnline:true, categoria:'Lanches' });
await dono.atualizar('saloes', salaoId, { whatsapp:'(11) 98111-3310',
  cfg:{ pagamentos:{ formas:['pix', 'dinheiro'], pix:'pix@lanchonete.com' },
        pedidos:{ tempo:'30 min', pagamentos:['pix', 'dinheiro'], segmento:'lanchonete',
                  taxas:[{ bairro:'Centro', taxa:5 }] } } });
const xtudo = (await dono.lista('produtos', { salaoId }))[0].id;
const cli = aba();
const pedir = async (tel, entrega) => {
  const r = await cli.chamar('fazer_pedido', { p_slug: SLUG, p_pedido: { nome:'Joana Lima', telefone: tel,
    entrega: entrega || 'retirada', pagamento:'dinheiro', itens:[{ produto: xtudo, quantidade: 1 }],
    endereco: entrega === 'entrega' ? { rua:'Rua das Flores', numero:'120', bairro:'Centro' } : undefined } });
  return Array.isArray(r) ? r[0] : r;
};
const CURTOS = ['pedihub_pedido_confirmado', 'pedihub_pedido_a_caminho', 'pedihub_pedido_pronto', 'pedihub_pedido_cancelado'];
const COMPLETOS = ['pedihub_pedido_completo', 'pedihub_pedido_saiu', 'pedihub_pedido_retirar'];
const enviadasNaMeta = () => fetch(BASE + '/meta-falsa/enviadas').then(r => r.json());

/* A janela do Facebook, de mentira: o SDK define o FB; o login abre um
   quadro em www.facebook.com que manda a mensagem do cadastro ao painel
   (com a origem de verdade do Facebook) e devolve o código. */
const SDK_FALSO = `
  window.FB = {
    init(o){ window.__fbInit = o; },
    login(cb, opc){
      window.__fbOpc = opc;
      if(window.__fbCancelar){ setTimeout(() => cb({ authResponse: null, status: 'unknown' }), 100); return; }
      const f = document.createElement('iframe');
      f.style.display = 'none';
      f.src = 'https://www.facebook.com/cadastro-falso';
      document.body.appendChild(f);
      setTimeout(() => cb({ authResponse: { code: 'CODIGO-META' }, status: 'connected' }), 500);
    },
  };
  setTimeout(() => window.fbAsyncInit && window.fbAsyncInit(), 0);`;
const JANELA_FALSA = `<!doctype html><script>
  parent.postMessage(JSON.stringify({ type: 'WA_EMBEDDED_SIGNUP', event: 'FINISH_WHATSAPP_BUSINESS_APP_ONBOARDING',
    data: { phone_number_id: '908070605040', waba_id: '102030405060' } }), '*');
</script>`;

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
const ctx = await nav.newContext({ viewport:{ width:412, height:900 }, isMobile:true, hasTouch:true });
const p = await ctx.newPage();
p.on('pageerror', e => erros.push('painel: ' + e.message));
p.on('dialog', x => x.accept());
let sdkPedido = 0;
await ctx.route('https://connect.facebook.net/**', r => { sdkPedido++; r.fulfill({ status: 200, contentType: 'text/javascript', body: SDK_FALSO }); });
await ctx.route('https://www.facebook.com/**', r => r.fulfill({ status: 200, contentType: 'text/html', body: JANELA_FALSA }));
// O config.js da bancada, com o App ID e a configuração da Meta quando o teste quiser.
let metaCfg = { appId: '', configId: '' };
await ctx.route(BASE + '/config.js', r => r.fulfill({ status: 200, contentType: 'text/javascript',
  body: `window.PEDIHUB = { url:${JSON.stringify(BASE)}, chave:'chave-de-bancada', ambiente:'bancada', meta:${JSON.stringify(metaCfg)} };` }));
await p.addInitScript(([b, s]) => {
  if(location.pathname.endsWith('app.html')) localStorage.setItem('pedihub.sessao', JSON.stringify(s));
}, [BASE, dono.sessao()]);

/* A caixa do aviso no cartão de UM pedido (a lista tem vários). */
const autoDe = i => `#tela-pedidos .pedido-cartao[data-pedido="${i}"] .pd-auto`;
const textoAuto = async i => limpo(await p.evaluate(s => (document.querySelector(s) || {}).textContent || '', autoDe(i)));
const esperarAuto = (i, re) => p.waitForFunction(([s, r]) => new RegExp(r).test((document.querySelector(s) || {}).textContent || ''),
  [autoDe(i), re.source], { timeout: 8000 }).then(() => true, () => false);
/* A resposta do envio na hora (o painel chama depois de mudar o pedido). */
const agora = () => p.waitForResponse(r => r.url().includes('/functions/v1/whatsapp-conectar')
  && /"agora"/.test(r.request().postData() || ''), { timeout: 10000 }).then(r => r.json()).catch(e => ({ erro: e.message }));

const abrir = async (q) => {
  await p.goto(BASE + '/app.html' + (q || ''));
  await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.produtos) && bd.produtos.length >= 1, null, { timeout: 20000 });
  await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); window.tocarSomDePedido = () => {}; });
};
const notificacoes = async () => {
  await p.evaluate(() => { irPara('salao'); trocarAbaSalao('notificacoes'); });
  await p.waitForTimeout(900);
};
const cartao = async () => limpo(await p.textContent('#cartaoWhatsLoja'));

secao('1. Escondido');
await abrir();
await notificacoes();
igual('sem o modo de teste: o cartão novo escondido, o de sempre aparece',
  await p.evaluate(() => [document.getElementById('cartaoWhatsLoja').hidden, document.getElementById('notifPedidos').hidden]), [true, false]);
verdade('e o SDK do Facebook nem é carregado', sdkPedido === 0);

secao('2. ?whatsapp=teste: o cartão novo');
await abrir('?whatsapp=teste');
await notificacoes();
igual('o cartão novo aparece no lugar do de sempre',
  await p.evaluate(() => [document.getElementById('cartaoWhatsLoja').hidden, document.getElementById('notifPedidos').hidden]), [false, true]);
let t = await cartao();
verdade('"WhatsApp da lanchonete", do número da lanchonete', /WhatsApp da lanchonete/.test(t) && /número da lanchonete/.test(t), t);
verdade('o que vai precisar: WhatsApp Business, Facebook, cartão', /WhatsApp Business/.test(t) && /conta no Facebook/.test(t) && /cartão para a Meta/.test(t), t);
verdade('"O WhatsApp continua funcionando normal no celular da loja"', /continua funcionando normal no celular da loja/.test(t), t);
verdade('o botão verde "Conectar WhatsApp", com o ícone', !!(await p.$('#cartaoWhatsLoja .wz-bt svg')) && /Conectar WhatsApp/.test(t));
verdade('sem travessão no cartão', !/—/.test(t), t);
igual('o modo de teste fica lembrado neste aparelho', await p.evaluate(() => localStorage.getItem('pedihub.whatsapp.teste')), '1');
if(process.env.SAIDA) await (await p.$('#cartaoWhatsLoja')).screenshot({ path: process.env.SAIDA + '/wz-desligado.png' });

secao('3. Sem o App ID no config.js');
await p.click('#btConectarWhats');
await p.waitForTimeout(300);
verdade('avisa que está sendo liberada, sem erro', /ainda está sendo liberada pela Meta/.test(await cartao()), await cartao());
verdade('e o SDK não foi carregado', sdkPedido === 0);

secao('4. A janela fechada sem terminar');
metaCfg = { appId: 'META-APP', configId: 'CFG-PEDIHUB' };
await abrir();
await notificacoes();
await p.waitForFunction(() => window.FB && window.__fbInit, null, { timeout: 8000 });
igual('o SDK abre com o App ID do config.js', await p.evaluate(() => window.__fbInit.appId), 'META-APP');
await p.evaluate(() => { window.__fbCancelar = true; });
await p.click('#btConectarWhats');
await p.waitForTimeout(600);
verdade('"A conexão não terminou"', /A conexão não terminou/.test(await cartao()), await cartao());

secao('5. Conectar');
// Uma mensagem de outro site, fingindo ser a janela da Meta: o painel ignora.
await p.evaluate(() => { window.__fbCancelar = false;
  window.postMessage(JSON.stringify({ type: 'WA_EMBEDDED_SIGNUP', event: 'FINISH',
    data: { phone_number_id: '111111111111', waba_id: '999999999999' } }), '*'); });
await p.waitForTimeout(200);
await p.click('#btConectarWhats');
await p.waitForFunction(() => /Conectado:/.test(document.getElementById('cartaoWhatsLoja').textContent), null, { timeout: 15000 });
const opc = await p.evaluate(() => window.__fbOpc);
igual('a janela da Meta (v4): a configuração do PediHub, o código, o WhatsApp Business, sem versão no extras',
  [opc.config_id, opc.response_type, opc.override_default_response_type, opc.extras.featureType,
   'sessionInfoVersion' in opc.extras, 'version' in opc.extras],
  ['CFG-PEDIHUB', 'code', true, 'whatsapp_business_app_onboarding', false, false]);
igual('a janela da Meta contou a conta e o número (e a mensagem de outro site foi ignorada)',
  await p.evaluate(() => { const s = whatsLojaDoSalao().sessao || {}; return [s.event, (s.data || {}).waba_id]; }),
  ['FINISH_WHATSAPP_BUSINESS_APP_ONBOARDING', '102030405060']);
t = await cartao();
verdade('"Pronto! O WhatsApp da lanchonete está conectado."', /Pronto! O WhatsApp da lanchonete está conectado\./.test(t), t);
verdade('o número da loja: (11) 98111-3310', /Conectado: \(11\) 98111-3310/.test(t), t);
igual('os quatro modelos em análise, sem "pedido novo"',
  await p.$$eval('#cartaoWhatsLoja .wz-mod', e => e.map(x => x.innerText.replace(/\s+/g, ' ').trim())),
  ['Pedido aceito Em análise', 'Saiu para entrega Em análise', 'Pronto para retirada Em análise', 'Pedido cancelado Em análise']);
verdade('enquanto isso, o botão de sempre', /use o botão Enviar no WhatsApp do pedido/.test(t), t);
let meta = await post('/meta-falsa/estado', {});
igual('na Meta: a conta assinada, os sete modelos criados (4 curtos e 3 completos), o número NÃO registrado (coexistência)',
  [meta.assinada, meta.modelos.sort(), meta.registrada], [true, CURTOS.concat(COMPLETOS).sort(), false]);
let w = await dono.chamar('whatsapp_da_loja', { p_salao: salaoId });
igual('no banco: o número, a coexistência, sem o token', [w.telefone, w.coexistencia, w.estado, 'token' in w],
  ['+55 11 98111-3310', true, 'ligado', false]);
if(process.env.SAIDA) await (await p.$('#cartaoWhatsLoja')).screenshot({ path: process.env.SAIDA + '/wz-preparando.png' });

secao('6. A Meta aprova');
await p.click('#cartaoWhatsLoja button:has-text("Conferir de novo")');
await p.waitForTimeout(1200);
verdade('ainda em análise: "Confira de novo daqui a pouco"', /Ainda há mensagem em análise/.test(await cartao()), await cartao());
await post('/meta-falsa/estado', { aprovar: CURTOS });   // os completos ficam em análise
await p.click('#cartaoWhatsLoja button:has-text("Conferir de novo")');
await p.waitForSelector('#cartaoWhatsLoja .wz-tog', { timeout: 8000 });
t = await cartao();
verdade('"Tudo certo: os avisos saem sozinhos." (os completos em análise não seguram a casa)', /Tudo certo: os avisos saem sozinhos\./.test(t), t);
igual('os quatro avisos, ligados (e nada de "pedido novo")',
  await p.$$eval('#cartaoWhatsLoja .wz-tog', e => e.map(x => [x.querySelector('div').firstChild.textContent.trim(),
    x.querySelector('.wz-sw').getAttribute('aria-checked')])),
  [['Pedido aceito', 'true'], ['Saiu para entrega', 'true'], ['Pronto para retirada', 'true'], ['Pedido cancelado', 'true']]);
verdade('a conta do mês, cobrada pela Meta', /Este mês: 0 mensagens, cerca de R\$\s*0,00 cobrados pela Meta no seu cartão/.test(t), t);
await p.click('#cartaoWhatsLoja .wz-sw[data-aviso="pedido_cancelado"]');
await p.waitForTimeout(1000);
w = await dono.chamar('whatsapp_da_loja', { p_salao: salaoId });
igual('desligar "Pedido cancelado" grava no banco', [w.avisos.pedido_cancelado, w.avisos.pedido_pronto], [false, true]);
igual('e o interruptor fica desligado',
  await p.$eval('#cartaoWhatsLoja .wz-sw[data-aviso="pedido_cancelado"]', e => e.getAttribute('aria-checked')), 'false');
await p.click('#cartaoWhatsLoja .wz-sw[data-aviso="pedido_cancelado"]');
await p.waitForTimeout(1000);
igual('ligar de novo', (await dono.chamar('whatsapp_da_loja', { p_salao: salaoId })).avisos.pedido_cancelado, true);
if(process.env.SAIDA) await (await p.$('#cartaoWhatsLoja')).screenshot({ path: process.env.SAIDA + '/wz-ligado.png' });

secao('7. A mensagem de teste');
await p.click('#cartaoWhatsLoja button:has-text("Mandar uma mensagem de teste")');
await p.waitForTimeout(300);
verdade('sem número: pede o WhatsApp com DDD', /Digite o WhatsApp com DDD/.test(await cartao()));
await p.fill('#wzTesteTel', '(11) 97700-3003');
await p.click('#cartaoWhatsLoja button:has-text("Mandar uma mensagem de teste")');
await p.waitForTimeout(1500);
verdade('"Mensagem de teste enviada"', /Mensagem de teste enviada/.test(await cartao()), await cartao());
let enviadas = await fetch(BASE + '/meta-falsa/enviadas').then(r => r.json());
igual('saiu pelo número da loja, o modelo "pedido aceito", para o 55 + número',
  enviadas.map(e => [e.para, e.modelo, e.vars.length]), [['5511977003003', 'pedihub_pedido_confirmado', 5]]);

secao('8. O pedido: avisado sozinho');
const ped = await pedir('11977004004');
await p.evaluate(() => irPara('pedidos'));
await p.waitForTimeout(500);
await p.evaluate(() => carregarPedidos());
await p.waitForSelector('.pedido-cartao');
const id = await p.evaluate(n => pedidosLista.find(x => x.numero === n).id, ped.numero);
const card = `.pedido-cartao[data-id="${id}"], .pedido-cartao:has([data-id="${id}"])`;
let vem = agora();
await p.evaluate(i => mudarPedido(i, 'em_preparo'), id);
igual('tocou em Aceitar: o aviso sai na hora, pelo painel (sem esperar o despertador)', await vem, { ok: true, enviadas: 1, falhas: 0 });
enviadas = await enviadasNaMeta();
const ultima = enviadas[enviadas.length - 1];
igual('o completo ainda em análise: sai o curto, com o nome, a casa e o número do pedido',
  [ultima.para, ultima.modelo, ultima.vars[0], ultima.vars[1].startsWith('Lanchonete do Zap'), ultima.vars[2], ultima.link],
  ['5511977004004', 'pedihub_pedido_confirmado', 'Joana', true, String(ped.numero), '']);
igual('o despertador não manda de novo', await post('/bancada/despachar-whatsapp', {}), { enviadas: 0, falhas: 0 });
await esperarAuto(id, /Avisado sozinho/);
t = await textoAuto(id);
verdade('o cartão vira "Avisado sozinho" sozinho, sem o botão de sempre',
  /Avisado sozinho/.test(t) && !(await p.$(`#tela-pedidos .pedido-cartao[data-pedido="${id}"] .pd-zap`)), t);
verdade('"✓ Avisado sozinho: pedido aceito", "Saiu às HH:MM pelo WhatsApp da lanchonete"',
  /✓ Avisado sozinho: pedido aceito/.test(t) && /Saiu às \d\d:\d\d pelo WhatsApp da lanchonete/.test(t), t);
const horaCasa = await p.evaluate(i => horaDoPedido(whatsLojaDoSalao().avisos[i + ':pedido_confirmado'].enviadoEm), id);
verdade('a hora é a da casa (o fuso do estabelecimento), como no alto do cartão', t.includes('Saiu às ' + horaCasa), horaCasa + ' | ' + t);

secao('8b. A casa conectada antes do 102 (só os modelos curtos)');
await post('/bancada/whatsapp-modelos', { salao: salaoId, modelos: Object.fromEntries(CURTOS.map(n => [n, 'APPROVED'])) });
await post('/meta-falsa/estado', { apagar: COMPLETOS });
const pedB = await pedir('11977007007');
await p.evaluate(() => carregarPedidos());
await p.waitForFunction(n => pedidosLista.some(x => x.numero === n), pedB.numero, { timeout: 8000 });
const idB = await p.evaluate(n => pedidosLista.find(x => x.numero === n).id, pedB.numero);
vem = agora();
await p.evaluate(i => mudarPedido(i, 'em_preparo'), idB);
igual('aceitou: sai na hora', await vem, { ok: true, enviadas: 1, falhas: 0 });
enviadas = await enviadasNaMeta();
igual('o completo não existe nessa casa: sai o curto', enviadas[enviadas.length - 1].modelo, 'pedihub_pedido_confirmado');
meta = await post('/meta-falsa/estado', {});
igual('e os três completos são criados na conta dela, sozinhos', COMPLETOS.every(n => meta.modelos.includes(n)), true);
w = await dono.chamar('whatsapp_da_loja', { p_salao: salaoId });
igual('o banco lembra deles (em análise), e a casa continua ligada',
  [COMPLETOS.map(n => (w.modelos || {})[n]), w.estado], [['PENDING', 'PENDING', 'PENDING'], 'ligado']);

secao('8c. A Meta aprova os completos: o pedido completo');
await post('/meta-falsa/estado', { aprovar: true });
vem = agora();
await p.evaluate(i => mudarPedido(i, 'pronto'), id);
igual('pronto: sai na hora', await vem, { ok: true, enviadas: 1, falhas: 0 });
enviadas = await enviadasNaMeta();
let msg = enviadas[enviadas.length - 1];
igual('"pronto para retirada" completo: o nome, o número, a casa, onde buscar, o total e o pagamento, sem botão',
  [msg.modelo, msg.vars[0], msg.vars[1], msg.vars[2].startsWith('Lanchonete do Zap'), msg.vars[3], msg.vars[4], msg.vars[5], msg.link],
  ['pedihub_pedido_retirar', 'Joana', String(ped.numero), true, 'Retirar no balcão', 'R$ 30,00', 'Dinheiro', '']);
igual('o banco anota o modelo aprovado', (await dono.chamar('whatsapp_da_loja', { p_salao: salaoId })).modelos.pedihub_pedido_retirar, 'APPROVED');
await esperarAuto(id, /pronto para retirada/);
verdade('pronto: "✓ Avisado sozinho: pronto para retirada", sem o botão roxo',
  /✓ Avisado sozinho: pronto para retirada/.test(await textoAuto(id))
  && !(await p.$(`#tela-pedidos .pedido-cartao[data-pedido="${id}"] .pd-zap-pronto`)), await textoAuto(id));
if(process.env.SAIDA){
  await p.evaluate(s => document.querySelector(s).scrollIntoView({ block: 'center' }), autoDe(id));
  await p.waitForTimeout(300);
  await (await p.$(`#tela-pedidos .pedido-cartao[data-pedido="${id}"]`)).screenshot({ path: process.env.SAIDA + '/wz-pedido.png' });
}
await p.evaluate(() => trocarModoPedidos('quadro'));
await p.waitForTimeout(1200);
await p.evaluate(i => P2.detalhes(i), id);
await p.waitForSelector('#modalCorpo .pd-auto', { timeout: 8000 });
verdade('Quadro: a janela do pedido mostra "Avisado sozinho"', /Avisado sozinho: pronto para retirada/.test(limpo(await p.textContent('#modalCorpo .pd-auto'))));
await p.evaluate(() => fecharModal());
await p.evaluate(() => trocarModoPedidos('simples'));
await p.waitForSelector(`#tela-pedidos3 .ps-card[data-pedido="${id}"] .ps-zap-auto`, { timeout: 8000 });
verdade('Simples: "✓ Avisado sozinho", sem o botão verde',
  /Avisado sozinho: pronto para retirada/.test(limpo(await p.textContent(`#tela-pedidos3 .ps-card[data-pedido="${id}"] .ps-zap-auto`)))
  && !(await p.$(`#tela-pedidos3 .ps-card[data-pedido="${id}"] a.ps-zap`)));
await p.evaluate(() => trocarModoPedidos('lista'));
await p.waitForSelector(autoDe(id) + ' a.pd-auto-manual', { timeout: 8000 });
await p.click(autoDe(id) + ' a.pd-auto-manual');
await p.waitForSelector(`#tela-pedidos .pedido-cartao[data-pedido="${id}"] .pd-zap-pronto a.pd-zap-b`, { timeout: 8000 });
verdade('"Enviar de novo pelo botão": volta o botão roxo de sempre', !(await p.$(autoDe(id))));

const pedE = await pedir('11977008008', 'entrega');
await p.evaluate(() => carregarPedidos());
await p.waitForFunction(n => pedidosLista.some(x => x.numero === n), pedE.numero, { timeout: 8000 });
const idE = await p.evaluate(n => pedidosLista.find(x => x.numero === n).id, pedE.numero);
vem = agora();
await p.evaluate(i => mudarPedido(i, 'em_preparo'), idE);
igual('entrega aceita: sai na hora', await vem, { ok: true, enviadas: 1, falhas: 0 });
enviadas = await enviadasNaMeta();
msg = enviadas[enviadas.length - 1];
igual('"pedido aceito" completo: itens com valor, endereço, pagamento, total com a taxa e a previsão',
  [msg.modelo, msg.vars.length, msg.vars[0], msg.vars[1], msg.vars[3], msg.vars[4], msg.vars[5], msg.vars[6], msg.vars[7]],
  ['pedihub_pedido_completo', 8, 'Joana', String(pedE.numero), '1x X-Tudo (R$ 30,00)', 'Entrega: Rua das Flores, 120 · Centro',
   'Dinheiro', 'R$ 35,00 (com R$ 5,00 de entrega)', '30 min']);
igual('nenhum valor com quebra de linha', msg.vars.some(v => /[\n\t]/.test(v)), false);
const LINK = 'https://pedihubgestao.com.br/cardapio.html?pedido=' + pedE.token;
igual('o botão "Acompanhar o pedido" abre o pedido no cardápio', msg.link, LINK);
vem = agora();
await p.evaluate(i => mudarPedido(i, 'saiu'), idE);
igual('saiu para entrega: sai na hora', await vem, { ok: true, enviadas: 1, falhas: 0 });
enviadas = await enviadasNaMeta();
msg = enviadas[enviadas.length - 1];
igual('"saiu para entrega" completo: o endereço, o total, o pagamento e o botão',
  [msg.modelo, msg.vars.length, msg.vars[3], msg.vars[4], msg.vars[5], msg.link],
  ['pedihub_pedido_saiu', 6, 'Entrega: Rua das Flores, 120 · Centro', 'R$ 35,00', 'Dinheiro', LINK]);
verdade('o cartão da entrega: "✓ Avisado sozinho: saiu para entrega"', await esperarAuto(idE, /✓ Avisado sozinho: saiu para entrega/), await textoAuto(idE));

// O link do botão, como o cliente abre: sem o ?salao= (a Meta só deixa variar o fim do endereço).
const c = await ctx.newPage();
c.on('pageerror', e => erros.push('cardápio: ' + e.message));
await c.goto(BASE + '/cardapio.html?pedido=' + pedE.token);
await c.waitForFunction(() => typeof tela !== 'undefined' && tela === 'acompanhar'
  && /X-Tudo/.test((document.getElementById('acompanharCorpo') || {}).textContent || ''), null, { timeout: 20000 })
  .then(() => ok('o link do botão abre o pedido do cliente no cardápio'), () => nao('o link do botão abre o pedido do cliente no cardápio'));
igual('e o endereço ganha a casa (o voltar leva ao cardápio dela)', new URL(c.url()).searchParams.get('salao'), SLUG);
await c.goto(BASE + '/cardapio.html?pedido=00000000-0000-4000-8000-000000000000');
await c.waitForFunction(() => /Não achei este pedido/.test(document.body.textContent), null, { timeout: 20000 })
  .then(() => ok('link errado: "Não achei este pedido", sem quebrar'), () => nao('link errado: "Não achei este pedido", sem quebrar'));
await c.close();

// O envio na hora é só para a equipe da casa.
const outro = aba();
await outro.criarConta({ email:`zapoutro-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono de Outra',
  telefone:'+5511' + (960000000 + (Date.now() % 10000000)) });
let recusa = '';
try { await outro.borda('whatsapp-conectar', { acao: 'agora', salaoId }); } catch(e){ recusa = e.message; }
verdade('outra conta não dispara o envio na hora desta casa', /permissão|Só a equipe|não autorizado/i.test(recusa), recusa);

secao('9. Sem cartão');
await post('/meta-falsa/estado', { semCartao: true });
const ped2 = await pedir('11977005005');
await p.evaluate(() => carregarPedidos());
await p.waitForFunction(n => pedidosLista.some(x => x.numero === n), ped2.numero, { timeout: 8000 });
const id2 = await p.evaluate(n => pedidosLista.find(x => x.numero === n).id, ped2.numero);
vem = agora();
await p.evaluate(i => mudarPedido(i, 'em_preparo'), id2);
igual('a Meta recusa (sem cartão): nada sai', await vem, { ok: true, enviadas: 0, falhas: 1 });
w = await dono.chamar('whatsapp_da_loja', { p_salao: salaoId });
igual('a casa para: "sem_cartao"', w.estado, 'sem_cartao');
await p.evaluate(() => { whatsLojaDoSalao().info = null; return carregarPedidos(); });
await p.waitForTimeout(800);
const cx2 = await p.evaluate(i => caixaZapDoPedido(pedidosLista.find(x => x.id === i)), id2);
verdade('o pedido volta ao botão de sempre ("Avise o cliente no WhatsApp")', /Avise o cliente no WhatsApp/.test(cx2) && !/pd-auto/.test(cx2), cx2.slice(0, 120));
await notificacoes();
t = await cartao();
verdade('Notificações: "Falta o cartão na Meta", com o link da Meta', /Falta o cartão na Meta\./.test(t)
  && (await p.getAttribute('#cartaoWhatsLoja a.btn-p', 'href')).startsWith('https://business.facebook.com/'), t);
verdade('"o PediHub não cobra pelas mensagens"', /o PediHub não cobra pelas mensagens/.test(t), t);
if(process.env.SAIDA) await (await p.$('#cartaoWhatsLoja')).screenshot({ path: process.env.SAIDA + '/wz-cartao.png' });
await post('/meta-falsa/estado', { semCartao: false });
await p.click('#cartaoWhatsLoja button:has-text("Já cadastrei, conferir")');
await p.waitForSelector('#cartaoWhatsLoja .wz-tog', { timeout: 8000 });
igual('"Já cadastrei, conferir" religa', (await dono.chamar('whatsapp_da_loja', { p_salao: salaoId })).estado, 'ligado');

secao('9b. A Meta recusa com o código 100: o motivo fica guardado');
await post('/meta-falsa/estado', { recusar: 'Parameter of type text is missing text value' });
const ped3 = await pedir('11977006006');
await p.evaluate(() => carregarPedidos());
await p.waitForFunction(n => pedidosLista.some(x => x.numero === n), ped3.numero, { timeout: 8000 });
const id3 = await p.evaluate(n => pedidosLista.find(x => x.numero === n).id, ped3.numero);
vem = agora();
await p.evaluate(i => mudarPedido(i, 'em_preparo'), id3);
igual('a Meta recusa (código 100): nada sai', await vem, { ok: true, enviadas: 0, falhas: 1 });
const av3 = (await dono.chamar('whatsapp_avisos_dos_pedidos', { p_salao: salaoId })).find(a => a.pedido === id3) || {};
verdade('o aviso guarda o motivo que a Meta escreveu',
  /A Meta recusou a mensagem: algum dado não confere\. Motivo da Meta: Parameter of type text is missing text value/.test(av3.erro || ''), av3.erro);
igual('o aviso tenta de novo depois (pendente), e a casa continua ligada',
  [av3.status, (await dono.chamar('whatsapp_da_loja', { p_salao: salaoId })).estado], ['pendente', 'ligado']);
await p.evaluate(() => irPara('pedidos'));
await p.evaluate(() => carregarPedidos());
verdade('o cartão do pedido: "Enviando sozinho: pedido aceito" (vai tentar de novo)', await esperarAuto(id3, /Enviando sozinho: pedido aceito/), await textoAuto(id3));
await notificacoes();
await post('/meta-falsa/estado', { recusar: '' });

secao('10. Desconectar e esconder');
await p.click('#cartaoWhatsLoja button:has-text("Desconectar")');
await p.waitForSelector('#btConectarWhats', { timeout: 8000 });
verdade('volta a "Conectar WhatsApp", com o aviso de que voltou ao botão', /Desconectado\. Os avisos voltam a ser pelo botão/.test(await cartao()), await cartao());
meta = await post('/meta-falsa/estado', {});
igual('a conta da Meta sem a assinatura do PediHub, e o banco sem a conexão',
  [meta.assinada, (await dono.chamar('whatsapp_da_loja', { p_salao: salaoId })).conectado], [false, false]);
await abrir('?whatsapp=fim');
await notificacoes();
igual('?whatsapp=fim: escondido de novo',
  await p.evaluate(() => [document.getElementById('cartaoWhatsLoja').hidden, document.getElementById('notifPedidos').hidden,
    localStorage.getItem('pedihub.whatsapp.teste')]), [true, false, null]);

igual('nenhum erro de JavaScript', erros, []);
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam.`);
process.exit(falhou ? 1 : 0);
