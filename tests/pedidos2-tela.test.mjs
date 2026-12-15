/* ===========================================================================
   PediHub — Pedidos 2: a tela em quadro, ao lado da tela Pedidos original

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     PLAYWRIGHT=/caminho/node_modules/playwright node tests/pedidos2-tela.test.mjs

   "Criar uma segunda tela de pedidos sem mexer na original." O que se cobra:

     1. o menu: liberada para todos os restaurantes, um item "Pedidos" só e
        a chave Lista | Quadro no alto das duas telas, guardada no aparelho
        (começa na Lista; escolheu o Quadro e recarregou, abre no Quadro);
     2. os mesmos pedidos do banco, nas três colunas, com os números do dia;
     3. cada botão faz o que o da tela original faz (aceitar, saiu, entregue,
        pronto, retirado, cancelar com motivo, item pronto, imprimir) e o
        banco confirma; e o que muda numa tela aparece na outra;
     4. os controles (som, imprimir sozinho, cores, tela acesa, recebendo,
        tempo de entrega) são os mesmos guardados para a tela original;
     5. pedido novo: destaque, som, selo e impressão automática;
     6. um restaurante não vê o pedido do outro;
     7. computador, notebook, tablet e celular sem nada saindo da tela;
     8. a tela original continua igual, e nenhum erro no console.

   Com SAIDA=/pasta, guarda as fotos de cada tamanho.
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

const m = Date.now().toString(36) + Math.floor(Math.random() * 1000);
let tel = 960000000 + (Date.now() % 30000000);
async function casa(nome){
  const d = aba();
  await d.criarConta({ email:`p2-${tel}-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dona ' + nome,
    telefone:'+5511' + (tel++) });
  const cr = await d.chamar('criar_salao', { p_nome_salao: nome, p_tipo:'restaurante',
    p_telefone:'(11) 98111-3252', p_documento:null, p_origem:null });
  d.salao = cr[0].salao_id; d.slug = cr[0].slug;
  return d;
}

/* ══════════════════════════════════════════════════════════════════════════
   O CENÁRIO: duas casas, pedidos de verdade pelo link
   ══════════════════════════════════════════════════════════════════════════ */
secao('0. Duas lanchonetes, com pedidos feitos pelo link');
const A = await casa('Lanche do Quadro ' + m);
const B = await casa('Outra Casa ' + m);
const ids = [];
for(const [n, p, cat] of [['X-Burger', 25, 'Lanches'], ['X-Salada', 28, 'Lanches'], ['Batata frita', 15, 'Porções'],
                          ['Coca-Cola lata', 6, 'Bebidas']]){
  ids.push((await A.inserir('produtos', { salaoId: A.salao, nome:n, preco:p, custo:0, estoque:0,
    ativo:true, vendaOnline:true, categoria:cat })).id);
}
const idB = (await B.inserir('produtos', { salaoId: B.salao, nome:'Pastel', preco:9, custo:0, estoque:0,
  ativo:true, vendaOnline:true, categoria:'Pastéis' })).id;
await A.atualizar('saloes', A.salao, { cfg:{ pedidos:{ tempo:'40 min', taxas:[{ bairro:'Centro', taxa:5 }] } } });

const cli = aba();
const fazer = (d, o) => cli.chamar('fazer_pedido', { p_slug: d.slug, p_pedido: o });
await fazer(A, { nome:'Ana Souza', telefone:'11977001001', entrega:'entrega', pagamento:'pix', observacao:'portão azul',
  endereco:{ rua:'Rua das Flores', numero:'45', bairro:'Centro' },
  itens:[{ produto: ids[0], quantidade: 2, observacao:'sem cebola' }, { produto: ids[2], quantidade: 1 },
         { produto: ids[3], quantidade: 2 }, { produto: ids[1], quantidade: 1 }] });
await fazer(A, { nome:'Bruno Lima', telefone:'11977001002', entrega:'retirada', pagamento:'dinheiro', troco: 50,
  itens:[{ produto: ids[1], quantidade: 1 }] });
await fazer(A, { nome:'Carla Dias', telefone:'11977001003', entrega:'retirada', pagamento:'pix',
  itens:[{ produto: ids[2], quantidade: 1 }] });
await fazer(B, { nome:'Zélia de Fora', telefone:'11977009009', entrega:'retirada', pagamento:'pix',
  itens:[{ produto: idB, quantidade: 3 }] });
const doBanco = async () => A.chamar('pedidos_da_loja', { p_salao: A.salao });
const L0 = await doBanco();
const ana = L0.find(x => x.nome === 'Ana Souza'), bruno = L0.find(x => x.nome === 'Bruno Lima'),
      carla = L0.find(x => x.nome === 'Carla Dias');
igual('a casa A tem 3 pedidos novos (o da B fica na B)', L0.map(x => x.status).sort(), ['recebido', 'recebido', 'recebido']);

/* ══════════════════════════════════════════════════════════════════════════
   O PAINEL
   ══════════════════════════════════════════════════════════════════════════ */
const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
const ctx = await nav.newContext({ viewport:{ width:1440, height:900 } });
const p = await ctx.newPage();
p.on('pageerror', e => erros.push('erro: ' + e.message));
p.on('console', msg => { if(msg.type() === 'error' && !/Failed to load resource|favicon|ERR_|net::/i.test(msg.text())) erros.push('console: ' + msg.text()); });
let respostaDoPrompt = '1h15';
p.on('dialog', d => d.type() === 'prompt' ? d.accept(respostaDoPrompt) : d.accept());
await p.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(location.pathname.endsWith('app.html')){ localStorage.setItem('pedihub.sessao', JSON.stringify(s)); }
}, [BASE, A.sessao()]);
await p.goto(BASE + '/app.html');
await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.saloes), null, { timeout: 20000 });
await p.waitForFunction(() => telaAtual === 'pedidos' && document.querySelectorAll('.pedido-cartao').length >= 3,
  null, { timeout: 15000 }).catch(() => {});
// A impressora e o som, contados (a função de sempre, só observada).
await p.evaluate(() => {
  window.__impressos = []; window.__sons = 0;
  const imp = window.mandarParaImpressora, som = window.tocarSomDePedido;
  window.mandarParaImpressora = (t, l) => { window.__impressos.push({ t, l }); };
  window.tocarSomDePedido = function(){ window.__sons++; try{ return som.apply(this, arguments); }catch(e){} };
  void imp;
});

secao('1. O menu');
{ // Liberada para todos: qualquer restaurante, sem nada ligado no aparelho, tem a chave e chega no Quadro.
  const h = await (await nav.newContext({ viewport:{ width:1280, height:800 } })).newPage();
  h.on('pageerror', e => erros.push('para todos: ' + e.message));
  await h.addInitScript(([b, s]) => {
    window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
    if(location.pathname.endsWith('app.html')) localStorage.setItem('pedihub.sessao', JSON.stringify(s));
  }, [BASE, B.sessao()]);
  await h.goto(BASE + '/app.html');
  await h.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.saloes), null, { timeout: 20000 });
  await h.waitForTimeout(600);
  const r = await h.evaluate(() => { const menu = [...document.querySelectorAll('#abas .aba')].map(a => a.dataset.chave);
    const antes = { tela: telaAtual, chave: [...document.querySelectorAll('#pdModo button')].map(b => b.textContent.trim()) };
    irPara('pedidos2'); return { menu, antes, tela: telaAtual, titulo: document.getElementById('tituloTela').textContent }; });
  verdade('para todos: um item "Pedidos" só no menu, no lugar de sempre', !r.menu.includes('pedidos2') && r.menu[0] === 'pedidos', r.menu.join(','));
  igual('para todos: o aparelho novo começa na Lista, com a chave Lista | Quadro | Simples', r.antes, { tela:'pedidos', chave:['Lista', 'Quadro', 'Simples'] });
  verdade('para todos: o Quadro abre, com o título "Pedidos"', r.tela === 'pedidos2' && r.titulo === 'Pedidos', JSON.stringify(r));
  await h.context().close();
}
const abas = await p.evaluate(() => [...document.querySelectorAll('#abas .aba')].map(a => a.dataset.chave));
verdade('ligada: um item "Pedidos" só no menu (o Quadro não tem item próprio)',
  abas[0] === 'pedidos' && !abas.includes('pedidos2'), abas.join(','));
const chave = async () => p.evaluate(() => ({ tela: telaAtual,
  botoes: [...document.querySelectorAll('#tela-' + telaAtual + ' .modo-pedidos button')].map(b =>
    b.textContent.trim() + (b.getAttribute('aria-pressed') === 'true' ? '*' : '')),
  guardado: localStorage.getItem('pedihub.pedidos.modo'), titulo: document.getElementById('tituloTela').textContent,
  aceso: [...document.querySelectorAll('#abas .aba.on')].map(a => a.dataset.chave) }));
igual('a tela Lista começa com a chave "Ver em: Lista | Quadro | Simples", na Lista', await chave(),
  { tela:'pedidos', botoes:['Lista*', 'Quadro', 'Simples'], guardado:null, titulo:'Pedidos', aceso:['pedidos'] });
const originalAntes = await p.evaluate(() => ({
  grupos: [...document.querySelectorAll('#listaPedidos h3.secao')].map(h => h.textContent.replace(/\s+/g, ' ').trim()),
  cartoes: document.querySelectorAll('#listaPedidos .pedido-cartao').length,
  barra: [...document.querySelectorAll('#tela-pedidos .barra > *')].map(e => e.id || e.textContent.replace(/\s+/g, ' ').trim()),
}));
igual('a tela original abre como sempre, com os 3 novos', originalAntes.grupos,
  ['Novos 3', 'Em preparo 0', 'Saiu para entrega / pronto para retirar 0']);

await p.click('#pdModo button:has-text("Quadro")');
await p.waitForFunction(() => document.querySelectorAll('#tela-pedidos2 .p2-card').length >= 3, null, { timeout: 10000 }).catch(() => {});
igual('tocou em Quadro: abre o quadro, guarda no aparelho, e o menu segue em "Pedidos"', await chave(),
  { tela:'pedidos2', botoes:['Lista', 'Quadro*', 'Simples'], guardado:'quadro', titulo:'Pedidos', aceso:['pedidos'] });
await p.click('#abas .aba[data-chave="pedidos"]');
igual('e o item "Pedidos" do menu abre o Quadro (a escolha deste aparelho)', await p.evaluate(() => telaAtual), 'pedidos2');
await p.reload();
await p.waitForFunction(() => typeof irPara === 'function' && telaAtual === 'pedidos2'
  && document.querySelectorAll('#tela-pedidos2 .p2-card').length >= 3, null, { timeout: 20000 }).catch(() => {});
igual('recarregou a página: abre direto no Quadro', await p.evaluate(() => telaAtual), 'pedidos2');
await p.click('#p2Modo button:has-text("Lista")');
igual('tocou em Lista: volta para a tela de sempre', await chave(),
  { tela:'pedidos', botoes:['Lista*', 'Quadro', 'Simples'], guardado:'lista', titulo:'Pedidos', aceso:['pedidos'] });
await p.click('#pdModo button:has-text("Quadro")');
await p.waitForFunction(() => document.querySelectorAll('#tela-pedidos2 .p2-card').length >= 3, null, { timeout: 10000 }).catch(() => {});
await p.evaluate(() => {
  window.__impressos = []; window.__sons = 0;
  const som = window.tocarSomDePedido;
  window.mandarParaImpressora = (t, l) => { window.__impressos.push({ t, l }); };
  window.tocarSomDePedido = function(){ window.__sons++; try{ return som.apply(this, arguments); }catch(e){} };
});
verdade('a tela nova ganha a classe própria no body (e só ela)', await p.evaluate(() => document.body.classList.contains('p2-ativo')));
await p.waitForFunction(() => document.querySelector('#abas .aba[data-chave="pedidos"] .selo-pedidos'), null, { timeout: 8000 }).catch(() => {});
igual('o selo do menu conta os 3 esperando, também no Quadro', limpo(await p.evaluate(() =>
  (document.querySelector('#abas .aba[data-chave="pedidos"] .selo-pedidos') || {}).textContent)), '3');
igual('e o selo não some ao trocar de tela (antes sumia até a lista voltar do servidor)', await p.evaluate(() => {
  irPara('clientes'); const fora = (document.querySelector('#abas .aba[data-chave="pedidos"] .selo-pedidos') || {}).textContent;
  trocarModoPedidos('quadro'); const volta = (document.querySelector('#abas .aba[data-chave="pedidos"] .selo-pedidos') || {}).textContent;
  return [fora, volta]; }), ['3', '3']);

secao('2. Os mesmos pedidos, nas três colunas');
const contas = async () => p.evaluate(() => Object.fromEntries([...document.querySelectorAll('#p2Quadro .p2-col')].map(c =>
  [c.querySelector('h3').textContent.trim(), Number(c.querySelector('.p2-conta').textContent)])));
igual('Novos 3, Em preparo 0, Saiu para entrega 0', await contas(), { 'Novos': 3, 'Em preparo': 0, 'Saiu para entrega': 0 });
const card = id => p.locator(`#p2Quadro .p2-card[data-pedido="${id}"]`);
const txtAna = limpo(await card(ana.id).textContent());
verdade('o cartão: número, hora, cliente, itens com quantidade, observação, entrega, pagamento e total',
  new RegExp('#' + ana.numero).test(txtAna) && /\d{2}:\d{2}/.test(txtAna) && /Ana Souza/.test(txtAna)
  && /2x X-Burger/.test(txtAna) && /sem cebola/.test(txtAna) && /\+ 1 item/.test(txtAna) && /portão azul/.test(txtAna)
  && /Entrega · Centro/.test(txtAna) && /Pix/.test(txtAna) && /R\$ 110,00/.test(txtAna), txtAna);
verdade('e os botões dele: Aceitar, Ver detalhes e Imprimir',
  await card(ana.id).locator('button', { hasText: 'Aceitar' }).count() === 1
  && await card(ana.id).locator('button', { hasText: 'Ver detalhes' }).count() === 1
  && await card(ana.id).locator('button[aria-label^="Imprimir"]').count() === 1);
verdade('o relógio do novo: "chegou agora" e o prazo de 40 min', /chegou (agora|há)/.test(txtAna) && /até \d{2}:\d{2}/.test(txtAna), txtAna);
const kpis = async () => p.evaluate(() => Object.fromEntries([...document.querySelectorAll('#p2Kpis .p2-kpi')].map(k =>
  [k.querySelector('.p2-kpi-rot').textContent.trim(), Number(k.querySelector('.p2-kpi-num').textContent)])));
igual('os números do dia: 3 pedidos, 0 entregues, 0 em preparo, 0 em entrega', await kpis(),
  { 'Pedidos hoje': 3, 'Entregues': 0, 'Em preparo': 0, 'Em entrega': 0 });
await p.waitForFunction(() => !/comparando/.test(document.getElementById('p2Kpis').textContent), null, { timeout: 8000 }).catch(() => {});
verdade('a comparação com ontem vem do banco (ontem não houve pedido)',
  /ontem: 0 até esta hora/.test(await p.textContent('#p2Kpis')), limpo(await p.textContent('#p2Kpis')));
verdade('cada número tem as barrinhas das últimas 8 horas, com os valores para leitor de tela',
  await p.evaluate(() => [...document.querySelectorAll('#p2Kpis .p2-faisca')].every(s => /últimas 8 horas: (\d+, ){7}\d+$/.test(s.getAttribute('aria-label'))))
  && /: (0, ){7}3$/.test(await p.getAttribute('#p2Kpis .p2-kpi-laranja .p2-faisca', 'aria-label')));
igual('as barrinhas de Pedidos hoje: 8, a de agora cheia e as horas sem pedido no chão', await p.evaluate(() =>
  [...document.querySelectorAll('#p2Kpis .p2-kpi-laranja .p2-faisca i')].map(i => i.style.height)),
  ['0%', '0%', '0%', '0%', '0%', '0%', '0%', '100%']);
igual('o tempo de entrega marcado é o da casa', limpo(await p.textContent('#p2Tempo .p2-tempo-chip.on')), '40 min');
verdade('nenhum pedido da outra casa aparece', !/Zélia/.test(await p.textContent('#tela-pedidos2')));
verdade('o rodapé: concluídos das últimas 24 horas, Suporte e Ver todos os pedidos',
  /Concluídos nas últimas 24 horas: 0 entregues \| R\$ 0,00/.test(limpo(await p.textContent('#p2Rodape')))
  && /Ver todos os pedidos/.test(await p.textContent('#p2Rodape')), limpo(await p.textContent('#p2Rodape')));
if(SAIDA) await p.screenshot({ path: path.join(SAIDA, 'p2-computador.png'), fullPage: true });

secao('3. Cada botão faz o que o da tela original faz');
await card(ana.id).locator('button', { hasText: 'Aceitar' }).click();
await p.waitForFunction(id => { const c = document.querySelector(`#p2Quadro .p2-col-preparo .p2-card[data-pedido="${id}"]`); return !!c; },
  ana.id, { timeout: 8000 }).catch(() => {});
igual('Aceitar: no banco, Em preparo', (await doBanco()).find(x => x.id === ana.id).status, 'em_preparo');
igual('e o cartão foi para a coluna Em preparo', await contas(), { 'Novos': 2, 'Em preparo': 1, 'Saiu para entrega': 0 });
verdade('com "Saiu para entrega" como próximo passo e o relógio do preparo',
  await card(ana.id).locator('.p2-btn-passo', { hasText: 'Saiu para entrega' }).count() === 1
  && /preparo (menos de 1 min|\d+ min)/.test(limpo(await card(ana.id).textContent())));

// Ver detalhes: o pedido inteiro, e marcar item pronto.
await card(ana.id).locator('button', { hasText: 'Ver detalhes' }).click();
await p.waitForSelector('#fundo.on .p2-det');
const det = limpo(await p.textContent('#modalCorpo'));
verdade('Ver detalhes: cliente com WhatsApp, itens com preço, endereço, prazo, pagamento e total',
  /Ana Souza · \(11\) 97700-1001/.test(det) && /2× X-Burger/.test(det) && /Rua das Flores, 45 · Centro/.test(det)
  && /Prometido ao cliente até \d{2}:\d{2} \(40 min\)/.test(det) && /Taxa de entrega R\$ 5,00/.test(det)
  && /Total R\$ 110,00/.test(det), det);
igual('o título da janela é o número do pedido', limpo(await p.textContent('#modalTitulo')), 'Pedido #' + ana.numero);
const botoesDet = await p.evaluate(() => [...document.querySelectorAll('#modalPe button')].map(b => b.textContent.trim()));
igual('e as ações do preparo: Saiu, Entregue, Cancelar, Imprimir, Fechar', botoesDet,
  ['Saiu para entrega', 'Entregue', 'Cancelar o pedido', 'Imprimir', 'Fechar']);
verdade('a moldura "Avise o cliente no WhatsApp" é a mesma da tela original', await p.locator('#modalCorpo .pd-zap').count() === 1);
await p.locator('#modalCorpo .p2-det-check').first().click();
await p.waitForFunction(() => document.querySelector('#modalCorpo .p2-det-check[aria-pressed="true"]'), null, { timeout: 6000 }).catch(() => {});
igual('marcar o primeiro item pronto grava no banco', (await doBanco()).find(x => x.id === ana.id).itens[0].pronto, true);
await p.locator('#modalPe button', { hasText: 'Imprimir' }).click();
const impresso = await p.evaluate(() => window.__impressos.slice(-1)[0]);
verdade('Imprimir: a mesma via da cozinha, com o pedido e o total',
  impresso && impresso.t === 'Pedido #' + ana.numero && impresso.l.some(l => /TOTAL: R\$\s110,00/.test(l)), JSON.stringify(impresso));
await p.locator('#modalPe button', { hasText: 'Saiu para entrega' }).click();
await p.waitForFunction(id => !!document.querySelector(`#p2Quadro .p2-col-caminho .p2-card[data-pedido="${id}"]`), ana.id, { timeout: 8000 }).catch(() => {});
igual('Saiu para entrega (pela janela): no banco, saiu', (await doBanco()).find(x => x.id === ana.id).status, 'saiu');
verdade('a janela fechou e o cartão mostra "saiu há" e o Entregue',
  await p.evaluate(() => !document.getElementById('fundo').classList.contains('on'))
  && /saiu (agora|há \d+ min)/.test(limpo(await card(ana.id).textContent()))
  && await card(ana.id).locator('.p2-btn-passo', { hasText: 'Entregue' }).count() === 1);
igual('Em entrega conta 1', (await kpis())['Em entrega'], 1);
await card(ana.id).locator('.p2-btn-passo', { hasText: 'Entregue' }).click();
await p.waitForTimeout(1500);
igual('Entregue: no banco, entregue', (await doBanco()).find(x => x.id === ana.id).status, 'entregue');
verdade('e o rodapé soma: 1 entregue, R$ 110,00',
  /1 entregue \| R\$ 110,00/.test(limpo(await p.textContent('#p2Rodape'))), limpo(await p.textContent('#p2Rodape')));
igual('Entregues hoje conta 1', (await kpis())['Entregues'], 1);

// Retirada: Aceitar → Pronto para retirar → Retirado.
await card(bruno.id).locator('.p2-btn-passo', { hasText: 'Aceitar' }).click();
await p.waitForTimeout(1300);
await card(bruno.id).locator('.p2-btn-passo', { hasText: 'Pronto para retirar' }).click();
await p.waitForTimeout(1300);
igual('Pronto para retirar: no banco, pronto', (await doBanco()).find(x => x.id === bruno.id).status, 'pronto');
verdade('na coluna Saiu para entrega, com "e prontos para retirar" e o botão Retirado',
  /e prontos para retirar/.test(await p.textContent('#p2Quadro .p2-col-caminho'))
  && await card(bruno.id).locator('.p2-btn-passo', { hasText: 'Retirado' }).count() === 1);
verdade('o card do pronto mostra quanto tempo levou o preparo', /pronto (agora|há \d+ min)/.test(limpo(await card(bruno.id).textContent()))
  && /preparo (menos de 1 min|\d+ min)/.test(limpo(await card(bruno.id).textContent())), limpo(await card(bruno.id).textContent()));
await card(bruno.id).locator('.p2-btn-passo', { hasText: 'Retirado' }).click();
await p.waitForTimeout(1300);
igual('Retirado: no banco, entregue (o mesmo status da tela original)', (await doBanco()).find(x => x.id === bruno.id).status, 'entregue');

// Cancelar: a mesma janela do motivo da tela original (93).
await card(carla.id).locator('button', { hasText: 'Ver detalhes' }).click();
await p.waitForSelector('#fundo.on .p2-det');
await p.locator('#modalPe button', { hasText: 'Cancelar o pedido' }).click();
await p.waitForSelector('#fundo.on .cn-motivos');
ok('Cancelar abre a janela do motivo, a mesma da tela original');
await p.locator('.cn-motivo', { hasText: 'Cliente desistiu' }).click();
await p.fill('#cnDetalhe', 'ligou');
await p.locator('#modalPe button', { hasText: 'Cancelar o pedido' }).click();
await p.waitForTimeout(1500);
const cc = (await doBanco()).find(x => x.id === carla.id);
igual('o banco grava o cancelamento com o motivo', [cc.status, cc.motivo], ['cancelado', 'Cliente desistiu: ligou']);
verdade('e o rodapé conta o cancelado', /1 cancelado/.test(await p.textContent('#p2Rodape')));
await p.locator('#p2Rodape button', { hasText: 'Ver todos os pedidos' }).click();
await p.waitForTimeout(200);
const fim = limpo(await p.textContent('#p2Fim'));
verdade('"Ver todos os pedidos" abre os concluídos: os entregues e o cancelado',
  /Ana Souza/.test(fim) && /Bruno Lima/.test(fim) && /Carla Dias/.test(fim) && /cancelado \d{2}:\d{2}/.test(fim), fim);
await p.locator('#p2Rodape button', { hasText: 'Ocultar os concluídos' }).click();

secao('4. O que muda numa tela aparece na outra');
await fazer(A, { nome:'Diego Melo', telefone:'11977001004', entrega:'retirada', pagamento:'pix',
  itens:[{ produto: ids[0], quantidade: 1 }] });
const sonsAntes = await p.evaluate(() => window.__sons);
await p.evaluate(() => localStorage.setItem('pedihub.autoimprimir', '1'));
await p.locator('#p2Atualizar').click();
await p.waitForFunction(() => document.querySelectorAll('#p2Quadro .p2-col-novos .p2-card').length === 1, null, { timeout: 8000 }).catch(() => {});
const diego = (await doBanco()).find(x => x.nome === 'Diego Melo');
verdade('Atualizar traz o pedido novo, destacado', await card(diego.id).evaluate(e => e.classList.contains('p2-novo')).catch(() => false));
verdade('o som do pedido novo tocou', (await p.evaluate(() => window.__sons)) > sonsAntes);
await p.waitForTimeout(400);
verdade('e, com "Imprimir sozinho" ligado, ele foi para a impressora',
  await p.evaluate(n => window.__impressos.some(x => x.t === 'Pedido #' + n), diego.numero));
await p.evaluate(() => localStorage.setItem('pedihub.autoimprimir', '0'));
verdade('o título da aba do navegador conta o novo', /^\(1\) /.test(await p.title()), await p.title());
// Aceito na tela ORIGINAL.
await p.evaluate(() => trocarModoPedidos('lista'));
await p.waitForTimeout(600);
await p.locator(`.pedido-cartao[data-pedido="${diego.id}"] button`, { hasText: 'Aceitar' }).click();
await p.waitForTimeout(1500);
await p.evaluate(() => trocarModoPedidos('quadro'));
await p.waitForTimeout(800);
verdade('aceito na tela Pedidos, aparece Em preparo na Pedidos 2',
  await p.locator(`#p2Quadro .p2-col-preparo .p2-card[data-pedido="${diego.id}"]`).count() === 1);
igual('e o body perde a classe da tela nova quando sai dela', await p.evaluate(() => { trocarModoPedidos('lista'); const t = document.body.classList.contains('p2-ativo'); trocarModoPedidos('quadro'); return t; }), false);
// Mudado por outro aparelho (direto no banco): a volta da lista traz.
await A.chamar('mudar_status_pedido', { p_pedido: diego.id, p_status: 'pronto' });
await p.evaluate(() => carregarPedidos());
await p.waitForTimeout(800);
verdade('mudado noutro aparelho, a volta dos 20 s leva o cartão para a coluna certa',
  await p.locator(`#p2Quadro .p2-col-caminho .p2-card[data-pedido="${diego.id}"]`).count() === 1);

secao('5. Os controles são os mesmos da tela original');
await p.locator('#p2Alarme').uncheck();
igual('"Som até aceitar" desligado grava o mesmo ajuste do aparelho', await p.evaluate(() => localStorage.getItem('pedihub.alarme')), '0');
await p.evaluate(() => trocarModoPedidos('lista'));
igual('e a tela original mostra desligado', await p.evaluate(() => document.getElementById('pdAlarme').checked), false);
await p.evaluate(() => { document.getElementById('pdAlarme').click(); trocarModoPedidos('quadro'); });
igual('ligado lá, aparece ligado aqui', await p.evaluate(() => document.getElementById('p2Alarme').checked), true);
await p.locator('#p2Cores').uncheck();
verdade('"Cores por etapa" desligado deixa o quadro neutro', await p.evaluate(() =>
  document.getElementById('p2Quadro').classList.contains('p2-neutro') && localStorage.getItem('pedihub.pedidos.cores') === '0'));
await p.locator('#p2Cores').check();
await p.locator('#p2Tempo .p2-tempo-chip', { hasText: '1 hora' }).click();
await p.waitForTimeout(1500);
igual('o tempo de entrega "1 hora" fica marcado', limpo(await p.textContent('#p2Tempo .p2-tempo-chip.on')), '1 hora');
igual('e foi gravado no restaurante (o link do cliente lê o mesmo)',
  (await cli.chamar('pedidos_da_casa', { p_slug: A.slug })).tempo, '1 hora');
await p.locator('#p2Tempo .p2-tempo-chip', { hasText: 'Outro' }).click();
await p.waitForTimeout(1500);
igual('"Outro" pergunta e grava o tempo digitado', (await cli.chamar('pedidos_da_casa', { p_slug: A.slug })).tempo, '1h15');
await p.locator('#p2Tempo .p2-tempo-chip', { hasText: '40 min' }).click();
await p.waitForTimeout(1500);
await p.locator('#p2Recebendo').uncheck({ force: true });
await p.waitForTimeout(1500);
igual('"Recebendo pedidos" desligado pausa o link', (await cli.chamar('pedidos_da_casa', { p_slug: A.slug })).aberto, false);
verdade('com o aviso de pausado e o texto do interruptor', /pausados/.test(await p.textContent('#p2Avisos'))
  && limpo(await p.textContent('#p2RecebendoTxt')) === 'Pedidos pausados');
await p.locator('#p2Recebendo').check({ force: true });
await p.waitForTimeout(1500);
igual('ligado de novo: o link volta a aceitar', (await cli.chamar('pedidos_da_casa', { p_slug: A.slug })).aberto, true);
await p.locator('#tela-pedidos2 .p2-barra button', { hasText: 'Entregadores' }).click();
await p.waitForSelector('#fundo.on');
igual('Entregadores abre o acerto de sempre', limpo(await p.textContent('#modalTitulo')), 'Acerto dos entregadores');
await p.evaluate(() => fecharModal());
await p.locator('#tela-pedidos2 button', { hasText: 'Novo pedido' }).click();
await p.waitForSelector('#fundo.on');
igual('Novo pedido abre o lançamento de sempre', limpo(await p.textContent('#modalTitulo')), 'Novo pedido');
await p.evaluate(() => fecharModal());
await p.locator('#tela-pedidos2 .p2-ajuda').click();
await p.waitForSelector('#fundo.on');
igual('o "?" explica o imprimir direto', limpo(await p.textContent('#modalTitulo')), 'Imprimir sozinho');
await p.evaluate(() => fecharModal());
if(SAIDA){
  await card(diego.id).locator('button', { hasText: 'Ver detalhes' }).click();
  await p.waitForSelector('#fundo.on .p2-det');
  await p.screenshot({ path: path.join(SAIDA, 'p2-detalhes.png') });
  await p.evaluate(() => fecharModal());
}

secao('6. Cada restaurante só vê os seus');
const intruso = await B.chamar('pedidos_da_loja', { p_salao: A.salao }).then(() => 'leu', e => 'recusado');
igual('a dona da B não lê os pedidos da A pelo banco', intruso, 'recusado');
const pB = await (await nav.newContext({ viewport:{ width:1280, height:800 } })).newPage();
pB.on('pageerror', e => erros.push('B: ' + e.message));
await pB.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(location.pathname.endsWith('app.html')){ localStorage.setItem('pedihub.sessao', JSON.stringify(s)); }
}, [BASE, B.sessao()]);
await pB.goto(BASE + '/app.html');
await pB.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.saloes), null, { timeout: 20000 });
await pB.evaluate(() => irPara('pedidos2'));
await pB.waitForFunction(() => document.querySelectorAll('#tela-pedidos2 .p2-card').length >= 1, null, { timeout: 10000 }).catch(() => {});
const telaB = limpo(await pB.textContent('#tela-pedidos2'));
verdade('a Pedidos 2 da B mostra só a Zélia', /Zélia de Fora/.test(telaB) && !/Ana Souza|Bruno Lima|Diego Melo/.test(telaB), telaB.slice(0, 300));
igual('e os números dela são os dela', await pB.evaluate(() => Number(document.querySelector('#p2Kpis .p2-kpi-laranja .p2-kpi-num').textContent)), 1);
await pB.context().close();

secao('7. Computador, notebook, tablet e celular');
async function tamanho(nome, w, h, mobile){
  const c = await nav.newContext(mobile ? { viewport:{ width:w, height:h }, isMobile:true, hasTouch:true, deviceScaleFactor: 2 }
                                        : { viewport:{ width:w, height:h } });
  const q = await c.newPage();
  q.on('pageerror', e => erros.push(nome + ': ' + e.message));
  q.on('dialog', d => d.accept());
  await q.addInitScript(([b, s]) => {
    window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
    if(location.pathname.endsWith('app.html')){ localStorage.setItem('pedihub.sessao', JSON.stringify(s)); }
  }, [BASE, A.sessao()]);
  await q.goto(BASE + '/app.html');
  await q.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.saloes), null, { timeout: 20000 });
  await q.evaluate(() => irPara('pedidos2'));
  await q.waitForFunction(() => document.querySelectorAll('#tela-pedidos2 .p2-card').length >= 1, null, { timeout: 10000 }).catch(() => {});
  await q.waitForTimeout(400);
  const r = await q.evaluate(() => {
    const raiz = document.getElementById('tela-pedidos2');
    const larg = document.documentElement.clientWidth;
    const fora = [...raiz.querySelectorAll('*')].filter(e => {
      const b = e.getBoundingClientRect();
      return b.width && getComputedStyle(e).position !== 'absolute' && (b.right > larg + 1 || b.left < -1);
    }).map(e => e.className || e.tagName).slice(0, 5);
    const colunas = [...document.querySelectorAll('#p2Quadro .p2-col')].filter(c => getComputedStyle(c).display !== 'none').length;
    const abas = getComputedStyle(document.getElementById('p2Abas')).display !== 'none';
    // O nome de cada número numa linha só e inteiro ("Pedidos hoje", não "Pedidos / hoje").
    const rotulos = [...document.querySelectorAll('#p2Kpis .p2-kpi-rot')].filter(e => e.scrollWidth > e.clientWidth + 1
      || e.getBoundingClientRect().height > 24).map(e => e.textContent);
    return { rola: document.documentElement.scrollWidth > larg + 1, fora, colunas, abas, rotulos };
  });
  verdade(nome + ': nada sai da tela', !r.rola && !r.fora.length, JSON.stringify(r));
  igual(nome + ': o nome de cada número numa linha só', r.rotulos, []);
  if(SAIDA) await q.screenshot({ path: path.join(SAIDA, 'p2-' + nome + '.png'), fullPage: true });
  return { q, r, c };
}
/* "Entrega e pagamento" (relato com print: "onde está aqui entrega e
   pagamentos?"): um só à vista. No computador, na linha do tempo de entrega;
   no celular, na caixa de controles do topo, antes dos cartões de números,
   onde se vê sem rolar. */
const entregaEPagamento = q => q.evaluate(() => {
  const bs = [...document.querySelectorAll('#tela-pedidos2 button')]
    .filter(b => /Entrega e pagamento/.test(b.textContent) && b.offsetParent);
  const kpis = document.getElementById('p2Kpis').getBoundingClientRect().top;
  return bs.map(b => { const r = b.getBoundingClientRect(); return {
    onde: b.closest('.p2-barra') ? 'controles' : b.closest('.p2-tempo-fila') ? 'tempo' : '?',
    antesDosNumeros: r.bottom <= kpis, semRolar: r.bottom + scrollY <= innerHeight,
    umaLinha: r.height < 50 }; });
});
{
  const { q, r, c } = await tamanho('notebook', 1280, 800);
  igual('notebook: as três colunas lado a lado', [r.colunas, r.abas], [3, false]);
  igual('notebook: "Entrega e pagamento" uma vez só, na linha do tempo de entrega',
    (await entregaEPagamento(q)).map(b => b.onde), ['tempo']);
  await c.close();
}
{
  const { r, c } = await tamanho('tablet', 820, 1180, true);
  igual('tablet: as três colunas lado a lado', [r.colunas, r.abas], [3, false]);
  await c.close();
}
{
  const { q, r, c } = await tamanho('celular', 390, 844, true);
  igual('celular: uma coluna por vez, com as abas', [r.colunas, r.abas], [1, true]);
  await q.locator('#p2Abas .p2-aba', { hasText: 'Saiu para entrega' }).click();
  await q.waitForTimeout(200);
  igual('tocar na aba mostra a coluna dela', await q.evaluate(() =>
    [...document.querySelectorAll('#p2Quadro .p2-col')].filter(c => getComputedStyle(c).display !== 'none').map(c => c.querySelector('h3').textContent)),
    ['Saiu para entrega']);
  const alvos = await q.evaluate(() => [...document.querySelectorAll('#tela-pedidos2 .p2-btn, #tela-pedidos2 .p2-aba, #tela-pedidos2 .p2-ver')]
    .filter(b => b.offsetParent).map(b => Math.round(b.getBoundingClientRect().height)).filter(h => h < 40));
  igual('no celular, todo botão tem pelo menos 40 px de altura para o dedo', alvos, []);
  igual('celular: "Entrega e pagamento" uma vez só, nos controles do topo, antes dos números e sem rolar',
    await entregaEPagamento(q), [{ onde:'controles', antesDosNumeros:true, semRolar:true, umaLinha:true }]);
  await q.locator('#tela-pedidos2 .p2-barra button', { hasText: 'Entrega e pagamento' }).click();
  await q.waitForTimeout(300);
  verdade('e tocar nele abre a janela de Entrega e pagamento', await q.evaluate(() =>
    /Entrega e pagamento/i.test((document.getElementById('modalTitulo') || {}).textContent || '')
    && document.getElementById('fundo').classList.contains('on')),
    await q.evaluate(() => (document.getElementById('modalTitulo') || {}).textContent));
  await q.evaluate(() => fecharModal());
  // A Lista no celular: a mesma barra, arrumada em duas colunas iguais.
  await q.locator('#p2Modo button', { hasText: 'Lista' }).click();
  await q.waitForTimeout(300);
  const lista = await q.evaluate(() => {
    const larg = document.documentElement.clientWidth;
    const r = s => document.querySelector(s).getBoundingClientRect();
    const umaLinha = s => { const g = document.createRange(); g.selectNodeContents(document.querySelector(s));
      return new Set([...g.getClientRects()].filter(x => x.width > 0).map(x => Math.round(x.top))).size === 1; };
    const fora = [...document.querySelectorAll('#tela-pedidos .barra *, #pdModo *, #pdTempoBarra *')].filter(e => {
      const b = e.getBoundingClientRect(); return b.width && (b.right > larg + 1 || b.left < -1); }).length;
    const imp = r('#tela-pedidos .barra label:has(#pdAutoImprimir)'), aj = r('#tela-pedidos .barra .imp-ajuda');
    const rec = r('#tela-pedidos .barra label:has(#pdRecebendo)'), som = r('#tela-pedidos .barra label:has(#pdAlarme)');
    const tempo = [...document.querySelectorAll('#pdTempoBarra .btn')].map(b => Math.round(b.getBoundingClientRect().top));
    const modo = [...document.querySelectorAll('#pdModo button')].map(b => Math.round(b.getBoundingClientRect().width));
    return { tela: telaAtual, rola: document.documentElement.scrollWidth > larg + 1, fora,
      duasColunas: Math.abs(rec.top - som.top) < 4 && Math.abs(rec.width - som.width) < 2,
      interrogacaoJunto: Math.abs(imp.top + imp.height / 2 - (aj.top + aj.height / 2)) < 6
        && aj.left >= imp.right - 1 && aj.left - imp.right < 40 && umaLinha('#tela-pedidos .barra label:has(#pdAutoImprimir) span'),
      tempoNumaLinha: new Set(tempo).size === 1, modoDivide: modo.length === 3 && Math.max(...modo) - Math.min(...modo) < 2 };
  });
  igual('celular, na Lista: chaves em duas colunas, "Imprimir sozinho" inteiro com o "?" ao lado, o tempo numa linha, nada fora', lista,
    { tela:'pedidos', rola:false, fora:0, duasColunas:true, interrogacaoJunto:true, tempoNumaLinha:true, modoDivide:true });
  if(SAIDA) await q.screenshot({ path: path.join(SAIDA, 'p2-celular-lista.png'), fullPage: true });
  await c.close();
}
{
  // Celular estreito (360 px, ou fonte grande): os números ficam um embaixo do outro.
  const { q, c } = await tamanho('celular-estreito', 360, 740, true);
  igual('celular estreito: "Entrega e pagamento" também nos controles, sem rolar, numa linha',
    await entregaEPagamento(q), [{ onde:'controles', antesDosNumeros:true, semRolar:true, umaLinha:true }]);
  await c.close();
}
if(SAIDA){
  await p.evaluate(() => trocarTema());
  await p.waitForTimeout(300);
  await p.screenshot({ path: path.join(SAIDA, 'p2-escuro.png'), fullPage: true });
  await p.evaluate(() => trocarTema());
}

secao('8. A tela original continua igual');
await p.evaluate(() => trocarModoPedidos('lista'));
await p.waitForTimeout(600);
const originalDepois = await p.evaluate(() => ({
  barra: [...document.querySelectorAll('#tela-pedidos .barra > *')].map(e => e.id || e.textContent.replace(/\s+/g, ' ').trim()),
  p2: document.querySelectorAll('#tela-pedidos [class*="p2-"], #tela-pedidos [id^="p2"]').length,
  grupos: [...document.querySelectorAll('#listaPedidos h3.secao')].map(h => h.textContent.replace(/\s+/g, ' ').trim().replace(/ \d+$/, '')),
}));
igual('a barra da tela Pedidos tem os mesmos controles de antes', originalDepois.barra, originalAntes.barra);
igual('os mesmos grupos de sempre', originalDepois.grupos, ['Novos', 'Em preparo', 'Saiu para entrega / pronto para retirar']);
igual('e nada da tela nova entrou nela', originalDepois.p2, 0);
verdade('o avatar do topo só aparece na Pedidos 2', await p.evaluate(() => {
  const a = document.getElementById('p2Avatar');
  return !a || getComputedStyle(a).display === 'none';
}));

secao('9. Sem erro no console');
igual('nenhum erro de JavaScript em nenhuma das telas', erros, []);

await nav.close();
console.log('');
if(falhou){ console.log(`✗ ${falhou} de ${passou + falhou} falharam.`); process.exit(1); }
console.log(`✓ ${passou} passaram, 0 falharam`);
