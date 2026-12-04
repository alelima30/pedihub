/* ===========================================================================
   PediHub — Relatórios: pedido a pedido, filtros e exportar; Clientes:
   pedidos de cada um e exportar (95_relatorio_pedido_a_pedido.sql)

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/relatorio-exportar-tela.test.mjs

   "No relatório precisamos conseguir filtrar e exportar como eu quiser, em
   PDF ou planilha... clientes eu também consigo exportar?"

     1. Pedido a pedido: cada pedido do período, com as somas;
     2. os filtros mudam a lista e as somas juntos;
     3. o Exportar baixa o que está na tela: PDF, Excel e os dois CSV,
        cada arquivo aberto e lido de volta;
     4. o Resumo também exporta (PDF e Excel), lido da própria tela;
     5. Clientes: pedidos, último pedido e quanto gastou, pelo WhatsApp;
        filtros e ordem; exportar;
     6. a atendente do caixa não vê o "gastou" nem exporta a lista;
     7. no celular, nada sai da largura da tela.
   =========================================================================== */
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';
import pg from './pg.mjs';

const exigir = createRequire(import.meta.url);
const { chromium } = exigir(process.env.PLAYWRIGHT || 'playwright');
const CHROMIUM = process.env.CHROMIUM || '/opt/pw-browsers/chromium';
const RAIZ = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const BASE = process.env.BANCADA || 'http://127.0.0.1:8123';

let passou = 0, falhou = 0, pulou = 0;
const ok  = m => { console.log('  ✓ ' + m); passou++; };
const nao = (m, d) => { console.log('  ✗ ' + m + (d ? '\n      ' + d : '')); falhou++; };
const igual = (m, a, b) => JSON.stringify(a) === JSON.stringify(b) ? ok(m)
  : nao(m, `esperava ${JSON.stringify(b)}, veio ${JSON.stringify(a)}`);
const verdade = (m, c, d) => c ? ok(m) : nao(m, d || 'esperava verdadeiro');
const pular = m => { console.log('  · ' + m + ' (pulado: leitor não instalado)'); pulou++; };
const secao = t => console.log('\n' + t);
const limpo = t => String(t || '').replace(/[\s ]+/g, ' ').trim();
const tem = (cmd, args) => spawnSync(cmd, args, { encoding: 'utf8' }).status === 0;
const PY = tem('python3', ['-c', 'import openpyxl']);
const PDFTOTEXT = tem('pdftotext', ['-v']);
const py = codigo => execFileSync('python3', ['-I', '-c', codigo], { encoding: 'utf8' });
const PASTA = fs.mkdtempSync(path.join(os.tmpdir(), 'pedihub-rel-'));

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

/* ── O restaurante, a atendente, os clientes e os pedidos ────────────────── */
const m = Date.now().toString(36) + Math.floor(Math.random()*1000);
const dono = aba();
await dono.criarConta({ email:`rel-dono-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono do Lanche',
  telefone:'+5511' + (940000000 + (Date.now() % 9000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Lanche Relatório ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3397', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id;
await dono.inserir('produtos', { salaoId, nome:'X-Burger', preco:20, custo:0, estoque:0, ativo:true, vendaOnline:true, categoria:'Lanches' });
await dono.inserir('produtos', { salaoId, nome:'Coca lata', preco:5, custo:0, estoque:0, ativo:true, vendaOnline:true, categoria:'Bebidas' });
const prods = await dono.lista('produtos', { salaoId });
const burger = prods.find(p => p.nome === 'X-Burger').id, coca = prods.find(p => p.nome === 'Coca lata').id;

const ana = aba();
await ana.criarConta({ email:`rel-ana-${m}@teste.com`, senha:'minhasenhaboa', nome:'Ana do Caixa',
  telefone:'+5511' + (941000000 + (Date.now() % 9000000)) });

const banco = new pg.Client({ host: process.env.PGHOST || '/tmp', port: Number(process.env.PGPORT || 5444),
  user: process.env.PGUSER || 'postgres', database: process.env.PGBANCO || 'app' });
await banco.connect();
await banco.query(`insert into public.vinculos (perfil_id, salao_id, papel, status) values ($1, $2, 'recepcao', 'ativo')`,
  [ana.sessao().usuarioId, salaoId]);
// As fichas de Clientes. A Zélia nunca pediu e faz aniversário este mês.
await banco.query(`insert into public.clientes (salao_id, nome, telefone, nascimento, criado_em) values
  ($1, 'Ana Paula', '11988880001', null, now() - interval '40 days'),
  ($1, 'Bruno', '11988880002', null, now() - interval '20 days'),
  ($1, 'Zélia', '11977770000',
     make_date(1990, extract(month from (now() at time zone 'America/Sao_Paulo'))::int, 15), now() - interval '1 day')`,
  [salaoId]);

// Os pedidos, feitos nas últimas horas. Os entregues passam pela função de
// verdade (vira venda no Caixa e no Resumo); o cancelado entra pronto.
const ped = {};
async function pedido(n, o){
  const r = await banco.query(`insert into public.pedidos (salao_id, numero, nome, telefone, tipo_entrega, bairro,
      subtotal, taxa_entrega, desconto, total, pagamento, status, criado_em, origem, motivo, cancelado_por, cancelado_em)
    values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, now() - ($13 || ' minutes')::interval, $14, $15, $16,
            case when $12 = 'cancelado' then now() end)
    returning id`,
    [salaoId, n, o.nome, o.tel, o.tipo, o.bairro || null, o.sub, o.taxa || 0, o.desc || 0, o.sub + (o.taxa || 0) - (o.desc || 0),
     o.pag, o.st === 'cancelado' ? 'cancelado' : 'recebido', String(o.min), o.origem || 'link',
     o.st === 'cancelado' ? 'Cliente desistiu: ligou' : null, o.st === 'cancelado' ? 'cliente' : null]);
  const id = r.rows[0].id;
  let k = 1;
  for(const [prod, nome, preco, qtd] of o.itens)
    await banco.query(`insert into public.pedido_itens (pedido_id, produto_id, nome, preco, quantidade, ordem)
      values ($1, $2, $3, $4, $5, $6)`, [id, prod, nome, preco, qtd, k++]);
  if(o.st === 'entregue' || o.st === 'em_preparo') await dono.chamar('mudar_status_pedido', { p_pedido: id, p_status: 'em_preparo' });
  if(o.st === 'entregue') await dono.chamar('mudar_status_pedido', { p_pedido: id, p_status: 'entregue' });
  ped[n] = id;
}
await pedido(1, { nome:'Ana Paula', tel:'11988880001', tipo:'entrega', bairro:'Centro', sub:45, taxa:5, pag:'pix', st:'entregue', min:200,
  itens:[[burger, 'X-Burger', 20, 2], [coca, 'Coca lata', 5, 1]] });
await pedido(2, { nome:'Ana Paula', tel:'11988880001', tipo:'retirada', sub:20, pag:'dinheiro', st:'cancelado', min:180,
  itens:[[burger, 'X-Burger', 20, 1]] });
await pedido(3, { nome:'Bruno', tel:'11988880002', tipo:'retirada', sub:25, pag:'credito', st:'entregue', min:150,
  itens:[[burger, 'X-Burger', 20, 1], [coca, 'Coca lata', 5, 1]] });
await pedido(4, { nome:'Caio', tel:'11988880003', tipo:'entrega', bairro:'Vila Nova', sub:20, taxa:7, pag:'pix', st:'em_preparo', min:90,
  itens:[[burger, 'X-Burger', 20, 1]] });
await pedido(5, { nome:'Débora', tel:'11988880004', tipo:'retirada', sub:40, pag:'dinheiro', st:'entregue', min:60, origem:'telefone',
  itens:[[burger, 'X-Burger', 20, 2]] });

/* ── O painel ───────────────────────────────────────────────────────────── */
const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
async function painel(sessao, largura){
  const ctx = await nav.newContext({ viewport:{ width: largura || 1280, height: 900 }, acceptDownloads: true });
  await ctx.addInitScript(([b, s]) => {
    window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
    if(location.pathname.endsWith('app.html')) localStorage.setItem('pedihub.sessao', JSON.stringify(s));
  }, [BASE, sessao]);
  const p = await ctx.newPage();
  p.on('pageerror', e => erros.push(e.message));
  p.on('dialog', d => { erros.push('alerta: ' + d.message()); d.accept(); });
  await p.goto(BASE + '/app.html');
  await p.waitForFunction(() => typeof irPara === 'function' && typeof bd !== 'undefined' && bd && Array.isArray(bd.saloes)
    && Array.isArray(bd.vinculos), null, { timeout: 20000 });
  await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); });
  return p;
}
// Baixa pelo botão da janela do Exportar e devolve o caminho do arquivo.
async function baixar(p, formato){
  await p.waitForSelector(`#fundo.on .exp-op[data-formato="${formato}"]`, { timeout: 5000 });
  const [d] = await Promise.all([p.waitForEvent('download', { timeout: 10000 }),
    p.locator(`#fundo.on .exp-op[data-formato="${formato}"]`).click()]);
  const arq = path.join(PASTA, d.suggestedFilename());
  await d.saveAs(arq);
  return arq;
}

const pDono = await painel(dono.sessao());
await pDono.evaluate(() => {
  irPara('relatorios');
  // O período: dos últimos três dias até hoje (os pedidos são das últimas horas).
  document.getElementById('relDe').value = somarDias(hoje(), -3);
  document.getElementById('relAte').value = hoje();
  mudarPeriodo();
});

/* ══════════════════════════════════════════════════════════════════════════ */
secao('1. Pedido a pedido');
await pDono.locator('#relModo button[data-modo="pedidos"]').click();
await pDono.waitForSelector('#rpLista tbody tr', { timeout: 10000 });
const tela = () => pDono.evaluate(() => ({
  conta: (document.getElementById('rpConta') || {}).textContent,
  numeros: [...document.querySelectorAll('#rpLista tbody tr td:first-child')].map(td => td.textContent.trim()),
  kpis: Object.fromEntries([...document.querySelectorAll('#rpKpis .kpi')].map(k =>
    [k.querySelector('.r').textContent.trim(), k.querySelector('.v').textContent.replace(/\s+/g, ' ').trim()])),
  resumoEscondido: document.getElementById('relCorpo').hidden,
}));
const t1 = await tela();
igual('os cinco pedidos, na ordem em que foram feitos', t1.numeros, ['1', '2', '3', '4', '5']);
verdade('o Resumo some e a lista aparece no lugar', t1.resumoEscondido);
igual('vendido soma só os entregues (50 + 25 + 40)', limpo(t1.kpis['vendido (entregues)']), 'R$ 115,00');
igual('pedidos não conta o cancelado', t1.kpis['pedidos'], '4');
igual('ticket médio dos entregues', limpo(t1.kpis['ticket médio']), 'R$ 38,33');
verdade('mostra o que está em andamento e o cancelado', t1.kpis['em andamento'] === '1'
  && /^cancelados/.test(Object.keys(t1.kpis).find(k => /cancelados/.test(k)) || ''), JSON.stringify(t1.kpis));
const linha2 = limpo(await pDono.locator('#rpLista tbody tr').nth(1).textContent());
verdade('o cancelado aparece na lista, marcado', /Cancelado/.test(linha2), linha2);
const linha1 = limpo(await pDono.locator('#rpLista tbody tr').nth(0).textContent());
verdade('cada linha: cliente, WhatsApp, itens, tipo, bairro e pagamento',
  /Ana Paula/.test(linha1) && /\(11\) 98888-0001/.test(linha1) && /2x X-Burger, 1x Coca lata/.test(linha1)
  && /Entrega/.test(linha1) && /Centro/.test(linha1) && /Pix/.test(linha1), linha1);
const maisSaiu = await pDono.evaluate(() => [...document.querySelectorAll('#rpMaisSaiu tbody tr')]
  .map(tr => [...tr.children].slice(0, 3).map(td => td.textContent.replace(/\s+/g, ' ').trim())));
igual('o que mais saiu, sem o cancelado (X-Burger: 2 + 1 + 1 + 2)', maisSaiu,
  [['X-Burger', '6', 'R$ 120,00'], ['Coca lata', '2', 'R$ 10,00']]);

/* ══════════════════════════════════════════════════════════════════════════ */
secao('2. Os filtros');
const opcoes = await pDono.evaluate(() => ({
  pag: [...document.querySelectorAll('#rfPagamento option')].map(o => o.textContent),
  bairro: [...document.querySelectorAll('#rfBairro option')].map(o => o.textContent),
}));
igual('as formas de pagamento saem dos pedidos do período', opcoes.pag, ['Todos', 'Cartão de crédito', 'Dinheiro', 'Pix']);
igual('os bairros também', opcoes.bairro, ['Todos', 'Centro', 'Vila Nova']);

await pDono.selectOption('#rfSituacao', 'entregue');
let t = await tela();
igual('só os entregues', t.numeros, ['1', '3', '5']);
verdade('a conta diz "3 de 5"', /3 de 5 pedidos/.test(t.conta), t.conta);
igual('e as somas acompanham', [limpo(t.kpis['vendido (entregues)']), t.kpis['pedidos']], ['R$ 115,00', '3']);
await pDono.selectOption('#rfTipo', 'retirada');
t = await tela();
igual('entregues E retirada', t.numeros, ['3', '5']);
await pDono.selectOption('#rfOrigem', 'telefone');
igual('e que entraram por telefone', (await tela()).numeros, ['5']);
await pDono.locator('#rfLimpar').click();
igual('Limpar filtros volta todos', (await tela()).numeros, ['1', '2', '3', '4', '5']);
await pDono.fill('#rfBusca', 'coca');
igual('a busca acha pelo produto', (await tela()).numeros, ['1', '3']);
await pDono.fill('#rfBusca', '98888-0001');
igual('pelo WhatsApp', (await tela()).numeros, ['1', '2']);
await pDono.fill('#rfBusca', '4');
igual('e pelo número do pedido', (await tela()).numeros, ['4']);
await pDono.fill('#rfBusca', '');
await pDono.selectOption('#rfPagamento', 'pix');
igual('o pagamento Pix', (await tela()).numeros, ['1', '4']);
await pDono.selectOption('#rfBairro', 'Centro');
igual('Pix no bairro Centro', (await tela()).numeros, ['1']);
await pDono.locator('#rfLimpar').click();

/* ══════════════════════════════════════════════════════════════════════════ */
secao('3. Exportar a lista filtrada');
await pDono.selectOption('#rfSituacao', 'entregue');
await pDono.locator('#relExportar').click();
const jan = await pDono.evaluate(() => ({
  o: document.querySelector('.exp-o-que').textContent.replace(/\s+/g, ' ').trim(),
  fmts: [...document.querySelectorAll('#fundo.on .exp-op')].map(b => b.dataset.formato),
}));
verdade('a janela diz o que vai: 3 pedidos, com o filtro', /3 pedidos/.test(jan.o) && /Filtros: Entregues/.test(jan.o), jan.o);
igual('quatro formatos: PDF, Excel, CSV por pedido e CSV por item', jan.fmts, ['pdf', 'xlsx', 'csv', 'csv-itens']);

const arqPdf = await baixar(pDono, 'pdf');
verdade('o PDF baixa com nome de arquivo legível', /^pedidos-lanche-relatorio-.*\.pdf$/.test(path.basename(arqPdf)), path.basename(arqPdf));
verdade('e a janela fecha', !(await pDono.evaluate(() => document.getElementById('fundo').classList.contains('on'))));
if(PDFTOTEXT){
  const txt = execFileSync('pdftotext', ['-layout', arqPdf, '-'], { encoding: 'utf8' });
  verdade('o PDF: título, restaurante e o filtro escrito', /Pedidos do período/.test(txt) && /Lanche Relatório/.test(txt)
    && /Filtros: Entregues/.test(txt), txt.slice(0, 300));
  verdade('os três entregues, e não o cancelado nem o em preparo', /Ana Paula/.test(txt) && /Bruno/.test(txt) && /Débora/.test(txt)
    && !/Caio/.test(txt), txt);
  verdade('a soma dos entregues: R$ 115,00', /Soma dos entregues.*R\$ 115,00/.test(txt), txt.split('\n').filter(l => /Soma/.test(l)).join('|'));
} else pular('o texto do PDF');

await pDono.locator('#relExportar').click();
const arqXlsx = await baixar(pDono, 'xlsx');
if(PY){
  const r = JSON.parse(py(`
import json, openpyxl
wb = openpyxl.load_workbook(${JSON.stringify(arqXlsx)})
def tabela(ws):
    linhas = [[c.value for c in r] for r in ws.iter_rows()]
    i = next(k for k, l in enumerate(linhas) if l[0] in ('Nº', 'Indicador', 'Nº do pedido', 'Produto'))
    return linhas[i], linhas[i + 1:]
cab, ped = tabela(wb['Pedidos'])
ci, itens = tabela(wb['Itens'])
cr, res = tabela(wb['Resumo'])
print(json.dumps({'folhas': wb.sheetnames, 'cab': cab, 'n': [l[0] for l in ped],
  'total': [l[cab.index('Total')] for l in ped], 'situacao': [l[cab.index('Situação')] for l in ped],
  'zap': ped[0][cab.index('WhatsApp')], 'itens': len(itens),
  'vendido': [l[1] for l in res if l[0] == 'Vendido (entregues)'][0],
  'topo': wb['Pedidos']['A3'].value}, ensure_ascii=False, default=str))
`));
  igual('a planilha: Resumo, Pedidos, Itens e O que mais saiu', r.folhas, ['Resumo', 'Pedidos', 'Itens', 'O que mais saiu']);
  igual('os mesmos três pedidos', r.n, [1, 3, 5]);
  igual('o total é número (soma no Excel)', r.total, [50, 25, 40]);
  igual('a situação escrita como na tela', r.situacao, ['Entregue', 'Entregue', 'Entregue']);
  igual('o WhatsApp legível', r.zap, '(11) 98888-0001');
  igual('a aba Itens, um item por linha (2 + 2 + 1)', r.itens, 5);
  igual('o Resumo da planilha soma o mesmo que a tela', r.vendido, 115);
  verdade('o filtro escrito em cima da tabela', /Filtros: Entregues/.test(r.topo || ''), r.topo);
} else pular('a planilha pelo openpyxl');

await pDono.locator('#relExportar').click();
const csv = fs.readFileSync(await baixar(pDono, 'csv'), 'utf8');
const lc = csv.replace(/^﻿/, '').trim().split('\r\n');
igual('o CSV: cabeçalho e uma linha por pedido', lc.length, 4);
verdade('separado por ponto e vírgula, centavos com vírgula', lc[0].startsWith('Nº;Feito em;Situação;Tipo;')
  && /;50,00;/.test(lc[1]), lc[1]);
await pDono.locator('#relExportar').click();
const csvI = fs.readFileSync(await baixar(pDono, 'csv-itens'), 'utf8').replace(/^﻿/, '').trim().split('\r\n');
igual('o CSV dos itens: um item por linha', csvI.length, 6);
verdade('com o pedido de onde veio', /^1;.*;X-Burger;Lanches;2;20,00;40,00$/.test(csvI[1]), csvI[1]);
await pDono.locator('#rfLimpar').click();

/* ══════════════════════════════════════════════════════════════════════════ */
secao('4. O Resumo também exporta');
await pDono.locator('#relModo button[data-modo="resumo"]').click();
await pDono.waitForSelector('#relCorpo .kpis', { timeout: 10000 });
await pDono.locator('#relExportar').click();
igual('no Resumo: PDF e Excel (CSV é para lista)', await pDono.evaluate(() =>
  [...document.querySelectorAll('#fundo.on .exp-op')].map(b => b.dataset.formato)), ['pdf', 'xlsx']);
const arqRes = await baixar(pDono, 'xlsx');
const fatTela = await pDono.evaluate(() => document.querySelector('#relCorpo .kpis .kpi .v').textContent.replace(/\s+/g, ' ').trim());
if(PY){
  const r = JSON.parse(py(`
import json, openpyxl
wb = openpyxl.load_workbook(${JSON.stringify(arqRes)})
ws = wb[wb.sheetnames[0]]
linhas = [[c.value for c in r] for r in ws.iter_rows()]
print(json.dumps({'folhas': wb.sheetnames, 'linhas': linhas}, ensure_ascii=False, default=str))
`));
  const fat = r.linhas.find(l => l[0] === 'faturamento');
  verdade('uma aba para cada parte do resumo', r.folhas[0] === 'O período' && r.folhas.length >= 2, JSON.stringify(r.folhas));
  igual('o faturamento da tela vira número na planilha', [limpo(fatTela), fat && fat[1]], ['R$ 115,00', 115]);
} else pular('o resumo pelo openpyxl');
await pDono.locator('#relExportar').click();
const arqResPdf = await baixar(pDono, 'pdf');
if(PDFTOTEXT){
  const txt = execFileSync('pdftotext', ['-layout', arqResPdf, '-'], { encoding: 'utf8' });
  verdade('o PDF do resumo: título, faturamento e as partes', /Relatório do período/.test(txt) && /faturamento\s+R\$ 115,00/.test(txt)
    && /O que mais saiu/.test(txt), txt.slice(0, 600));
} else pular('o PDF do resumo');

/* ══════════════════════════════════════════════════════════════════════════ */
secao('5. Clientes: os pedidos de cada um');
await pDono.evaluate(() => irPara('clientes'));
await pDono.waitForFunction(() => /R\$/.test((document.getElementById('clTabela') || {}).textContent || ''), null, { timeout: 10000 });
const clientes = () => pDono.evaluate(() => ({
  cab: [...document.querySelectorAll('#clTabela thead th')].map(th => th.textContent.trim()).filter(Boolean),
  linhas: [...document.querySelectorAll('#clTabela tbody tr')].map(tr => [...tr.children].slice(0, 5)
    .map(td => td.textContent.replace(/\s+/g, ' ').trim())),
  exportar: !document.getElementById('clExportar').hidden,
}));
let c = await clientes();
igual('as colunas de restaurante (sem "visitas" nem "faltas")', c.cab, ['Nome', 'WhatsApp', 'Pedidos', 'Último pedido', 'Gastou']);
const ana1 = c.linhas.find(l => /^Ana Paula/.test(l[0]));
igual('Ana Paula: 1 pedido (o cancelado não conta) e R$ 50 gastos', ana1 && [ana1[2], limpo(ana1[4])], ['1', 'R$ 50,00']);
const zel = c.linhas.find(l => /^Zélia/.test(l[0]));
igual('a Zélia, que nunca pediu, diz isso (em vez de três traços)', zel && [zel[2], zel[3], limpo(zel[4])], ['0', 'nunca pediu', 'R$ 0,00']);
await pDono.selectOption('#clFiltro', 'nunca');
igual('filtro "Nunca pediram"', (await clientes()).linhas.map(l => l[0].split(' ')[0]), ['Zélia']);
await pDono.selectOption('#clFiltro', 'niver');
igual('filtro "Fazem aniversário este mês"', (await clientes()).linhas.map(l => l[0].split(' ')[0]), ['Zélia']);
await pDono.selectOption('#clFiltro', 'recentes');
// A Débora não tinha ficha: o pedido entregue abriu uma (65), e ela entra na lista.
igual('filtro "Pediram nos últimos 30 dias"', (await clientes()).linhas.map(l => l[0].split(' ')[0]), ['Ana', 'Bruno', 'Débora']);
/* Sem o resumo (o 95 não rodou no banco), "Nunca pediram" listava todo
   mundo, inclusive quem já pediu (relato com print). Agora avisa. */
const semResumo = await pDono.evaluate(() => {
  const guardado = clResumo;
  clResumo = null; clResumoFalta = true; clResumoChave = salaoAtual; clResumoEm = Date.now();
  const r = {};
  for(const f of ['nunca', 'recentes', 'sumidos']){
    document.getElementById('clFiltro').value = f; pintarClientes();
    r[f] = { aviso: (document.getElementById('clSemResumo') || {}).textContent || '',
             linhas: document.querySelectorAll('#clTabela tbody tr').length };
  }
  document.getElementById('clFiltro').value = ''; pintarClientes();
  r.todos = document.querySelectorAll('#clTabela tbody tr').length;
  clResumo = guardado; clResumoFalta = false; pintarClientes();
  return r;
});
verdade('sem o resumo, os filtros por pedido avisam, em vez de uma lista errada',
  ['nunca', 'recentes', 'sumidos'].every(f => /ainda não funciona/.test(semResumo[f].aviso) && /95_relatorio/.test(semResumo[f].aviso)
    && semResumo[f].linhas === 0), JSON.stringify(semResumo));
igual('e "Todos os clientes" continua mostrando a lista', semResumo.todos, 4);
await pDono.selectOption('#clFiltro', '');
igual('"Ordem: nome" (o padrão) em ordem alfabética', (await clientes()).linhas.map(l => l[0].split(' ')[0]), ['Ana', 'Bruno', 'Débora', 'Zélia']);
await pDono.selectOption('#clOrdem', 'gasto');
igual('ordem "quem mais gastou"', (await clientes()).linhas.map(l => l[0].split(' ')[0]), ['Ana', 'Débora', 'Bruno', 'Zélia']);
await pDono.selectOption('#clOrdem', 'novos');
igual('ordem "cadastro mais novo"', (await clientes()).linhas.map(l => l[0].split(' ')[0]), ['Débora', 'Zélia', 'Bruno', 'Ana']);
await pDono.selectOption('#clOrdem', '');

verdade('o dono vê o Exportar', (await clientes()).exportar);
await pDono.locator('#clExportar').click();
verdade('a janela avisa que a lista leva o WhatsApp dos clientes',
  /WhatsApp e o aniversário/.test(await pDono.locator('.exp-aviso').textContent()));
const arqCl = await baixar(pDono, 'xlsx');
verdade('o arquivo se chama clientes-…', /^clientes-lanche-relatorio-.*\.xlsx$/.test(path.basename(arqCl)), path.basename(arqCl));
if(PY){
  const r = JSON.parse(py(`
import json, openpyxl, datetime
ws = openpyxl.load_workbook(${JSON.stringify(arqCl)})['Clientes']
linhas = [[(c.value.isoformat() if isinstance(c.value, datetime.datetime) else c.value) for c in r] for r in ws.iter_rows()]
i = next(k for k, l in enumerate(linhas) if l[0] == 'Nome')
print(json.dumps({'cab': linhas[i], 'linhas': linhas[i + 1:]}, ensure_ascii=False, default=str))
`));
  igual('as colunas da planilha', r.cab, ['Nome', 'WhatsApp', 'Aniversário', 'Pedidos', 'Primeiro pedido', 'Último pedido',
    'Total gasto', 'Cadastrado em', 'Cadastrou pelo link', 'Observação']);
  const a = r.linhas.find(l => l[0] === 'Ana Paula'), z = r.linhas.find(l => l[0] === 'Zélia');
  igual('Ana: 1 pedido e R$ 50 em número', a && [a[3], a[6]], [1, 50]);
  verdade('o aniversário da Zélia é data de verdade', !!z && /^1990-\d{2}-15T/.test(String(z[2])), z && String(z[2]));
  igual('e a Zélia com zero pedido', z && [z[3], z[6]], [0, 0]);
} else pular('a planilha de clientes');
await pDono.locator('#clExportar').click();
const csvCl = fs.readFileSync(await baixar(pDono, 'csv'), 'utf8').replace(/^﻿/, '').trim().split('\r\n');
igual('o CSV de clientes: cabeçalho e os quatro clientes', csvCl.length, 5);
await pDono.locator('#clExportar').click();
const arqClPdf = await baixar(pDono, 'pdf');
if(PDFTOTEXT){
  const txt = execFileSync('pdftotext', ['-layout', arqClPdf, '-'], { encoding: 'utf8' });
  verdade('o PDF de clientes, em pé, com os três', /Clientes/.test(txt) && /Ana Paula/.test(txt) && /Zélia/.test(txt)
    && /R\$ 50,00/.test(txt), txt.slice(0, 400));
} else pular('o PDF de clientes');

/* ══════════════════════════════════════════════════════════════════════════ */
secao('6. A atendente do caixa');
const pAna = await painel(ana.sessao());
await pAna.evaluate(() => irPara('clientes'));
await pAna.waitForFunction(() => /Ana Paula/.test((document.getElementById('clTabela') || {}).textContent || '')
  && [...document.querySelectorAll('#clTabela tbody td:nth-child(3)')].some(td => /\d/.test(td.textContent)), null, { timeout: 10000 });
const cAna = await pAna.evaluate(() => ({
  cab: [...document.querySelectorAll('#clTabela thead th')].map(th => th.textContent.trim()).filter(Boolean),
  exportar: !document.getElementById('clExportar').hidden,
  gasto: !document.querySelector('#clOrdem option[value="gasto"]').hidden,
}));
igual('vê quantos pedidos, mas não o "Gastou"', cAna.cab, ['Nome', 'WhatsApp', 'Pedidos', 'Último pedido']);
igual('nem o botão Exportar, nem a ordem por gasto', [cAna.exportar, cAna.gasto], [false, false]);
let baixou = false;
pAna.on('download', () => { baixou = true; });
await pAna.evaluate(() => { exportarClientes('csv'); });
await pAna.waitForTimeout(500);
verdade('e chamar o exportar à mão não baixa nada', !baixou);

/* ══════════════════════════════════════════════════════════════════════════ */
secao('7. No celular');
const pCel = await painel(dono.sessao(), 390);
await pCel.evaluate(() => {
  irPara('relatorios');
  document.getElementById('relDe').value = somarDias(hoje(), -3);
  document.getElementById('relAte').value = hoje();
  mudarPeriodo();
});
await pCel.locator('#relModo button[data-modo="pedidos"]').click();
await pCel.waitForSelector('#rpLista tbody tr', { timeout: 10000 });
const larg = await pCel.evaluate(() => ({ pagina: document.documentElement.scrollWidth, tela: innerWidth,
  filtros: document.getElementById('relFiltros').scrollWidth <= document.getElementById('relFiltros').clientWidth + 1 }));
verdade('a página não passa da largura da tela', larg.pagina <= larg.tela, JSON.stringify(larg));
verdade('os filtros cabem', larg.filtros);

/* Clientes no celular: a tabela vira cartão, e cada linha do cartão leva o
   nome da coluna ("Pedidos", "Último pedido"…). A lista se redesenha sozinha
   quando o resumo chega e ao trocar filtro ou ordem; antes, nesse redesenho,
   os valores ficavam soltos, sem dizer o que eram. */
await pCel.evaluate(() => irPara('clientes'));
await pCel.waitForFunction(() => /R\$/.test((document.getElementById('clTabela') || {}).textContent || ''), null, { timeout: 10000 });
const cartoes = () => pCel.evaluate(() => [...document.querySelectorAll('#clTabela tbody tr')].map(tr => {
  const tds = [...tr.children];
  return {
    nome: tds[0].textContent.replace(/\s+/g, ' ').trim().split(' ')[0],
    // o que aparece na tela: o rótulo (::before) e o valor de cada linha
    linhas: tds.slice(1).map(td => ({
      rot: getComputedStyle(td, '::before').content.replace(/^"|"$/g, ''),
      acoes: td.hasAttribute('data-acoes'),
      txt: td.textContent.replace(/\s+/g, ' ').trim(),
    })),
  };
}));
const semRotulo = cs => cs.flatMap(c => c.linhas.filter(l => !l.acoes && (!l.rot || l.rot === 'none')).map(l => c.nome + ': ' + l.txt));
let cs = await cartoes();
igual('cada linha do cartão diz o que é', semRotulo(cs), []);
const zCel = cs.find(c => c.nome === 'Zélia');
igual('a Zélia: Pedidos 0, Último pedido "nunca pediu", Gastou R$ 0,00',
  zCel && zCel.linhas.filter(l => !l.acoes).slice(1).map(l => l.rot + ' ' + limpo(l.txt)),
  ['Pedidos 0', 'Último pedido nunca pediu', 'Gastou R$ 0,00']);
await pCel.selectOption('#clOrdem', 'gasto');
igual('trocar a ordem redesenha e os nomes continuam', semRotulo(await cartoes()), []);
await pCel.fill('#buscaCliente', 'a');
igual('buscar também', semRotulo(await cartoes()), []);
await pCel.fill('#buscaCliente', '');
await pCel.selectOption('#clOrdem', '');
await pCel.evaluate(() => { clResumoEm = 0; carregarResumoClientes(true); });
await pCel.waitForFunction(() => !clResumoBuscando, null, { timeout: 10000 });
igual('e quando o resumo chega de novo', semRotulo(await cartoes()), []);
const largCl = await pCel.evaluate(() => ({ pagina: document.documentElement.scrollWidth, tela: innerWidth }));
verdade('Clientes não passa da largura da tela', largCl.pagina <= largCl.tela, JSON.stringify(largCl));
if(process.env.SAIDA) await pCel.screenshot({ path: path.join(process.env.SAIDA, 'clientes-celular.png'), fullPage: false });
await pCel.evaluate(() => irPara('relatorios'));
if(process.env.SAIDA){
  await pCel.screenshot({ path: path.join(process.env.SAIDA, 'relatorio-pedidos-celular.png'), fullPage: false });
  await pDono.evaluate(() => { irPara('relatorios'); });
  await pDono.locator('#relModo button[data-modo="pedidos"]').click();
  await pDono.waitForSelector('#rpLista tbody tr');
  await pDono.screenshot({ path: path.join(process.env.SAIDA, 'relatorio-pedidos.png') });
  await pDono.locator('#relExportar').click();
  await pDono.screenshot({ path: path.join(process.env.SAIDA, 'relatorio-exportar.png') });
}

igual('nenhum erro de JavaScript nem alerta', erros, []);
await nav.close();
await banco.end();
console.log(`\n  arquivos em ${PASTA}`);
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam${pulou ? `, ${pulou} pulados` : ''}`);
process.exit(falhou ? 1 : 0);
