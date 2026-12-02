/* ===========================================================================
   PediHub — exportar em PDF, Excel e CSV (exportar.js)

     node tests/exportar.test.mjs

   O dono tira a lista do mês para a contabilidade. Arquivo que "baixa mas
   não abre" é o pior defeito possível: só aparece na mão do contador. Então
   cada formato é conferido aberto por um leitor que não fui eu que escrevi:

     · Excel: o zip conferido byte a byte (CRC de cada parte), e a planilha
       aberta pelo openpyxl (dinheiro é número, data é data, filtro, primeira
       linha presa) e convertida pelo LibreOffice.
     · PDF: os endereços internos conferidos, e o texto lido de volta pelo
       pdftotext e pelo pypdf, página por página.
     · CSV: o jeito que o Excel brasileiro lê sem perguntar (ponto e vírgula,
       vírgula nos centavos, BOM), e o nome "=HYPERLINK(...)" desarmado.

   Onde o leitor de fora não está instalado (o CI do GitHub), a conferência
   dele é pulada e o teste diz isso; as conferências próprias rodam sempre.
   =========================================================================== */
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import zlib from 'node:zlib';
import { execFileSync, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const RAIZ = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const g = {};
new Function('window', fs.readFileSync(path.join(RAIZ, 'exportar.js'), 'utf8'))(g);
const X = g.Exportar;

let passou = 0, falhou = 0, pulou = 0;
const ok  = m => { console.log('  ✓ ' + m); passou++; };
const nao = (m, d) => { console.log('  ✗ ' + m + (d ? '\n      ' + d : '')); falhou++; };
const verdade = (m, c, d) => c ? ok(m) : nao(m, d || 'esperava verdadeiro');
const igual = (m, a, b) => JSON.stringify(a) === JSON.stringify(b) ? ok(m)
  : nao(m, `esperava ${JSON.stringify(b)}, veio ${JSON.stringify(a)}`);
const pular = m => { console.log('  · ' + m + ' (pulado: leitor não instalado)'); pulou++; };
const secao = t => console.log('\n' + t);

const PASTA = fs.mkdtempSync(path.join(os.tmpdir(), 'pedihub-exportar-'));
const tem = (cmd, args) => { const r = spawnSync(cmd, args, { encoding: 'utf8' }); return r.status === 0; };
const PY = tem('python3', ['-c', 'import openpyxl, pypdf']);
const PDFTOTEXT = tem('pdftotext', ['-v']);
const SOFFICE = tem('soffice', ['--version']);
const bytesDe = async blob => Buffer.from(await blob.arrayBuffer());
const py = codigo => execFileSync('python3', ['-I', '-c', codigo], { encoding: 'utf8' });

/* ── Os dados: um mês de pedidos de uma lanchonete ───────────────────────── */
const COLUNAS = [
  { titulo: 'Nº', tipo: 'inteiro' }, { titulo: 'Feito em', tipo: 'datahora' }, { titulo: 'Dia', tipo: 'data' },
  { titulo: 'Cliente', tipo: 'texto' }, { titulo: 'Bairro', tipo: 'texto' }, { titulo: 'Tipo', tipo: 'texto' },
  { titulo: 'Pagamento', tipo: 'texto' }, { titulo: 'Situação', tipo: 'texto' }, { titulo: 'Itens', tipo: 'inteiro' },
  { titulo: 'Taxa', tipo: 'dinheiro' }, { titulo: 'Desconto', tipo: 'dinheiro' }, { titulo: 'Total', tipo: 'dinheiro' },
];
const NOMES = ['Ana Paula', 'João Conceição', 'Bia; a do 12', 'Caio "Bigode"', '=HYPERLINK("http://x","clique")', 'Zé'];
const LINHAS = [];
for(let i = 1; i <= 90; i++){
  const d = String(1 + (i % 28)).padStart(2, '0');
  LINHAS.push([i, `2026-03-${d} 1${i % 10}:0${i % 6}`, `2026-03-${d}`, NOMES[i % NOMES.length],
    i % 3 ? 'São José' : 'Centro', i % 2 ? 'entrega' : 'retirada', 'Pix', i % 9 ? 'entregue' : 'cancelado',
    1 + (i % 4), i % 2 ? 5 : 0, i % 7 ? null : 2.5, i === 1 ? 1234.5 : 20 + i * 0.75]);
}
LINHAS.push([91, '2026-03-30 21:15', '2026-03-30', 'Uma cliente com um nome muito comprido que não cabe na coluna de jeito nenhum mesmo',
  'Vila Nova Conceição do Norte', 'entrega', 'Cartão de crédito', 'entregue', 3, 7, null, 88.9]);

/* ══════════════════════════════════════════════════════════════════════════ */
secao('1. Os formatos para ler');
igual('dinheiro com milhar e centavos', X.paraLer(1234.5, 'dinheiro'), 'R$ 1.234,50');
igual('dinheiro negativo', X.paraLer(-3, 'dinheiro'), 'R$ -3,00');
igual('data', X.paraLer('2026-03-10', 'data'), '10/03/2026');
igual('data e hora', X.paraLer('2026-03-10 18:05', 'datahora'), '10/03/2026 18:05');
igual('vazio fica vazio', [X.paraLer(null, 'dinheiro'), X.paraLer('', 'texto')], ['', '']);
igual('nome de arquivo sem acento', X.nomeDeArquivo('Relatório de março: Paivas'), 'relatorio-de-marco-paivas');

/* ══════════════════════════════════════════════════════════════════════════ */
secao('2. CSV');
const csv = (await bytesDe(X.csv(COLUNAS, LINHAS))).toString('utf8');
fs.writeFileSync(path.join(PASTA, 'pedidos.csv'), csv);
verdade('começa com o BOM (o Excel lê os acentos)', csv.charCodeAt(0) === 0xFEFF);
const linhasCsv = csv.slice(1).split('\r\n');
igual('uma linha por pedido, mais o cabeçalho, com CRLF', linhasCsv.length - 1, LINHAS.length + 1);
igual('cabeçalho separado por ponto e vírgula',
  linhasCsv[0], 'Nº;Feito em;Dia;Cliente;Bairro;Tipo;Pagamento;Situação;Itens;Taxa;Desconto;Total');
igual('o pedido 1: data brasileira, dinheiro com vírgula e sem milhar',
  linhasCsv[1], '1;02/03/2026 11:01;02/03/2026;João Conceição;São José;entrega;Pix;entregue;2;5,00;;1234,50');
verdade('o ponto e vírgula dentro do nome vai entre aspas', csv.includes(';"Bia; a do 12";'));
verdade('as aspas dentro do nome são dobradas', csv.includes(';"Caio ""Bigode""";'));
verdade('o nome "=HYPERLINK(...)" não vira fórmula', csv.includes(`;"'=HYPERLINK(""http://x"",""clique"")";`),
  linhasCsv.find(l => l.includes('HYPERLINK')));

/* ══════════════════════════════════════════════════════════════════════════ */
secao('3. Excel (.xlsx)');
const xlsx = await bytesDe(X.xlsx([
  { nome: 'Pedidos', topo: ['Pedidos de março', 'Paivas Burgers · 01/03/2026 a 31/03/2026'], colunas: COLUNAS, linhas: LINHAS },
  { nome: 'Itens', colunas: [{ titulo: 'Produto', tipo: 'texto' }, { titulo: 'Qtd', tipo: 'inteiro' }, { titulo: 'Valor', tipo: 'dinheiro' }],
    linhas: [['X-Burger', 12, 240], ['Açaí 500 ml', 3, 57]] },
]));
const ARQ_XLSX = path.join(PASTA, 'pedidos.xlsx');
fs.writeFileSync(ARQ_XLSX, xlsx);

// O zip, lido à mão: o diretório central, cada parte e o CRC dela.
function lerZip(b){
  const fim = b.lastIndexOf(Buffer.from([0x50, 0x4b, 0x05, 0x06]));
  const n = b.readUInt16LE(fim + 10), inicio = b.readUInt32LE(fim + 16);
  const partes = {};
  let p = inicio, crcsBatem = true;
  for(let i = 0; i < n; i++){
    if(b.readUInt32LE(p) !== 0x02014b50) throw new Error('diretório central torto');
    const crc = b.readUInt32LE(p + 16), tam = b.readUInt32LE(p + 20), nl = b.readUInt16LE(p + 28);
    const extra = b.readUInt16LE(p + 30), coment = b.readUInt16LE(p + 32), loc = b.readUInt32LE(p + 42);
    const nome = b.slice(p + 46, p + 46 + nl).toString('utf8');
    if(b.readUInt32LE(loc) !== 0x04034b50) throw new Error('parte local torta: ' + nome);
    const ini = loc + 30 + b.readUInt16LE(loc + 26) + b.readUInt16LE(loc + 28);
    const dados = b.slice(ini, ini + tam);
    if(zlib.crc32(dados) !== crc) crcsBatem = false;
    partes[nome] = dados.toString('utf8');
    p += 46 + nl + extra + coment;
  }
  return { partes, crcsBatem };
}
let zipLido = null;
try { zipLido = lerZip(xlsx); ok('o zip abre: diretório central e partes no lugar'); }
catch(e){ nao('o zip abre', e.message); }
if(zipLido){
  verdade('o CRC de cada parte confere', zipLido.crcsBatem);
  igual('as partes de uma planilha', Object.keys(zipLido.partes).sort(), ['[Content_Types].xml', '_rels/.rels',
    'xl/_rels/workbook.xml.rels', 'xl/styles.xml', 'xl/workbook.xml', 'xl/worksheets/sheet1.xml', 'xl/worksheets/sheet2.xml']);
  verdade('o nome "=HYPERLINK" vai como texto, nunca como fórmula',
    !/<f>/.test(zipLido.partes['xl/worksheets/sheet1.xml']));
}

if(PY){
  const r = JSON.parse(py(`
import json, openpyxl, datetime
wb = openpyxl.load_workbook(${JSON.stringify(ARQ_XLSX)})
ws = wb['Pedidos']
cab = [c.value for c in ws[4]]
c1 = ws['L5']; d1 = ws['B5']; d2 = ws['C5']
hyper = [c.value for c in ws['D'] if c.value and 'HYPERLINK' in str(c.value)][0]
print(json.dumps({
  'folhas': wb.sheetnames, 'titulo': ws['A1'].value, 'subtitulo': ws['A2'].value,
  'cab': cab, 'cabNegrito': ws['A4'].font.b,
  'total': c1.value, 'totalTipo': type(c1.value).__name__, 'totalFormato': c1.number_format,
  'feito': d1.value.isoformat() if isinstance(d1.value, datetime.datetime) else repr(d1.value), 'feitoFormato': d1.number_format,
  'dia': d2.value.isoformat() if isinstance(d2.value, datetime.datetime) else repr(d2.value),
  'n': ws['A5'].value, 'nTipo': type(ws['A5'].value).__name__,
  'vazio': ws['K5'].value, 'filtro': ws.auto_filter.ref, 'preso': ws.freeze_panes,
  'linhas': ws.max_row, 'hyper': hyper, 'hyperTipo': ws.cell(row=[c.row for c in ws['D'] if c.value and 'HYPERLINK' in str(c.value)][0], column=4).data_type,
  'itens': [[c.value for c in r] for r in wb['Itens'].iter_rows()], 'presoItens': wb['Itens'].freeze_panes,
  'larguraCliente': ws.column_dimensions['D'].width,
}, ensure_ascii=False))
`));
  igual('as duas folhas, com os nomes', r.folhas, ['Pedidos', 'Itens']);
  igual('o título e o período em cima', [r.titulo, r.subtitulo], ['Pedidos de março', 'Paivas Burgers · 01/03/2026 a 31/03/2026']);
  igual('o cabeçalho na linha 4, em negrito', [r.cab.slice(0, 4), r.cabNegrito], [['Nº', 'Feito em', 'Dia', 'Cliente'], true]);
  igual('o total é NÚMERO (soma no Excel), com formato de reais', [r.total, r.totalTipo, /R\$/.test(r.totalFormato)], [1234.5, 'float', true]);
  igual('a data e hora é data de verdade', [r.feito, r.feitoFormato], ['2026-03-02T11:01:00', 'dd/mm/yyyy\\ hh:mm']);
  igual('o dia também', r.dia, '2026-03-02T00:00:00');
  igual('o número do pedido é inteiro', [r.n, r.nTipo], [1, 'int']);
  igual('o vazio fica vazio (não zero)', r.vazio, null);
  igual('o filtro ligado no cabeçalho, até a última linha', r.filtro, `A4:L${4 + LINHAS.length}`);
  igual('a primeira linha da tabela presa ao rolar', r.preso, 'A5');
  igual('todas as linhas', r.linhas, 4 + LINHAS.length);
  igual('o "=HYPERLINK" fica texto', [r.hyper, r.hyperTipo], ['=HYPERLINK("http://x","clique")', 's']);
  igual('a folha Itens, sem título em cima', r.itens, [['Produto', 'Qtd', 'Valor'], ['X-Burger', 12, 240], ['Açaí 500 ml', 3, 57]]);
  igual('e com a primeira linha presa', r.presoItens, 'A2');
  verdade('a coluna Cliente larga o bastante para ler (e não infinita)', r.larguraCliente >= 20 && r.larguraCliente <= 60,
    String(r.larguraCliente));
} else pular('a planilha aberta pelo openpyxl');

if(SOFFICE){
  const saida = path.join(PASTA, 'lo');
  fs.mkdirSync(saida, { recursive: true });
  spawnSync('soffice', ['--headless', '--convert-to', 'csv:Text - txt - csv (StarCalc):59,34,76,1', '--outdir', saida, ARQ_XLSX],
    { encoding: 'utf8', timeout: 90000, env: { ...process.env, HOME: PASTA } });
  const conv = path.join(saida, 'pedidos.csv');
  const texto = fs.existsSync(conv) ? fs.readFileSync(conv, 'utf8') : '';
  verdade('o LibreOffice abre a planilha', /Pedidos de março/.test(texto) && /João Conceição/.test(texto), texto.slice(0, 200));
  verdade('e lê o dinheiro como dinheiro', /R\$ 1[.,]?234[.,]50/.test(texto), (texto.split('\n')[4] || ''));
} else pular('a planilha aberta pelo LibreOffice');

/* ══════════════════════════════════════════════════════════════════════════ */
secao('4. PDF');
const pdf = await bytesDe(X.pdf({
  titulo: 'Relatório de pedidos', linhasTopo: ['Paivas Burgers · 01/03/2026 a 31/03/2026', 'Filtro: só entregas · Pix'],
  secoes: [
    { titulo: 'Resumo', colunas: [{ titulo: 'O quê', tipo: 'texto' }, { titulo: 'Valor', tipo: 'dinheiro' }],
      linhas: [['Vendido', 4321.9], ['Ticket médio', 47.5]] },
    { titulo: 'Pedido a pedido', nota: 'Pedidos cancelados aparecem, mas não somam no vendido.',
      colunas: COLUNAS, linhas: LINHAS, total: [null, null, null, 'Total', null, null, null, null, 250, 230, 32.5, 9999.99] },
  ],
  rodape: 'PediHub · Paivas Burgers',
}));
const ARQ_PDF = path.join(PASTA, 'pedidos.pdf');
fs.writeFileSync(ARQ_PDF, pdf);
const bruto = pdf.toString('latin1');
verdade('começa como PDF e termina com %%EOF', bruto.startsWith('%PDF-1.4') && bruto.trimEnd().endsWith('%%EOF'));
// Cada endereço do índice (xref) cai exatamente no começo do objeto.
const xref = Number(/startxref\n(\d+)/.exec(bruto)[1]);
const ent = bruto.slice(xref).split('\n').slice(3).filter(l => / 00000 n $/.test(l)).map(l => Number(l.slice(0, 10)));
verdade('o índice interno aponta para cada objeto', ent.length > 5 && ent.every((p, i) => bruto.startsWith(`${i + 1} 0 obj`, p)),
  `${ent.length} entradas`);
const pags = Number(/\/Type \/Pages \/Kids \[[^\]]*\] \/Count (\d+)/.exec(bruto)[1]);
verdade('a lista longa quebra em mais de uma página', pags >= 3, String(pags));
verdade('com 12 colunas, a folha deita (paisagem)', /\/MediaBox \[0 0 842 595\]/.test(bruto));

if(PDFTOTEXT){
  const txt = execFileSync('pdftotext', ['-layout', ARQ_PDF, '-'], { encoding: 'utf8' });
  const paginas = txt.split('\f');
  verdade('o título com acento', /Relatório de pedidos/.test(paginas[0]));
  verdade('o filtro escrito em cima', /Filtro: só entregas · Pix/.test(paginas[0]));
  verdade('dinheiro em reais', /R\$ 1\.234,50/.test(txt) && /R\$ 4\.321,90/.test(txt));
  verdade('acentos no meio da tabela', /João Conceição/.test(txt) && /São José/.test(txt));
  verdade('o cabeçalho da tabela repete na página 2', /Cliente/.test(paginas[1]) && /Pagamento/.test(paginas[1]));
  verdade(`"página 1 de ${pags}" no rodapé`, new RegExp(`página 1 de ${pags}`).test(paginas[0]) &&
    new RegExp(`página ${pags} de ${pags}`).test(paginas[pags - 1]));
  verdade('o nome comprido é cortado com reticências, sem invadir a coluna do lado',
    /Uma cliente com um nome.*…/.test(txt) && !/de jeito nenhum mesmo/.test(txt));
  verdade('a linha de total no fim', /Total.*R\$ 9\.999,99/.test(paginas[pags - 1]));
  verdade('a nota da seção', /cancelados aparecem, mas não somam/.test(txt));
} else pular('o texto do PDF pelo pdftotext');

if(PY){
  const r = JSON.parse(py(`
import json, pypdf
r = pypdf.PdfReader(${JSON.stringify(ARQ_PDF)})
print(json.dumps({'n': len(r.pages), 'titulo': r.metadata.title, 'p1': r.pages[0].extract_text()[:400],
  'larg': float(r.pages[0].mediabox.width)}, ensure_ascii=False))
`));
  igual('o pypdf conta as mesmas páginas', r.n, pags);
  igual('o título do documento', r.titulo, 'Relatório de pedidos');
  verdade('e lê o texto da primeira página', /Resumo/.test(r.p1) && /Vendido/.test(r.p1), r.p1.slice(0, 120));
} else pular('o PDF aberto pelo pypdf');

// Pouca coluna: a folha fica em pé.
const empe = (await bytesDe(X.pdf({ titulo: 'Clientes', secoes: [{ colunas: COLUNAS.slice(0, 5), linhas: LINHAS.slice(0, 3) }] }))).toString('latin1');
verdade('com poucas colunas, a folha fica em pé', /\/MediaBox \[0 0 595 842\]/.test(empe));
const vazio = (await bytesDe(X.pdf({ titulo: 'Nada', secoes: [{ colunas: COLUNAS.slice(0, 3), linhas: [] }] })));
fs.writeFileSync(path.join(PASTA, 'vazio.pdf'), vazio);
if(PDFTOTEXT){
  verdade('sem nenhuma linha, diz "Nada neste período."',
    /Nada neste período\./.test(execFileSync('pdftotext', [path.join(PASTA, 'vazio.pdf'), '-'], { encoding: 'utf8' })));
}

secao('5. A coluna que mistura tipos (o "Valor" do resumo)');
const MIX_COL = [{ titulo: 'Indicador', tipo: 'texto' }, { titulo: 'Valor', tipo: 'auto' }];
const MIX = [['Vendido', { v: 1234.5, tipo: 'dinheiro' }], ['Pedidos', { v: 31, tipo: 'inteiro' }], ['Variação', '+12%']];
igual('na tela: cada célula no seu formato', MIX.map(l => X.paraLer(l[1], 'auto')), ['R$ 1.234,50', '31', '+12%']);
const mixCsv = (await bytesDe(X.csv(MIX_COL, MIX))).toString('utf8').slice(1).split('\r\n');
igual('no CSV também', mixCsv.slice(1, 4), ['Vendido;1234,50', 'Pedidos;31', 'Variação;+12%']);
const ARQ_MIX = path.join(PASTA, 'mix.xlsx');
fs.writeFileSync(ARQ_MIX, await bytesDe(X.xlsx([{ nome: 'Resumo', colunas: MIX_COL, linhas: MIX }])));
if(PY){
  const r = JSON.parse(py(`
import json, openpyxl
ws = openpyxl.load_workbook(${JSON.stringify(ARQ_MIX)})['Resumo']
print(json.dumps([[ws['B2'].value, ws['B2'].number_format], [ws['B3'].value], [ws['B4'].value]]))
`));
  igual('no Excel, o dinheiro é número em reais e o texto fica texto',
    [r[0][0], /R\$/.test(r[0][1]), r[1][0], r[2][0]], [1234.5, true, 31, '+12%']);
} else pular('a coluna mista no openpyxl');

console.log(`\n  arquivos em ${PASTA}`);
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam${pulou ? `, ${pulou} pulados` : ''}`);
process.exit(falhou ? 1 : 0);
