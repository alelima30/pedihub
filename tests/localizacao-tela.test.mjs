/* ===========================================================================
   PediHub — A localização do cliente em toda entrega (97, Meu negócio)

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     PLAYWRIGHT=/caminho/node_modules/playwright node tests/localizacao-tela.test.mjs

   "No pedido é bom sempre confirmar a localização, em todos os pedidos,
   deixar isso configurável no Meu negócio." O que se cobra:

     1. em Meu negócio → Dados, a régua: Pedir em toda entrega (o padrão),
        Obrigatória em toda entrega, ou Só bairro fora da lista; o Salvar grava
        sem mexer no resto da configuração dos pedidos;
     2. obrigatória: o link mostra "Sua localização *", não deixa pedir sem
        ela (e o banco também recusa); com ela, o pedido entra com o ponto;
     3. o painel mostra "Ver no mapa" no cartão (Simples) e nos detalhes
        (Quadro), em pedido de bairro da lista;
     4. o link do entregador abre o Google Maps e o Waze no ponto;
     5. pedir: o cliente pode pular; só fora da lista: o campo some;
     6. celular sem nada saindo da tela, e nenhum erro no console.

   Com SAIDA=/pasta, guarda as fotos.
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

const banco = new pg.Client({ host: process.env.PGHOST || '/tmp',
  port: Number(process.env.PGPORT || 5444), user: process.env.PGUSER || 'postgres',
  database: process.env.PGBANCO || 'app' });
await banco.connect();
const um = async (sql, args) => (await banco.query(sql, args)).rows[0];

const m = Date.now().toString(36) + Math.floor(Math.random() * 1000);
const fmt = t => `(${t.slice(0, 2)}) ${t.slice(2, 7)}-${t.slice(7)}`;
const novoTel = () => '119' + String(Math.floor(10000000 + Math.random() * 89999999));

secao('0. Uma lanchonete que entrega no Centro');
const A = aba();
await A.criarConta({ email:`loc-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dona Loc',
  telefone:'+5511' + (920000000 + (Date.now() % 30000000)) });
const cr = await A.chamar('criar_salao', { p_nome_salao: 'Lanche do Ponto ' + m, p_tipo:'restaurante',
  p_telefone:'(11) 98111-3252', p_documento:null, p_origem:null });
const salao = cr[0].salao_id, SLUG = cr[0].slug;
const xId = (await A.inserir('produtos', { salaoId: salao, nome:'X-Burger', preco:25, custo:0, estoque:0,
  ativo:true, vendaOnline:true, categoria:'Lanches' })).id;
await A.atualizar('saloes', salao, { cfg:{ pedidos:{ tempo:'40 min', taxas:[{ bairro:'Centro', taxa:5 }, { bairro:'Jardim América', taxa:7 }],
  entregadores:['Beto'] } } });
const cfgDoBanco = async () => (await um(`select cfg->'pedidos' p from public.saloes where id = $1`, [salao])).p;

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
const vigiar = (pg_, nome) => {
  pg_.on('pageerror', e => erros.push(nome + ': ' + e.message));
  pg_.on('console', msg => { if(msg.type() === 'error' && !/Failed to load resource|favicon|ERR_|net::/i.test(msg.text()))
    erros.push(nome + ' console: ' + msg.text()); });
};

/* ══════════════════════════════════════════════════════════════════════════
   1. MEU NEGÓCIO
   ══════════════════════════════════════════════════════════════════════════ */
secao('1. Meu negócio → Dados: a régua da localização');
const ctxP = await nav.newContext({ viewport:{ width:1280, height:900 } });
const p = await ctxP.newPage();
vigiar(p, 'painel');
p.on('dialog', d => d.accept());
await p.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(location.pathname.endsWith('app.html')){
    localStorage.setItem('pedihub.sessao', JSON.stringify(s));
    localStorage.setItem('pedihub.pedidos.modo', 'simples');
  }
}, [BASE, A.sessao()]);
await p.goto(BASE + '/app.html');
await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.saloes), null, { timeout: 20000 });
const abrirNegocio = async () => {
  await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); irPara('salao'); trocarAbaSalao('dados'); });
  await p.waitForSelector('#reguaLocalizacao button', { timeout: 8000 }).catch(() => {});
};
await abrirNegocio();
const regua = async () => p.evaluate(() => ({
  titulo: document.querySelector('#blocoLocalizacao h3').textContent.trim(),
  botoes: [...document.querySelectorAll('#reguaLocalizacao button')].map(b => b.textContent.trim() + (b.classList.contains('on') ? '*' : '')),
  explica: document.getElementById('explicaLocalizacao').textContent.replace(/\s+/g, ' ').trim() }));
const r0 = await regua();
igual('o título e as três escolhas, com "Pedir em toda entrega" marcada (o padrão)', [r0.titulo, r0.botoes],
  ['Localização do cliente na entrega', ['Pedir em toda entrega*', 'Obrigatória em toda entrega', 'Só bairro fora da lista']]);
verdade('a explicação diz que o cliente pode pular', /O cliente pode pular/.test(r0.explica), r0.explica);
await p.click('#reguaLocalizacao button:has-text("Obrigatória em toda entrega")');
const r1 = await regua();
verdade('obrigatória: a explicação avisa que sem a localização só dá para retirar',
  r1.botoes[1] === 'Obrigatória em toda entrega*' && /não consegue pedir entrega, só retirar/.test(r1.explica), JSON.stringify(r1));
verdade('nenhum travessão nos textos', !/—/.test(r0.explica + r1.explica + r0.titulo));
if(SAIDA){ await p.locator('#blocoLocalizacao').scrollIntoViewIfNeeded(); await p.waitForTimeout(300);
  await p.locator('#blocoLocalizacao').screenshot({ path: path.join(SAIDA, 'loc-meu-negocio.png') }); }
await p.evaluate(() => salvarCadastroSalao());
await p.waitForTimeout(1500);
const c1 = await cfgDoBanco();
igual('Salvar grava "exigir", e a lista de bairros e os entregadores continuam',
  [c1.localizacao, (c1.taxas || []).length, c1.entregadores], ['exigir', 2, ['Beto']]);
await abrirNegocio();
igual('reabriu: a escolha salva continua marcada', (await regua()).botoes[1], 'Obrigatória em toda entrega*');

/* ══════════════════════════════════════════════════════════════════════════
   2. O LINK, COM A LOCALIZAÇÃO OBRIGATÓRIA
   ══════════════════════════════════════════════════════════════════════════ */
secao('2. Obrigatória, e o celular não deixa: o link não deixa pedir entrega');
const NOMINATIM = 'https://nominatim.openstreetmap.org/reverse';
const abrirPedido = async (q, bairro, antes) => {
  await q.goto(BASE + '/cardapio.html?salao=' + SLUG);
  await q.waitForFunction(() => typeof mudarNoCarrinho === 'function' && typeof pedidosCasa !== 'undefined' && pedidosCasa,
    null, { timeout: 15000 });
  await q.evaluate(([id, geo, eu]) => {
    if(geo) PEDIHUB.geocoder = geo;
    if(eu) localStorage.setItem('pedihub.pedido.eu', JSON.stringify(eu)); else localStorage.removeItem('pedihub.pedido.eu');
    pedidoForm = null; mudarNoCarrinho(id, 1); irPara('pedido');
  }, [xId, (antes || {}).geo || null, (antes || {}).eu || null]);
  await q.waitForTimeout(400);
  if(!(antes || {}).eu) await q.evaluate(() => escolherNoPedido('entrega', 'entrega'));
  await q.waitForTimeout(300);
  if(bairro) await q.selectOption('#pdBairro', bairro);
};
const ctxN = await nav.newContext({ viewport:{ width:412, height:870 }, isMobile:true, hasTouch:true });
const n = await ctxN.newPage();
vigiar(n, 'link sem permissão');
await abrirPedido(n, null);
igual('o link sabe que é obrigatória', await n.evaluate(() => pedidosCasa.localizacao), 'exigir');
igual('o campo "Sua localização *" vem primeiro, antes da rua', await n.evaluate(() => {
  const l = document.querySelector('.pd-local-campo'), r = document.getElementById('pdRua');
  return [l && l.querySelector('label').textContent.replace(/\s+/g, ' ').trim(),
          !!(l && r && (l.compareDocumentPosition(r) & Node.DOCUMENT_POSITION_FOLLOWING))]; }), ['Sua localização *', true]);
await n.waitForFunction(() => !formDoPedido().localBuscando, null, { timeout: 20000 }).catch(() => {});
const negou = limpo(await n.textContent('#pdLocal'));
verdade('tocou em Entrega, o link já pediu; o celular não deixou: a tela diz que é obrigatória',
  /Para entrega ela é obrigatória|Confira se o GPS está ligado/.test(negou) && await n.isVisible('#pdLocalBt'), negou);
await n.fill('#pdRua', 'Rua das Flores');
await n.fill('#pdNumero', '45');
await n.selectOption('#pdBairro', 'Centro');
await n.fill('#pdNome', 'Paula Ponto');
await n.fill('#pdTel', fmt(novoTel()));
await n.evaluate(() => escolherNoPedido('pagamento', 'pix'));
await n.waitForTimeout(200);
await n.evaluate(() => confirmarPedido());
await n.waitForTimeout(600);
verdade('sem a localização: a tela pede, junto do campo', /Toque em "Usar minha localização": para entrega, ela é obrigatória\./.test(
  limpo(await n.textContent('.pd-local-campo + .falta-msg').catch(() => ''))), limpo(await n.textContent('#pedidoCorpo')).slice(-300));
igual('e nada foi para o banco', (await um(`select count(*)::int n from public.pedidos where salao_id = $1`, [salao])).n, 0);
let recusa = '';
try{ await aba().chamar('fazer_pedido', { p_slug: SLUG, p_pedido: { nome:'Pulou a Tela', telefone: novoTel(), entrega:'entrega',
  pagamento:'pix', endereco:{ rua:'Rua X', numero:'1', bairro:'Centro' }, itens:[{ produto: xId, quantidade: 1 }] } }); }
catch(e){ recusa = e.message; }
verdade('quem pular a tela e for direto ao banco também é recusado', /pede a sua localização/.test(recusa), recusa);
if(SAIDA){ await n.locator('.pd-local-campo').scrollIntoViewIfNeeded(); await n.waitForTimeout(500);
  await n.screenshot({ path: path.join(SAIDA, 'loc-link-negou.png') }); }

secao('2b. Tocou em Entrega: a localização e o endereço já vêm');
const ctxC = await nav.newContext({ viewport:{ width:412, height:870 }, isMobile:true, hasTouch:true,
  geolocation:{ latitude:-23.548943, longitude:-46.638818, accuracy:12 }, permissions:['geolocation'] });
const c = await ctxC.newPage();
vigiar(c, 'link');
c.on('dialog', d => d.accept());
/* O mapa (Nominatim) simulado: a bancada não sai para a internet. */
let geoResp = null, geoStatus = 200;
const geoPedidos = [];
await ctxC.route(NOMINATIM + '*', rota => {
  geoPedidos.push(rota.request().url());
  return rota.fulfill({ status: geoStatus, contentType: 'application/json', headers: { 'access-control-allow-origin': '*' },
    body: JSON.stringify(geoResp || {}) });
});
const endereco = q => q.evaluate(() => ({ rua: document.getElementById('pdRua').value, numero: document.getElementById('pdNumero').value,
  complemento: document.getElementById('pdComplemento').value, bairro: (document.getElementById('pdBairro') || {}).value }));
const esperarMapa = q => q.waitForFunction(() => { const f = formDoPedido();
  return !!f.local && !f.localBuscando && !f.enderecoBuscando && (f.doMapa || f.sugestao); }, null, { timeout: 10000 }).catch(() => {});
geoResp = { address: { road:'Rua das Flores', house_number:'45', suburb:'Centro', city:'São Paulo', state:'São Paulo', country_code:'br' } };
await abrirPedido(c, null, { geo: NOMINATIM });
await esperarMapa(c);
igual('o endereço se preencheu: rua, número e o bairro da lista', await endereco(c),
  { rua:'Rua das Flores', numero:'45', complemento:'', bairro:'Centro' });
const u0 = new URL(geoPedidos[0] || 'http://x/');
igual('o mapa foi perguntado no ponto do celular, em português', [u0.searchParams.get('lat'), u0.searchParams.get('lon'),
  u0.searchParams.get('format'), u0.searchParams.get('accept-language')], ['-23.548943', '-46.638818', 'jsonv2', 'pt-BR']);
const loc = limpo(await c.textContent('#pdLocal'));
verdade('"Localização marcada", o "Conferir no mapa" e o aviso para conferir', /Localização marcada \(precisão de uns 12 m\)/.test(loc)
  && /Conferir no mapa/.test(loc) && /Endereço preenchido pelo mapa \(OpenStreetMap\)\. Confira a rua e o número\./.test(loc), loc);
igual('o "Conferir no mapa" abre o ponto', await c.getAttribute('#pdLocal a', 'href'), 'https://www.google.com/maps?q=-23.548943,-46.638818');
igual('com a taxa do bairro no total', limpo(await c.textContent('#btPrincipal')), 'Confirmar pedido · R$ 30,00');
if(SAIDA){ await c.locator('.pd-local-campo').scrollIntoViewIfNeeded(); await c.waitForTimeout(400);
  await c.screenshot({ path: path.join(SAIDA, 'loc-link-preenchido.png') }); }
await c.fill('#pdNome', 'Paula Ponto');
await c.fill('#pdTel', fmt(novoTel()));
await c.evaluate(() => escolherNoPedido('pagamento', 'pix'));
await c.waitForTimeout(200);
await c.evaluate(() => confirmarPedido());
await c.waitForFunction(() => tela === 'acompanhar', null, { timeout: 8000 }).catch(() => {});
const ped = await um(`select id, numero, bairro, endereco, taxa_a_combinar, localizacao from public.pedidos where salao_id = $1`, [salao]);
igual('o pedido entra com o endereço do mapa, no bairro da lista, com o ponto',
  ped && [ped.bairro, (ped.endereco || {}).rua, (ped.endereco || {}).numero, ped.taxa_a_combinar, ped.localizacao],
  ['Centro', 'Rua das Flores', '45', false, { lat:-23.548943, lng:-46.638818, precisao:12 }]);

secao('2c. O mapa sem o número, e o bairro escrito de outro jeito');
geoResp = { address: { road:'Avenida Brasil', suburb:'Jd. América', city:'São Paulo' } };
await abrirPedido(c, null, { geo: NOMINATIM });
await esperarMapa(c);
await c.waitForTimeout(150);
igual('"Jd. América" no mapa vira "Jardim América" da lista; o número fica em branco', await endereco(c),
  { rua:'Avenida Brasil', numero:'', complemento:'', bairro:'Jardim América' });
igual('e o cursor já vai para o número', await c.evaluate(() => document.activeElement && document.activeElement.id), 'pdNumero');

secao('2d. O bairro do mapa não está na lista: o cliente escolhe');
geoResp = { address: { road:'Praça da Sé', house_number:'10', suburb:'Sé', city:'São Paulo' } };
await abrirPedido(c, null, { geo: NOMINATIM });
await esperarMapa(c);
igual('a rua e o número vêm; o bairro fica para escolher', await endereco(c), { rua:'Praça da Sé', numero:'10', complemento:'', bairro:'' });
verdade('e a dica diz o que o mapa achou', /Pelo mapa, o seu bairro é Sé\. Escolha na lista ou "Meu bairro não está na lista"\./.test(
  limpo(await c.textContent('#pdBairro + .pista').catch(() => ''))),
  limpo(await c.textContent('#pedidoCorpo')).slice(0, 600));
igual('nunca vai sozinho para "fora da lista"', await c.evaluate(() => !!formDoPedido().foraDaLista), false);

secao('2e. O cliente que voltou, com outro endereço guardado');
geoResp = { address: { road:'Rua das Flores', house_number:'45', suburb:'Centro' } };
geoPedidos.length = 0;
await abrirPedido(c, null, { geo: NOMINATIM, eu: { nome:'Paula Ponto', tel:'', rua:'Rua Velha', numero:'9', complemento:'casa 2', bairro:'Centro' } });
await esperarMapa(c);
verdade('a Entrega já veio marcada, e o link pediu a localização ao abrir', geoPedidos.length === 1
  && await c.evaluate(() => formDoPedido().entrega === 'entrega' && !!formDoPedido().local));
igual('não apaga o que o cliente tinha escrito', await endereco(c), { rua:'Rua Velha', numero:'9', complemento:'casa 2', bairro:'Centro' });
const sug = limpo(await c.textContent('.pd-local-sug').catch(() => ''));
igual('sugere o endereço do mapa', sug, 'Pelo mapa: Rua das Flores, 45, Centro. Usar este endereço');
if(SAIDA){ await c.locator('.pd-local-campo').scrollIntoViewIfNeeded(); await c.waitForTimeout(400);
  await c.screenshot({ path: path.join(SAIDA, 'loc-link-sugestao.png') }); }
await c.click('.pd-local-sug button');
await c.waitForTimeout(200);
igual('"Usar este endereço": troca a rua e o número, e limpa o complemento', await endereco(c),
  { rua:'Rua das Flores', numero:'45', complemento:'', bairro:'Centro' });

secao('2f. O mapa fora do ar: a localização fica, o endereço o cliente escreve');
geoStatus = 503; geoResp = { erro: 'fora' };
await abrirPedido(c, null, { geo: NOMINATIM });
await c.waitForFunction(() => { const f = formDoPedido(); return !!f.local && !f.enderecoBuscando; }, null, { timeout: 10000 }).catch(() => {});
igual('nada preenchido, nada quebrado', [await endereco(c), /Localização marcada/.test(limpo(await c.textContent('#pdLocal')))],
  [{ rua:'', numero:'', complemento:'', bairro:'' }, true]);
geoStatus = 200;

secao('3. Retirada continua sem pedir nada');
await abrirPedido(c, null);
await c.evaluate(() => escolherNoPedido('entrega', 'retirada'));
await c.waitForTimeout(250);
igual('na retirada, o campo da localização não aparece', await c.$('.pd-local-campo') ? 'tem' : 'não tem', 'não tem');

/* ══════════════════════════════════════════════════════════════════════════
   3. O PAINEL E O ENTREGADOR
   ══════════════════════════════════════════════════════════════════════════ */
secao('4. O painel: "Ver no mapa" em todo pedido com a localização');
await p.evaluate(() => { irPara('pedidos'); });
await p.evaluate(() => carregarPedidos());
await p.waitForFunction(id => !!document.querySelector(`#psLista .ps-card[data-pedido="${id}"]`), ped.id, { timeout: 10000 }).catch(() => {});
const cardS = p.locator(`#psLista .ps-card[data-pedido="${ped.id}"]`);
igual('Simples: o cartão tem o "Ver no mapa" no ponto', await cardS.locator('.ps-mapa').getAttribute('href').catch(() => ''),
  'https://www.google.com/maps?q=-23.548943,-46.638818');
verdade('e não fala em taxa a combinar (o bairro está na lista)', !/Taxa a combinar/.test(limpo(await cardS.textContent())));
if(SAIDA) await cardS.screenshot({ path: path.join(SAIDA, 'loc-cartao.png') });
await cardS.locator('.ps-detalhes').click();
await p.waitForTimeout(300);
verdade('Detalhes: "Ver no mapa" junto do endereço', await p.locator('#modalCorpo a', { hasText: 'Ver no mapa' }).count() === 1);
await p.evaluate(() => fecharModal());

secao('5. O link do entregador vai direto ao ponto');
await A.chamar('mudar_status_pedido', { p_pedido: ped.id, p_status: 'em_preparo' });
await A.chamar('definir_entregador', { p_pedido: ped.id, p_nome: 'Beto' });
await A.chamar('mudar_status_pedido', { p_pedido: ped.id, p_status: 'saiu' });
const lk = await A.chamar('link_do_entregador', { p_salao: salao, p_nome: 'Beto' });
const e = await (await nav.newContext({ viewport:{ width:390, height:844 }, isMobile:true, hasTouch:true })).newPage();
vigiar(e, 'entregador');
await e.addInitScript(b => { window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' }; }, BASE);
await e.goto(BASE + '/entregador.html?t=' + lk.token);
await e.waitForSelector('.ent-cartao', { timeout: 10000 }).catch(() => {});
const links = await e.$$eval('.ent-cartao .ent-botoes a', as => as.map(a => [a.textContent.trim(), a.getAttribute('href')]));
igual('Google Maps e Waze abrem no ponto que o cliente mandou', links.slice(0, 2), [
  ['Google Maps', 'https://www.google.com/maps/search/?api=1&query=-23.548943,-46.638818'],
  ['Waze', 'https://waze.com/ul?ll=-23.548943,-46.638818&navigate=yes']]);
verdade('e o entregador fica sabendo', /O cliente mandou a localização: o mapa abre no ponto exato\./.test(limpo(await e.textContent('.ent-cartao'))));
if(SAIDA) await e.screenshot({ path: path.join(SAIDA, 'loc-entregador.png'), fullPage: true });

/* ══════════════════════════════════════════════════════════════════════════
   4. PEDIR E SÓ FORA DA LISTA
   ══════════════════════════════════════════════════════════════════════════ */
secao('6. "Pedir em toda entrega": o cliente pode pular');
await abrirNegocio();
await p.click('#reguaLocalizacao button:has-text("Pedir em toda entrega")');
await p.evaluate(() => salvarCadastroSalao());
await p.waitForTimeout(1500);
igual('no banco: pedir', (await cfgDoBanco()).localizacao, 'pedir');
const ctxC2 = await nav.newContext({ viewport:{ width:360, height:780 }, isMobile:true, hasTouch:true });
const c2 = await ctxC2.newPage();
vigiar(c2, 'link 2');
await abrirPedido(c2, 'Centro');
igual('o campo diz "(opcional)"', limpo(await c2.textContent('.pd-local-campo label').catch(() => '')), 'Sua localização (opcional)');
await c2.waitForFunction(() => !formDoPedido().localBuscando, null, { timeout: 20000 }).catch(() => {});
verdade('o celular não deixou, e como é opcional a tela não reclama: só a dica de tocar',
  /^Usar minha localização Toque e o endereço já se preenche\. Se preferir, escreva abaixo\.$/.test(limpo(await c2.textContent('#pdLocal'))),
  limpo(await c2.textContent('#pdLocal')));
igual('celular estreito: nada sai da tela', await c2.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0);
await c2.fill('#pdRua', 'Rua das Flores');
await c2.fill('#pdNumero', '50').catch(() => {});
await c2.fill('#pdNome', 'Quim Pulou');
await c2.fill('#pdTel', fmt(novoTel()));
await c2.evaluate(() => escolherNoPedido('pagamento', 'dinheiro'));
await c2.waitForTimeout(200);
await c2.evaluate(() => confirmarPedido());
await c2.waitForFunction(() => tela === 'acompanhar', null, { timeout: 8000 }).catch(() => {});
const quim = await um(`select localizacao from public.pedidos where salao_id = $1 and nome = 'Quim Pulou'`, [salao]);
igual('pulou: o pedido entra, sem localização', quim ? quim.localizacao : 'não entrou', null);

secao('7. "Só bairro fora da lista": como era antes');
await abrirNegocio();
await p.click('#reguaLocalizacao button:has-text("Só bairro fora da lista")');
await p.evaluate(() => salvarCadastroSalao());
await p.waitForTimeout(1500);
igual('no banco: fora', (await cfgDoBanco()).localizacao, 'fora');
await abrirPedido(c2, 'Centro');
igual('bairro da lista: o campo da localização não aparece', await c2.$('.pd-local-campo') ? 'tem' : 'não tem', 'não tem');
await c2.selectOption('#pdBairro', '__fora__');
await c2.waitForTimeout(300);
verdade('bairro fora da lista: o botão aparece dentro da caixa da taxa a combinar',
  await c2.$('.pd-fora #pdLocalBt') !== null && await c2.$('.pd-local-campo') === null);

secao('8. Meu negócio no celular');
await p.setViewportSize({ width:360, height:780 });
await abrirNegocio();
await p.locator('#blocoLocalizacao').scrollIntoViewIfNeeded();
const cabe = await p.evaluate(() => {
  const larg = document.documentElement.clientWidth;
  return { rola: document.documentElement.scrollWidth > larg + 1,
    fora: [...document.querySelectorAll('#reguaLocalizacao button')].filter(b => b.getBoundingClientRect().right > larg + 1).length,
    alto: [...document.querySelectorAll('#reguaLocalizacao button')].every(b => b.getBoundingClientRect().height >= 40) };
});
igual('a régua cabe, com botões fáceis de tocar', cabe, { rola:false, fora:0, alto:true });
if(SAIDA) await p.locator('#blocoLocalizacao').screenshot({ path: path.join(SAIDA, 'loc-meu-negocio-celular.png') });

secao('9. Nenhum erro no console');
igual('sem erros', erros, []);

await nav.close();
await banco.end();
console.log(`\n${passou} certos, ${falhou} errados`);
process.exit(falhou ? 1 : 0);
