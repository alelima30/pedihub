/* ===========================================================================
   PediHub — Bairro fora da lista: a taxa de entrega a combinar (97)

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     PLAYWRIGHT=/caminho/node_modules/playwright node tests/taxa-a-combinar-tela.test.mjs

   "Se o cliente precisar pedir um lanche e não tem o bairro dele cadastrado,
   que é longe, como é que eu faço?" O que se cobra, de ponta a ponta:

     1. no link, com a lista de bairros, a última opção é "Meu bairro não
        está na lista": o cliente escreve o bairro, pode mandar a localização
        do celular, e o total aparece como "+ taxa";
     2. o pedido entra no banco com a taxa a combinar e a localização;
     3. o cliente vê "Taxa de entrega a combinar" no acompanhamento;
     4. no painel (Simples, Quadro e a Lista de sempre) o Aceitar pergunta a
        taxa antes; Cancelar e Esc deixam o pedido como estava; com a taxa,
        o banco refaz o total e aceita;
     5. o cliente vê a taxa combinada e o total novo;
     6. a impressão diz "a combinar"; a outra casa não mexe no pedido;
     7. a casa pode desligar em "Entrega e pagamento", e aí o link não oferece;
     8. celular sem nada saindo da tela, e nenhum erro no console.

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

const banco = new pg.Client({ host: process.env.PGHOST || '/tmp',
  port: Number(process.env.PGPORT || 5444), user: process.env.PGUSER || 'postgres',
  database: process.env.PGBANCO || 'app' });
await banco.connect();
const um = async (sql, args) => (await banco.query(sql, args)).rows[0];

const m = Date.now().toString(36) + Math.floor(Math.random() * 1000);
let tel = 930000000 + (Date.now() % 30000000);
async function casa(nome){
  const d = aba();
  await d.criarConta({ email:`tc-${tel}-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dona ' + nome,
    telefone:'+5511' + (tel++) });
  const cr = await d.chamar('criar_salao', { p_nome_salao: nome, p_tipo:'restaurante',
    p_telefone:'(11) 98111-3252', p_documento:null, p_origem:null });
  d.salao = cr[0].salao_id; d.slug = cr[0].slug;
  return d;
}
const fmt = t => `(${t.slice(0, 2)}) ${t.slice(2, 7)}-${t.slice(7)}`;
const novoTel = () => '119' + String(Math.floor(10000000 + Math.random() * 89999999));

secao('0. Uma lanchonete que entrega no Centro e no Jardim');
const A = await casa('Lanche Longe ' + m);
const B = await casa('Outra Casa ' + m);
const xId = (await A.inserir('produtos', { salaoId: A.salao, nome:'X-Burger', preco:25, custo:0, estoque:0,
  ativo:true, vendaOnline:true, categoria:'Lanches' })).id;
// 'fora': a localização só no bairro fora da lista (a de toda entrega tem o localizacao-tela).
await A.atualizar('saloes', A.salao, { cfg:{ pedidos:{ tempo:'40 min', localizacao:'fora',
  taxas:[{ bairro:'Centro', taxa:5 }, { bairro:'Jardim', taxa:8 }] } } });
const casaCfg = await aba().chamar('pedidos_da_casa', { p_slug: A.slug });
igual('quem nunca mexeu nisto já aceita bairro fora da lista', casaCfg && casaCfg.foraDaLista, true);

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
const vigiar = (pg_, nome) => {
  pg_.on('pageerror', e => erros.push(nome + ': ' + e.message));
  pg_.on('console', msg => { if(msg.type() === 'error' && !/Failed to load resource|favicon|ERR_|net::/i.test(msg.text()))
    erros.push(nome + ' console: ' + msg.text()); });
};

/* ══════════════════════════════════════════════════════════════════════════
   1. O LINK DO CLIENTE
   ══════════════════════════════════════════════════════════════════════════ */
secao('1. No link: "Meu bairro não está na lista"');
const ctxC = await nav.newContext({ viewport:{ width:412, height:870 }, isMobile:true, hasTouch:true,
  geolocation:{ latitude:-23.561414, longitude:-46.655881, accuracy:25 }, permissions:['geolocation'] });
const c = await ctxC.newPage();
vigiar(c, 'link');
c.on('dialog', d => d.accept());
const abrirPedido = async () => {
  await c.goto(BASE + '/cardapio.html?salao=' + A.slug);
  await c.waitForFunction(() => typeof mudarNoCarrinho === 'function' && typeof pedidosCasa !== 'undefined' && pedidosCasa,
    null, { timeout: 15000 });
  await c.evaluate(id => { mudarNoCarrinho(id, 1); irPara('pedido'); }, xId);
  await c.waitForTimeout(400);
  await c.evaluate(() => { escolherNoPedido('entrega', 'entrega'); });
  await c.waitForTimeout(300);
};
await abrirPedido();
const opcoes = (await c.$$eval('#pdBairro option', os => os.map(o => o.textContent))).map(limpo);
igual('a lista de bairros, e por último "Meu bairro não está na lista"', opcoes,
  ['Escolha o bairro', 'Centro, R$ 5,00', 'Jardim, R$ 8,00', 'Meu bairro não está na lista']);
verdade('a dica embaixo explica onde achar', /Não achou o seu\? Escolha "Meu bairro não está na lista"/.test(
  limpo(await c.textContent('#pdBairro + .pista'))));
await c.selectOption('#pdBairro', '__fora__');
await c.waitForTimeout(300);
verdade('aparece o campo "Qual é o seu bairro?"', await c.isVisible('#pdBairroFora'));
igual('e o cursor já vai para ele', await c.evaluate(() => document.activeElement && document.activeElement.id), 'pdBairroFora');
const caixa = limpo(await c.textContent('.pd-fora'));
verdade('a caixa explica: taxa a combinar, a casa diz o valor antes de aceitar',
  /Taxa de entrega a combinar\./.test(caixa) && /diz a taxa e só depois aceita o pedido/.test(caixa), caixa);
verdade('com o botão "Usar minha localização"', await c.isVisible('.pd-local-bt'));
const resumo = limpo(await c.textContent('#pedidoCorpo'));
verdade('na conta, a taxa aparece "a combinar" e o total "+ taxa"', /Taxa de entrega\s*a combinar/.test(resumo)
  && /Total\s*R\$ 25,00 \+ taxa/.test(resumo), resumo.slice(0, 400));
verdade('nenhum travessão nos textos novos', !/—/.test(caixa + opcoes.join(' ')));

secao('2. A localização do celular');
await c.click('.pd-local-bt');
await c.waitForSelector('.pd-local-ok', { timeout: 5000 }).catch(() => {});
const loc = limpo(await c.textContent('#pdLocal').catch(() => ''));
verdade('"Localização marcada", com a precisão', /Localização marcada \(precisão de uns 25 m\)/.test(loc), loc);
const href = await c.getAttribute('#pdLocal a', 'href').catch(() => '');
igual('o "Ver no mapa" abre o ponto certo', href, 'https://www.google.com/maps?q=-23.561414,-46.655881');
if(SAIDA){ await c.locator('#pdBairro').scrollIntoViewIfNeeded(); await c.waitForTimeout(600);
  await c.screenshot({ path: path.join(SAIDA, 'tc-cliente-form.png') }); }

secao('3. O pedido entra com a taxa a combinar');
const telCli = novoTel();
await c.fill('#pdRua', 'Estrada do Sítio');
await c.fill('#pdNumero', '900').catch(() => {});
await c.fill('#pdNome', 'Davi do Sítio');
await c.fill('#pdTel', fmt(telCli));
await c.evaluate(() => escolherNoPedido('pagamento', 'pix'));
await c.waitForTimeout(200);
// Sem escrever o bairro: a tela pede, e o pedido não vai.
await c.evaluate(() => confirmarPedido());
await c.waitForTimeout(600);
verdade('sem o bairro escrito, a tela pede', /preencha a rua, o número e o bairro/i.test(limpo(await c.textContent('#pedidoCorpo'))));
igual('nada foi para o banco', (await um(`select count(*)::int n from public.pedidos where salao_id = $1`, [A.salao])).n, 0);
await c.fill('#pdBairroFora', 'Vila Distante');
verdade('a localização continua marcada depois de escrever', /Localização marcada/.test(limpo(await c.textContent('#pdLocal'))));
await c.evaluate(() => confirmarPedido());
await c.waitForFunction(() => tela === 'acompanhar', null, { timeout: 8000 }).catch(() => {});
const ped = await um(`select id, numero, bairro, taxa_entrega::text taxa, total::text total, taxa_a_combinar, taxa_combinada_em,
  localizacao from public.pedidos where salao_id = $1`, [A.salao]);
verdade('o pedido entrou', !!ped);
igual('no banco: bairro escrito, taxa 0 por enquanto, total dos itens, a combinar',
  ped && [ped.bairro, ped.taxa, ped.total, ped.taxa_a_combinar, ped.taxa_combinada_em], ['Vila Distante', '0.00', '25.00', true, null]);
igual('e a localização que o celular mandou', ped && ped.localizacao, { lat:-23.561414, lng:-46.655881, precisao:25 });

secao('4. O cliente acompanha: taxa a combinar');
await c.waitForSelector('.pd-etapas', { timeout: 8000 }).catch(() => {});
const acompTxt = limpo(await c.textContent('#acompanharCorpo'));
verdade('o recado: o bairro não está na lista e a taxa aparece aqui', /Taxa de entrega a combinar\. O seu bairro não está na lista de entrega\./.test(acompTxt)
  && /vai dizer a taxa, e ela aparece aqui antes de o pedido ir para a cozinha/.test(acompTxt), acompTxt.slice(0, 400));
verdade('a conta: "Taxa de entrega a combinar" e "R$ 25,00 + taxa"', /Taxa de entrega\s*a combinar/.test(acompTxt)
  && /Total\s*R\$ 25,00 \+ taxa/.test(acompTxt));
if(SAIDA){ await c.waitForTimeout(1200); await c.screenshot({ path: path.join(SAIDA, 'tc-cliente-acompanha.png'), fullPage: true }); }

/* ══════════════════════════════════════════════════════════════════════════
   2. O PAINEL
   ══════════════════════════════════════════════════════════════════════════ */
secao('5. No painel (Simples): o selo e o mapa');
const ctxP = await nav.newContext({ viewport:{ width:1440, height:900 } });
const p = await ctxP.newPage();
vigiar(p, 'painel');
const alertas = [];
p.on('dialog', d => { alertas.push(limpo(d.message())); d.accept(); });
await p.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(location.pathname.endsWith('app.html')){
    localStorage.setItem('pedihub.sessao', JSON.stringify(s));
    localStorage.setItem('pedihub.pedidos.modo', 'simples');
  }
}, [BASE, A.sessao()]);
await p.goto(BASE + '/app.html');
await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.saloes), null, { timeout: 20000 });
await p.waitForFunction(() => telaAtual === 'pedidos3' && document.querySelectorAll('#psLista .ps-card').length === 1,
  null, { timeout: 15000 }).catch(() => {});
let impresso = null;
await p.exposeFunction('guardarImpressao', l => { impresso = l.map(limpo); });
await p.evaluate(() => { window.mandarParaImpressora = (t, l) => window.guardarImpressao(l); });
const cardS = p.locator(`#psLista .ps-card[data-pedido="${ped.id}"]`);
const tCard = limpo(await cardS.textContent().catch(() => ''));
verdade('o cartão diz "Taxa a combinar" e o total "R$ 25,00 + taxa"', /Taxa a combinar/.test(tCard) && /R\$ 25,00 \+ taxa/.test(tCard), tCard);
verdade('e explica: ao aceitar, você diz a taxa', /Bairro fora da lista: ao aceitar, você diz a taxa de entrega\./.test(tCard));
igual('o "Ver no mapa" do cartão abre onde o cliente está', await cardS.locator('.ps-mapa').getAttribute('href').catch(() => ''),
  'https://www.google.com/maps?q=-23.561414,-46.655881');
await p.evaluate(id => imprimirPedido(id), ped.id);
await p.waitForTimeout(200);
verdade('a impressão diz "TAXA DE ENTREGA: A COMBINAR" e "+ taxa" no total', Array.isArray(impresso)
  && impresso.includes('TAXA DE ENTREGA: A COMBINAR') && impresso.includes('TOTAL: R$ 25,00 + taxa'), JSON.stringify(impresso));

secao('6. Aceitar pergunta a taxa antes');
const status = async id => (await um(`select status from public.pedidos where id = $1`, [id])).status;
const janela = async () => p.evaluate(() => document.getElementById('fundo').classList.contains('on')
  ? document.getElementById('modalTitulo').textContent : null);
await cardS.locator('.ps-passo', { hasText: 'Aceitar' }).click();
await p.waitForSelector('#ptValor', { timeout: 5000 }).catch(() => {});
igual('abre "Taxa de entrega do pedido #N"', await janela(), 'Taxa de entrega do pedido #' + ped.numero);
const corpoJ = limpo(await p.textContent('#modalCorpo'));
verdade('com o bairro, o endereço, o mapa e o WhatsApp do cliente', /O bairro Vila Distante não está na sua lista de entrega/.test(corpoJ)
  && /Estrada do Sítio, 900/.test(corpoJ) && /Ver no mapa onde o cliente está \(com precisão de 25 m\)/.test(corpoJ)
  && /Falar com o cliente no WhatsApp/.test(corpoJ), corpoJ);
igual('e os valores da sua lista para tocar', (await p.$$eval('#modalCorpo .tempo-atalhos button', bs => bs.map(b => b.textContent))).map(limpo),
  ['R$ 5,00', 'R$ 8,00']);
igual('botões: Cancelar e Salvar e aceitar', (await p.$$eval('#modalPe button', bs => bs.map(b => b.textContent.trim()))),
  ['Cancelar', 'Salvar e aceitar']);
await p.click('#modalPe button:has-text("Cancelar")');
await p.waitForTimeout(400);
igual('Cancelar: fecha, e o pedido continua novo no banco', [await janela(), await status(ped.id)], [null, 'recebido']);
await cardS.locator('.ps-passo', { hasText: 'Aceitar' }).click();
await p.waitForSelector('#ptValor', { timeout: 5000 }).catch(() => {});
igual('o botão responde de novo (nada ficou preso)', await janela(), 'Taxa de entrega do pedido #' + ped.numero);
await p.keyboard.press('Escape');
await p.waitForTimeout(400);
igual('Esc: fecha, e o pedido continua novo', [await janela(), await status(ped.id)], [null, 'recebido']);
await cardS.locator('.ps-passo', { hasText: 'Aceitar' }).click();
await p.waitForSelector('#ptValor', { timeout: 5000 }).catch(() => {});
await p.click('#modalPe button:has-text("Salvar e aceitar")');
await p.waitForTimeout(300);
igual('sem o valor: avisa e não fecha', [limpo(await p.textContent('#ptAviso')), await janela()],
  ['Digite a taxa de entrega, de 0 a 999 reais (0 = grátis).', 'Taxa de entrega do pedido #' + ped.numero]);
await p.click('#modalCorpo .tempo-atalhos button:has-text("R$ 8,00")');
igual('tocou em R$ 8,00: o campo recebe 8', await p.inputValue('#ptValor'), '8');
await p.fill('#ptValor', '12');
if(SAIDA) await p.screenshot({ path: path.join(SAIDA, 'tc-painel-pergunta.png') });
await p.click('#modalPe button:has-text("Salvar e aceitar")');
await p.waitForFunction(() => !document.getElementById('fundo').classList.contains('on') && pedidoMexendo === null,
  null, { timeout: 8000 }).catch(() => {});
await p.waitForTimeout(500);
const depois = await um(`select status, taxa_entrega::text taxa, total::text total, taxa_combinada_em is not null combinada
  from public.pedidos where id = $1`, [ped.id]);
igual('no banco: taxa 12, total 37, combinada, e aceito', depois, { status:'em_preparo', taxa:'12.00', total:'37.00', combinada:true });
const tCard2 = limpo(await cardS.textContent().catch(() => ''));
verdade('o cartão: Em preparo, R$ 37,00, sem o selo', /Em preparo/.test(tCard2) && /R\$ 37,00/.test(tCard2)
  && !/Taxa a combinar|\+ taxa/.test(tCard2), tCard2);

secao('7. O cliente vê a taxa combinada');
await c.evaluate(() => lerPedidoAcompanhado());
await c.waitForTimeout(1200);
const acomp2 = limpo(await c.textContent('#acompanharCorpo'));
verdade('"Taxa de entrega combinada com" a casa, R$ 12,00, total R$ 37,00', /Taxa de entrega combinada com [^R]*R\$ 12,00/.test(acomp2)
  && /Total\s*R\$ 37,00/.test(acomp2) && !/\+ taxa/.test(acomp2), acomp2.slice(0, 500));
verdade('o recado "a combinar" sumiu', !/Taxa de entrega a combinar/.test(acomp2));
if(SAIDA) await c.screenshot({ path: path.join(SAIDA, 'tc-cliente-combinada.png'), fullPage: true });

secao('8. A outra casa não mexe; e depois de aceito, a taxa não muda por aqui');
let recusa = '';
try{ await B.chamar('definir_taxa_pedido', { p_pedido: ped.id, p_taxa: 1 }); }catch(e){ recusa = e.message; }
verdade('a outra casa: sem permissão', /Sem permissão/.test(recusa), recusa);
recusa = '';
try{ await A.chamar('definir_taxa_pedido', { p_pedido: ped.id, p_taxa: 1 }); }catch(e){ recusa = e.message; }
verdade('já aceito: "A taxa é combinada antes de aceitar o pedido."', /combinada antes de aceitar/.test(recusa), recusa);

/* ══════════════════════════════════════════════════════════════════════════
   3. QUADRO E LISTA: o mesmo Aceitar
   ══════════════════════════════════════════════════════════════════════════ */
const cli = aba();
const pedirFora = async (nome, bairro, extra) => (await cli.chamar('fazer_pedido', { p_slug: A.slug, p_pedido: Object.assign({
  nome, telefone: novoTel(), entrega:'entrega', pagamento:'dinheiro', foraDaLista: true,
  endereco:{ rua:'Rua Longe', numero:'1', bairro }, itens:[{ produto: xId, quantidade: 2 }] }, extra || {}) }));
const r2 = await pedirFora('Eva Quadro', 'Morro Alto', { troco: 55 });
const r3 = await pedirFora('Fábio Lista', 'Serra Azul');
igual('o banco devolve que a taxa está a combinar', r2.taxaACombinar, true);
const p2 = await um(`select id, numero from public.pedidos where token = $1`, [r2.token]);
const p3 = await um(`select id, numero from public.pedidos where token = $1`, [r3.token]);

secao('9. Quadro: o chip e os detalhes');
await p.evaluate(() => trocarModoPedidos('quadro'));
await p.evaluate(() => carregarPedidos());
await p.waitForFunction(id => !!document.querySelector(`#tela-pedidos2 .p2-card[data-pedido="${id}"]`), p2.id, { timeout: 8000 }).catch(() => {});
const cardQ = p.locator(`#tela-pedidos2 .p2-card[data-pedido="${p2.id}"]`);
const tQ = limpo(await cardQ.textContent().catch(() => ''));
verdade('o cartão do Quadro: chip "taxa a combinar" e "R$ 50,00 + taxa"', /taxa a combinar/.test(tQ) && /R\$ 50,00 \+ taxa/.test(tQ), tQ);
await cardQ.locator('.p2-ver').click();
await p.waitForTimeout(300);
const det = limpo(await p.textContent('#modalCorpo'));
verdade('os detalhes explicam e a conta diz "a combinar"', /Bairro fora da lista de entrega: a taxa está a combinar/.test(det)
  && /Taxa de entrega a combinar/.test(det) && /Total R\$ 50,00 \+ taxa/.test(det), det.slice(0, 600));
verdade('sem localização, os detalhes não inventam mapa', !/Ver no mapa/.test(det));
await p.click('#modalPe button:has-text("Aceitar")');
await p.waitForSelector('#ptValor', { timeout: 5000 }).catch(() => {});
const corpoQ = limpo(await p.textContent('#modalCorpo'));
verdade('Aceitar nos detalhes também pergunta a taxa (e diz que o cliente não mandou a localização)',
  /O cliente não mandou a localização\./.test(corpoQ), corpoQ);
await p.fill('#ptValor', '7.5');
alertas.length = 0;
await p.click('#modalPe button:has-text("Salvar e aceitar")');
await p.waitForFunction(() => !document.getElementById('fundo').classList.contains('on') && pedidoMexendo === null,
  null, { timeout: 8000 }).catch(() => {});
await p.waitForTimeout(500);
const d2 = await um(`select status, taxa_entrega::text taxa, total::text total from public.pedidos where id = $1`, [p2.id]);
igual('centavos valem: taxa 7,50, total 57,50, aceito', d2, { status:'em_preparo', taxa:'7.50', total:'57.50' });
verdade('o troco que o cliente pediu (R$ 55,00) ficou menor: o painel avisa', alertas.some(a => /troco que o cliente pediu \(R\$ 55,00\) ficou menor que o total novo \(R\$ 57,50\)/.test(a)),
  alertas.join(' | '));

secao('10. A Lista de sempre: o mesmo Aceitar, sem mudar a tela');
await p.evaluate(() => trocarModoPedidos('lista'));
await p.evaluate(() => carregarPedidos());
await p.waitForFunction(id => !!document.querySelector(`#listaPedidos [data-pedido="${id}"], #listaPedidos .pedido-cartao`), p3.id,
  { timeout: 8000 }).catch(() => {});
const aceitarLista = await p.evaluateHandle(id => [...document.querySelectorAll('#listaPedidos .pedido-cartao button')]
  .find(b => b.textContent.trim() === 'Aceitar' && (b.getAttribute('onclick') || '').includes(id)), p3.id);
verdade('o cartão da Lista tem o Aceitar de sempre', !!(await aceitarLista.evaluate(b => !!b)));
await aceitarLista.evaluate(b => b.click());
await p.waitForSelector('#ptValor', { timeout: 5000 }).catch(() => {});
igual('na Lista, o Aceitar também pergunta a taxa', await janela(), 'Taxa de entrega do pedido #' + p3.numero);
await p.fill('#ptValor', '0');
await p.click('#modalPe button:has-text("Salvar e aceitar")');
await p.waitForFunction(() => !document.getElementById('fundo').classList.contains('on') && pedidoMexendo === null,
  null, { timeout: 8000 }).catch(() => {});
await p.waitForTimeout(500);
const d3 = await um(`select status, taxa_entrega::text taxa, total::text total from public.pedidos where id = $1`, [p3.id]);
igual('0 = grátis: total só dos itens, aceito', d3, { status:'em_preparo', taxa:'0.00', total:'50.00' });

/* ══════════════════════════════════════════════════════════════════════════
   4. A CASA DESLIGA
   ══════════════════════════════════════════════════════════════════════════ */
secao('11. "Entrega e pagamento": a casa pode desligar');
await p.evaluate(() => abrirConfigPedidos());
await p.waitForSelector('#pcForaDaLista', { timeout: 5000 }).catch(() => {});
const rotulo = limpo(await p.textContent('label:has(#pcForaDaLista)').catch(() => ''));
igual('a caixa, ligada por padrão', [await p.isChecked('#pcForaDaLista').catch(() => null), rotulo],
  [true, 'Cliente de bairro fora da lista pode pedir, com a taxa a combinar. Você diz a taxa antes de aceitar.']);
await p.uncheck('#pcForaDaLista');
await p.evaluate(() => salvarConfigPedidos());
await p.waitForTimeout(1500);
const cfgB = await um(`select cfg->'pedidos'->>'foraDaLista' f, jsonb_array_length(cfg->'pedidos'->'taxas') n from public.saloes where id = $1`, [A.salao]);
igual('no banco: desligado, e os bairros continuam lá', cfgB, { f:'false', n:2 });
await abrirPedido();
const opcoes2 = (await c.$$eval('#pdBairro option', os => os.map(o => o.textContent))).map(limpo);
igual('no link, só os bairros da lista', opcoes2, ['Escolha o bairro', 'Centro, R$ 5,00', 'Jardim, R$ 8,00']);
verdade('e a dica volta a ser "Entregamos nestes bairros."', limpo(await c.textContent('#pdBairro + .pista')) === 'Entregamos nestes bairros.');
recusa = '';
try{ await pedirFora('Gil Teimoso', 'Lá Longe'); }catch(e){ recusa = e.message; }
verdade('e o banco também recusa, mesmo pedindo direto', /não entrega no bairro Lá Longe/.test(recusa), recusa);
await p.evaluate(() => abrirConfigPedidos());
await p.waitForSelector('#pcForaDaLista', { timeout: 5000 }).catch(() => {});
igual('reabriu a janela: a caixa desligada', await p.isChecked('#pcForaDaLista'), false);
await p.check('#pcForaDaLista');
await p.evaluate(() => salvarConfigPedidos());
await p.waitForTimeout(1500);
igual('ligou de novo: volta a valer', (await um(`select cfg->'pedidos'->>'foraDaLista' f from public.saloes where id = $1`, [A.salao])).f, 'true');

/* ══════════════════════════════════════════════════════════════════════════
   5. CELULAR
   ══════════════════════════════════════════════════════════════════════════ */
secao('12. No celular, nada sai da tela');
const r4 = await pedirFora('Hana Celular', 'Bairro Novo com Nome Bem Comprido da Silva', {
  local:{ lat:-23.6, lng:-46.7, precisao:1800 } });
const p4 = await um(`select id, numero from public.pedidos where token = $1`, [r4.token]);
const ctxM = await nav.newContext({ viewport:{ width:360, height:780 }, isMobile:true, hasTouch:true });
const pm = await ctxM.newPage();
vigiar(pm, 'celular');
pm.on('dialog', d => d.accept());
await pm.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(location.pathname.endsWith('app.html')){
    localStorage.setItem('pedihub.sessao', JSON.stringify(s));
    localStorage.setItem('pedihub.pedidos.modo', 'simples');
  }
}, [BASE, A.sessao()]);
await pm.goto(BASE + '/app.html');
await pm.waitForFunction(id => !!document.querySelector(`#psLista .ps-card[data-pedido="${id}"]`), p4.id, { timeout: 20000 }).catch(() => {});
const larga = async pg_ => pg_.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
igual('Simples no celular: sem rolagem para o lado', await larga(pm), 0);
if(SAIDA) await pm.screenshot({ path: path.join(SAIDA, 'tc-celular-cartao.png'), fullPage: true });
await pm.locator(`#psLista .ps-card[data-pedido="${p4.id}"] .ps-passo`).click();
await pm.waitForSelector('#ptValor', { timeout: 5000 }).catch(() => {});
const corpoM = limpo(await pm.textContent('#modalCorpo'));
verdade('precisão grande vira km', /com precisão de 1,8 km/.test(corpoM), corpoM);
const sai = await pm.evaluate(() => { const c_ = document.getElementById('modalCorpo');
  return c_.scrollWidth - c_.clientWidth; });
igual('a janela da taxa cabe no celular', [await larga(pm), sai <= 1], [0, true]);
if(SAIDA) await pm.screenshot({ path: path.join(SAIDA, 'tc-celular-pergunta.png') });
await pm.keyboard.press('Escape');
await c.setViewportSize({ width:360, height:780 });
await c.evaluate(() => { formDoPedido().foraDaLista = false; });
await c.selectOption('#pdBairro', 'Centro').catch(() => {});
igual('o link no celular: sem rolagem para o lado', await larga(c), 0);

secao('13. Nenhum erro no console');
igual('sem erros', erros, []);

await nav.close();
await banco.end();
console.log(`\n${passou} certos, ${falhou} errados`);
process.exit(falhou ? 1 : 0);
