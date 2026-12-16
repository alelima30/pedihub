/* ===========================================================================
   PediHub — Pedidos Simples: só os pedidos, um botão por pedido

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     PLAYWRIGHT=/caminho/node_modules/playwright node tests/pedidos-simples-tela.test.mjs

   "Os clientes estão falando que está com muita informação. Precisa ter uma
   tela simplificada, só do necessário, que são os pedidos." O que se cobra:

     1. a chave "Ver em" tem Lista | Quadro | Simples, a escolha fica no
        aparelho e o menu continua com um item "Pedidos" só;
     2. no alto só três coisas (Recebendo, Ajustes, + Novo pedido) e, abaixo,
        os pedidos: novos primeiro, depois em andamento;
     3. o cartão mostra o que se usa (número, cliente, itens, observação,
        como recebe, pagamento, total) e UM botão com o próximo passo, que o
        banco confirma: Aceitar → Saiu para entrega → Entregue, e
        Aceitar → Pronto para retirar → Retirado;
     4. "Detalhes" abre a janela completa (a do Quadro);
     5. os concluídos numa linha só, que se abre;
     6. "Ajustes" tem som, impressão, tela acesa e tempo de entrega, os
        MESMOS guardados para a Lista; "Recebendo" é o mesmo da Lista;
     7. pedido novo aparece em destaque; um restaurante não vê o do outro;
     8. computador, tablet e celular sem nada saindo da tela, e no escuro;
     9. a tela original continua igual, e nenhum erro no console.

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
let tel = 950000000 + (Date.now() % 30000000);
async function casa(nome){
  const d = aba();
  await d.criarConta({ email:`ps-${tel}-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dona ' + nome,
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
const A = await casa('Lanche Simples ' + m);
const B = await casa('Vizinha ' + m);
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
  itens:[{ produto: ids[0], quantidade: 2, observacao:'sem cebola' }, { produto: ids[2], quantidade: 1 }] });
await fazer(A, { nome:'Bruno Lima', telefone:'11977001002', entrega:'retirada', pagamento:'dinheiro', troco: 50,
  itens:[{ produto: ids[1], quantidade: 1 }] });
await fazer(A, { nome:'Carla Dias', telefone:'11977001003', entrega:'retirada', pagamento:'pix',
  itens:[{ produto: ids[3], quantidade: 2 }] });
await fazer(B, { nome:'Zélia de Fora', telefone:'11977009009', entrega:'retirada', pagamento:'pix',
  itens:[{ produto: idB, quantidade: 3 }] });
const doBanco = async () => A.chamar('pedidos_da_loja', { p_salao: A.salao });
const L0 = await doBanco();
const ana = L0.find(x => x.nome === 'Ana Souza'), bruno = L0.find(x => x.nome === 'Bruno Lima'),
      carla = L0.find(x => x.nome === 'Carla Dias');
igual('a casa A tem 3 pedidos novos (o da B fica na B)', L0.map(x => x.status).sort(), ['recebido', 'recebido', 'recebido']);
const statusNoBanco = async id => (await doBanco()).find(x => x.id === id)?.status;

/* ══════════════════════════════════════════════════════════════════════════
   O PAINEL
   ══════════════════════════════════════════════════════════════════════════ */
const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
const ctx = await nav.newContext({ viewport:{ width:1440, height:900 } });
const p = await ctx.newPage();
p.on('pageerror', e => erros.push('erro: ' + e.message));
p.on('console', msg => { if(msg.type() === 'error' && !/Failed to load resource|favicon|ERR_|net::/i.test(msg.text())) erros.push('console: ' + msg.text()); });
p.on('dialog', d => d.accept());
await p.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(location.pathname.endsWith('app.html')){ localStorage.setItem('pedihub.sessao', JSON.stringify(s)); }
}, [BASE, A.sessao()]);
await p.goto(BASE + '/app.html');
await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.saloes), null, { timeout: 20000 });
await p.waitForFunction(() => telaAtual === 'pedidos' && document.querySelectorAll('.pedido-cartao').length >= 3,
  null, { timeout: 15000 }).catch(() => {});
await p.evaluate(() => { window.mandarParaImpressora = () => {}; });

secao('1. A chave "Ver em" e o menu');
const chave = async () => p.evaluate(() => ({ tela: telaAtual,
  botoes: [...document.querySelectorAll('#tela-' + telaAtual + ' .modo-pedidos button')].map(b =>
    b.textContent.trim() + (b.getAttribute('aria-pressed') === 'true' ? '*' : '')),
  guardado: localStorage.getItem('pedihub.pedidos.modo'), titulo: document.getElementById('tituloTela').textContent,
  aceso: [...document.querySelectorAll('#abas .aba.on')].map(a => a.dataset.chave) }));
const originalAntes = await p.evaluate(() => ({
  grupos: [...document.querySelectorAll('#listaPedidos h3.secao')].map(h => h.textContent.replace(/\s+/g, ' ').trim()),
  barra: [...document.querySelectorAll('#tela-pedidos .barra > *')].map(e => e.id || e.textContent.replace(/\s+/g, ' ').trim()),
}));
igual('a Lista abre como sempre, com a chave Lista | Quadro | Simples', await chave(),
  { tela:'pedidos', botoes:['Lista*', 'Quadro', 'Simples'], guardado:null, titulo:'Pedidos', aceso:['pedidos'] });
await p.click('#pdModo button:has-text("Simples")');
await p.waitForFunction(() => document.querySelectorAll('#psLista .ps-card').length === 3, null, { timeout: 8000 }).catch(() => {});
igual('tocou em Simples: abre a tela, guarda no aparelho, e o menu segue em "Pedidos"', await chave(),
  { tela:'pedidos3', botoes:['Lista', 'Quadro', 'Simples*'], guardado:'simples', titulo:'Pedidos', aceso:['pedidos'] });
const abas = await p.evaluate(() => [...document.querySelectorAll('#abas .aba')].map(a => a.dataset.chave));
verdade('um item "Pedidos" só no menu (Quadro e Simples não têm item próprio)',
  abas[0] === 'pedidos' && !abas.includes('pedidos2') && !abas.includes('pedidos3'), abas.join(','));
await p.click('#abas .aba[data-chave="pedidos"]');
await p.waitForTimeout(300);
igual('o item "Pedidos" do menu abre a Simples (a escolha deste aparelho)', await p.evaluate(() => telaAtual), 'pedidos3');
await p.reload();
await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.saloes), null, { timeout: 20000 });
await p.waitForFunction(() => document.querySelectorAll('#psLista .ps-card').length === 3, null, { timeout: 15000 }).catch(() => {});
await p.evaluate(() => { window.mandarParaImpressora = () => {}; });
igual('recarregou a página: abre direto na Simples', await p.evaluate(() => telaAtual), 'pedidos3');

secao('2. Só o necessário');
const topo = await p.evaluate(() => [...document.querySelectorAll('#tela-pedidos3 .ps-topo button, #tela-pedidos3 .ps-topo label')]
  .map(e => e.textContent.replace(/\s+/g, ' ').trim()));
igual('no alto, só três coisas: Recebendo, Ajustes e + Novo pedido', topo, ['Recebendo pedidos', 'Ajustes', '+ Novo pedido']);
const tela = await p.evaluate(() => {
  const t = document.getElementById('tela-pedidos3');
  return { checks: t.querySelectorAll('input[type=checkbox]').length,
    blocos: [...t.querySelectorAll('.ps-tit')].map(h => h.textContent.replace(/\s+/g, ' ').trim()),
    ordem: [...t.querySelectorAll('.ps-bloco-novos .ps-card .ps-nome')].map(e => e.textContent),
    texto: t.textContent };
});
igual('uma chave só na tela (Recebendo); som, impressão e tela acesa ficam nos Ajustes', tela.checks, 1);
igual('os pedidos novos, num bloco só', tela.blocos, ['Novos 3']);
igual('do mais antigo para o mais novo', tela.ordem, ['Ana Souza', 'Bruno Lima', 'Carla Dias']);
verdade('sem números do dia, cores, tempo de entrega ou entregadores no meio dos pedidos',
  !/Faturamento|Ticket|Imprimir sozinho|Tempo de entrega|Entregadores|Cores/i.test(tela.texto), limpo(tela.texto).slice(0, 300));
const card = id => p.locator(`#psLista .ps-card[data-pedido="${id}"]`);
const tAna = limpo(await card(ana.id).textContent());
verdade('o cartão da Ana: número, nome, itens com a observação do item, observação do pedido, entrega no bairro, Pix e total',
  tAna.includes('#' + ana.numero) && tAna.includes('Ana Souza') && tAna.includes('2x X-Burger') && tAna.includes('sem cebola')
  && tAna.includes('1x Batata frita') && tAna.includes('Obs.: portão azul') && tAna.includes('Entrega · Centro')
  && tAna.includes('Pix') && tAna.includes('R$ 70,00'), tAna);
const tBruno = limpo(await card(bruno.id).textContent());
verdade('o cartão do Bruno: retirada, dinheiro com o troco', tBruno.includes('Retirada') && /Dinheiro · troco para R\$ 50,00/.test(tBruno), tBruno);
const botoesAna = async () => (await card(ana.id).locator('.ps-acoes button').allTextContents()).map(limpo);
igual('um botão de passo e o Detalhes, nada mais', await botoesAna(), ['Aceitar', 'Detalhes']);
verdade('o pedido da outra casa não aparece', !(await p.textContent('#tela-pedidos3')).includes('Zélia'));
if(SAIDA) await p.screenshot({ path: path.join(SAIDA, 'ps-computador.png'), fullPage: true });

secao('3. Um botão por pedido, e o banco confirma');
const tocar = async (id, rot) => {
  await card(id).locator('.ps-passo', { hasText: rot }).click();
  await p.waitForFunction(() => pedidoMexendo === null, null, { timeout: 8000 }).catch(() => {});
  await p.waitForTimeout(250);
};
await tocar(ana.id, 'Aceitar');
igual('Ana: Aceitar → em preparo no banco', await statusNoBanco(ana.id), 'em_preparo');
igual('e o cartão vai para "Em andamento" com o próximo passo', {
  bloco: await p.evaluate(id => document.querySelector(`.ps-card[data-pedido="${id}"]`)?.closest('.ps-bloco')?.classList.contains('ps-bloco-andamento'), ana.id),
  botoes: await botoesAna(), etapa: limpo(await card(ana.id).locator('.ps-etapa').first().textContent()) },
  { bloco: true, botoes: ['Saiu para entrega', 'Detalhes'], etapa: 'Em preparo' });
await tocar(ana.id, 'Saiu para entrega');
igual('Ana: Saiu para entrega → saiu no banco', await statusNoBanco(ana.id), 'saiu');
igual('o próximo passo é "Entregue"', await botoesAna(), ['Entregue', 'Detalhes']);
await tocar(ana.id, 'Entregue');
igual('Ana: Entregue → entregue no banco', await statusNoBanco(ana.id), 'entregue');
igual('e o cartão sai da lista', await card(ana.id).count(), 0);

const botoesBruno = async () => (await card(bruno.id).locator('.ps-acoes button').allTextContents()).map(limpo);
await tocar(bruno.id, 'Aceitar');
igual('Bruno (retirada): depois de aceitar, "Pronto para retirar"', await botoesBruno(), ['Pronto para retirar', 'Detalhes']);
await tocar(bruno.id, 'Pronto para retirar');
igual('Pronto para retirar → pronto no banco', await statusNoBanco(bruno.id), 'pronto');
igual('o próximo passo é "Retirado"', await botoesBruno(), ['Retirado', 'Detalhes']);

secao('4. Detalhes: a janela completa');
await card(carla.id).locator('.ps-detalhes').click();
await p.waitForTimeout(400);
const det = limpo(await p.evaluate(() => document.querySelector('.modal.aberto, .modal-fundo.aberto, #modal')?.textContent || document.body.textContent));
verdade('abre com o cliente, o telefone e o botão de cancelar', det.includes('Carla Dias') && /Cancelar/.test(det)
  && /97700-?1003/.test(det.replace(/\D/g, '').replace(/^(\d*)(977001003)/, '97700-1003')), det.slice(0, 300));
await p.evaluate(() => fecharModal());
await p.waitForTimeout(200);

secao('5. Os concluídos, numa linha');
const fim = limpo(await p.textContent('#psFim'));
verdade('"Concluídos nas últimas 24 horas: 1 entregue · R$ 70,00" e o "Ver"', /1 entregue · R\$ 70,00/.test(fim) && /Ver$/.test(fim), fim);
await p.click('#psFim .ps-fim-linha');
const fimItens = (await p.locator('#psFim .ps-fim-item').allTextContents()).map(limpo);
verdade('tocou: abre a lista com o pedido da Ana', fimItens.length === 1 && fimItens[0].includes('Ana Souza') && fimItens[0].includes('Entregue'), JSON.stringify(fimItens));
await p.click('#psFim .ps-fim-linha');
igual('tocou de novo: fecha', await p.locator('#psFim .ps-fim-item').count(), 0);

secao('6. Ajustes e Recebendo: os mesmos da Lista');
await p.click('#tela-pedidos3 .ps-topo button:has-text("Ajustes")');
await p.waitForSelector('#psAjustes');
const ajustes = limpo(await p.textContent('#psAjustes'));
verdade('a janela tem som, impressão, tela acesa, tempo de entrega, entrega e pagamento, entregadores',
  ['Som até aceitar', 'Imprimir sozinho', 'Manter a tela acesa', 'Tempo de entrega', '40 min', 'Entrega e pagamento', 'Entregadores']
    .every(t => ajustes.includes(t)), ajustes);
if(SAIDA) await p.screenshot({ path: path.join(SAIDA, 'ps-ajustes.png') });
igual('"Imprimir sozinho" começa desligado, como na Lista', await p.evaluate(() => autoImprimirLigado()), false);
await p.locator('#psAjustes label', { hasText: 'Imprimir sozinho' }).locator('input').click();
await p.waitForTimeout(300);
igual('ligou: troca o mesmo guardado da Lista e abre a ajuda da impressão (a mesma da Lista)', {
  ligado: await p.evaluate(() => autoImprimirLigado()), ajuda: /Ligado neste aparelho/.test(await p.textContent('body')) },
  { ligado: true, ajuda: true });
await p.evaluate(() => fecharModal());
await p.click('#tela-pedidos3 .ps-topo button:has-text("Ajustes")');
await p.waitForSelector('#psAjustes');
igual('reabriu os Ajustes: aparece marcado', await p.locator('#psAjustes label', { hasText: 'Imprimir sozinho' }).locator('input').isChecked(), true);
await p.locator('#psAjustes label', { hasText: 'Imprimir sozinho' }).locator('input').click();
igual('desligou: volta', await p.evaluate(() => autoImprimirLigado()), false);
await p.locator('#psAjustes button', { hasText: '1 hora' }).click();
await p.waitForTimeout(1500);
igual('tempo "1 hora": fica marcado', limpo(await p.textContent('#psAjustes .ps-ajustes-tempo .btn-p')), '1 hora');
igual('e o cliente vê no link', (await cli.chamar('pedidos_da_casa', { p_slug: A.slug })).tempo, '1 hora');
await p.locator('#psAjustes button', { hasText: '40 min' }).click();
await p.waitForTimeout(1200);
await p.evaluate(() => fecharModal());

await p.locator('#tela-pedidos3 .ps-chave').click();
await p.waitForTimeout(1200);
igual('Recebendo desligado: o texto vira "Pedidos pausados" e o aviso aparece', {
  txt: limpo(await p.textContent('#psRecebendoTxt')), aviso: /Pedidos pausados\./.test(await p.textContent('#psAvisos')),
  lista: await p.evaluate(() => cfgPedidosDoSalao().aceitando) }, { txt:'Pedidos pausados', aviso:true, lista:false });
let casaNoLink = await cli.chamar('pedidos_da_casa', { p_slug: A.slug });
igual('e o link do cliente para de aceitar', casaNoLink.aceitando, false);
await p.locator('#tela-pedidos3 .ps-chave').click();
await p.waitForTimeout(1200);
casaNoLink = await cli.chamar('pedidos_da_casa', { p_slug: A.slug });
igual('ligou de novo: volta a aceitar', { txt: limpo(await p.textContent('#psRecebendoTxt')), link: casaNoLink.aceitando },
  { txt:'Recebendo pedidos', link:true });

secao('7. Pedido novo chega');
await fazer(A, { nome:'Diego Novo', telefone:'11977001004', entrega:'retirada', pagamento:'pix',
  itens:[{ produto: ids[0], quantidade: 1 }] });
await p.evaluate(() => carregarPedidos());
await p.waitForFunction(() => [...document.querySelectorAll('#psLista .ps-bloco-novos .ps-nome')].some(e => e.textContent === 'Diego Novo'),
  null, { timeout: 8000 }).catch(() => {});
const chegou = await p.evaluate(() => { const c = [...document.querySelectorAll('#psLista .ps-card')].find(c => c.textContent.includes('Diego Novo'));
  return c ? { destaque: c.classList.contains('ps-chegou'), novo: c.classList.contains('ps-novo') } : null; });
igual('aparece em Novos, em destaque', chegou, { destaque: true, novo: true });
igual('e os blocos contam certo', (await p.locator('#tela-pedidos3 .ps-tit').allTextContents()).map(limpo), ['Novos 2', 'Em andamento 1']);
verdade('o pedido da outra casa continua de fora', !(await p.textContent('#tela-pedidos3')).includes('Zélia'));

secao('7b. Uma cor por etapa');
/* Um pedido de cada etapa, montado só na memória da tela (nada vai ao
   banco), e a tela desenhada de novo. Depois a lista volta do banco. */
const cores = async () => p.evaluate(() => {
  const base = pedidosLista.find(x => x.status !== 'cancelado') || pedidosLista[0];
  const guardada = pedidosLista;
  const um = (st, entrega, n) => Object.assign({}, base, { id: 'cor-' + n, numero: 900 + n, status: st, entrega,
    criado_em: new Date().toISOString(), aceito_em: new Date().toISOString(), itens: base.itens });
  pedidosLista = [um('recebido', 'retirada', 1), um('em_preparo', 'retirada', 2), um('saiu', 'entrega', 3),
    um('pronto', 'retirada', 4), um('entregue', 'retirada', 5), um('cancelado', 'retirada', 6)];
  PS.concluidos = true; PS.desenhar();
  const cartoes = [...document.querySelectorAll('#psLista .ps-card')].map(c => ({
    etapa: c.querySelector('.ps-etapa-st').textContent.trim(),
    faixa: getComputedStyle(c).borderLeftColor, largura: getComputedStyle(c).borderLeftWidth,
    etiqueta: getComputedStyle(c.querySelector('.ps-etapa-st')).backgroundColor,
    letra: getComputedStyle(c.querySelector('.ps-etapa-st')).color }));
  const fim = [...document.querySelectorAll('#psFim .ps-fim-item')].map(b => ({
    etapa: b.querySelector('.ps-fim-st').textContent.split('·')[0].trim(), faixa: getComputedStyle(b).borderLeftColor }));
  pedidosLista = guardada; PS.concluidos = false; PS.desenhar();
  return { cartoes, fim };
});
const cr = await cores();
igual('cada cartão escreve a etapa numa etiqueta', cr.cartoes.map(c => c.etapa),
  ['Novo', 'Em preparo', 'Saiu para entrega', 'Pronto para retirar']);
igual('a faixa colorida à esquerda, larga', [...new Set(cr.cartoes.map(c => c.largura))], ['6px']);
const faixa = Object.fromEntries(cr.cartoes.map(c => [c.etapa, c.faixa]));
igual('novo laranja, em preparo azul, saiu e pronto roxo (as cores da Lista)',
  [faixa['Novo'], faixa['Em preparo'], faixa['Saiu para entrega'], faixa['Pronto para retirar']],
  ['rgb(249, 115, 22)', 'rgb(37, 99, 235)', 'rgb(124, 58, 237)', 'rgb(124, 58, 237)']);
igual('a etiqueta na cor da etapa, com letra branca', cr.cartoes.map(c => [c.etiqueta, c.letra]),
  [['rgb(194, 65, 12)', 'rgb(255, 255, 255)'], ['rgb(29, 78, 216)', 'rgb(255, 255, 255)'],
   ['rgb(109, 40, 217)', 'rgb(255, 255, 255)'], ['rgb(109, 40, 217)', 'rgb(255, 255, 255)']]);
igual('nos concluídos: entregue verde, cancelado cinza', cr.fim.map(f => [f.etapa, f.faixa]).sort(),
  [['Cancelado', 'rgb(156, 163, 175)'], ['Retirado', 'rgb(22, 163, 74)']]);
await p.evaluate(() => carregarPedidos());
await p.waitForTimeout(400);

secao('8. Tamanhos e tema escuro');
const medir = async q => q.evaluate(() => {
  const larg = document.documentElement.clientWidth;
  const fora = [...document.querySelectorAll('#tela-pedidos3 *')].filter(e => {
    const b = e.getBoundingClientRect(); return b.width && (b.right > larg + 1 || b.left < -1); }).length;
  // Quantas colunas a grade tem nesse tamanho (cabem mais cartões do que os 2 do teste).
  const grade = document.querySelector('#psLista .ps-grade');
  const passo = document.querySelector('#psLista .ps-passo');
  return { rola: document.documentElement.scrollWidth > larg + 1, fora,
    colunas: getComputedStyle(grade).gridTemplateColumns.split(' ').filter(Boolean).length,
    passoAlto: passo ? passo.getBoundingClientRect().height >= 44 : false };
});
for(const [nome, w, h, colunas] of [['computador', 1440, 900, 3], ['notebook', 1280, 800, 3], ['tablet', 820, 1180, 2], ['celular', 390, 844, 1], ['celular-estreito', 360, 740, 1]]){
  await p.setViewportSize({ width: w, height: h });
  await p.waitForTimeout(350);
  const r = await medir(p);
  igual(`${nome}: nada sai da tela, ${colunas} coluna(s), o botão do passo fácil de tocar`, r,
    { rola:false, fora:0, colunas, passoAlto:true });
  if(SAIDA) await p.screenshot({ path: path.join(SAIDA, 'ps-' + nome + '.png'), fullPage: true });
}
await p.setViewportSize({ width: 1440, height: 900 });
await p.evaluate(() => document.documentElement.setAttribute('data-tema', 'escuro'));
await p.waitForTimeout(250);
const escuro = await p.evaluate(() => {
  const c = document.querySelector('#psLista .ps-card'), f = getComputedStyle(c).backgroundColor;
  const luz = s => { const n = (s.match(/\d+(\.\d+)?/g) || []).slice(0, 3).map(Number); return (n[0] + n[1] + n[2]) / 3; };
  return { fundoEscuro: luz(f) < 90, textoClaro: luz(getComputedStyle(c.querySelector('.ps-nome')).color) > 160 };
});
igual('no tema escuro, cartão escuro e texto claro', escuro, { fundoEscuro: true, textoClaro: true });
if(SAIDA) await p.screenshot({ path: path.join(SAIDA, 'ps-escuro.png'), fullPage: true });
await p.evaluate(() => document.documentElement.removeAttribute('data-tema'));

secao('9. A tela original continua igual');
await p.evaluate(() => trocarModoPedidos('lista'));
await p.waitForTimeout(600);
const originalDepois = await p.evaluate(() => ({
  barra: [...document.querySelectorAll('#tela-pedidos .barra > *')].map(e => e.id || e.textContent.replace(/\s+/g, ' ').trim()),
  ps: document.querySelectorAll('#tela-pedidos [class*="ps-"], #tela-pedidos [id^="ps"]').length,
  grupos: [...document.querySelectorAll('#listaPedidos h3.secao')].map(h => h.textContent.replace(/\s+/g, ' ').trim().replace(/ \d+$/, '')),
}));
igual('a barra da Lista tem os mesmos controles de antes', originalDepois.barra, originalAntes.barra);
igual('os mesmos grupos de sempre', originalDepois.grupos, originalAntes.grupos.map(g => g.replace(/ \d+$/, '')));
igual('e nada da tela Simples entrou nela', originalDepois.ps, 0);
igual('voltou para a Lista e o aparelho guardou', await p.evaluate(() => localStorage.getItem('pedihub.pedidos.modo')), 'lista');

secao('10. Sem erro no console');
igual('nenhum erro de JavaScript', erros, []);

await nav.close();
console.log('');
if(falhou){ console.log(`✗ ${falhou} de ${passou + falhou} falharam.`); process.exit(1); }
console.log(`✓ ${passou} passaram, 0 falharam`);
