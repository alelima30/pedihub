/* ===========================================================================
   PediHub — exportar em PDF, Excel e CSV

   "No relatório precisamos conseguir filtrar e exportar como eu quiser, em
   PDF ou planilha. Clientes também." Os três formatos saem daqui, montados
   no próprio navegador, sem biblioteca de fora e sem mandar nada a servidor
   nenhum: a lista que o dono filtrou vira o arquivo, e só.

     · PDF: para imprimir, mandar ao contador, guardar. Tabela com cabeçalho
       repetido em cada página, números à direita, "página 1 de 3".
     · Excel (.xlsx): para mexer. Cada coluna com o seu tipo (o dinheiro é
       número de verdade, a data é data), filtro ligado no cabeçalho e a
       primeira linha presa. Abre no Excel, no Google Planilhas e no
       LibreOffice.
     · CSV: o formato que todo sistema importa (contador, outro programa).
       Separado por ponto e vírgula e com vírgula nos centavos, que é como o
       Excel brasileiro lê sem perguntar nada.

   O que as telas passam: colunas e linhas.
     colunas: [{ titulo, tipo, largura? }]
       tipo: 'texto' | 'inteiro' | 'numero' | 'dinheiro' | 'data' | 'datahora'
       ('data' = 'AAAA-MM-DD'; 'datahora' = 'AAAA-MM-DD HH:MM', já no fuso da casa)
     linhas: [[valor, ...]]   (null/'' = vazio)
   =========================================================================== */
(function(global){
  'use strict';

  /* ── Formatos para ler (PDF e a tela) ─────────────────────────────────── */
  const milhar = (n, casas) => {
    const neg = n < 0; n = Math.abs(n);
    const [i, d] = n.toFixed(casas).split('.');
    const inteiro = i.replace(/\B(?=(\d{3})+(?!\d))/g, '.');
    return (neg ? '-' : '') + inteiro + (d ? ',' + d : '');
  };
  const dataBr = v => { const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(v || '')); return m ? `${m[3]}/${m[2]}/${m[1]}` : String(v || ''); };
  const horaDe = v => { const m = /[T ](\d{2}):(\d{2})/.exec(String(v || '')); return m ? `${m[1]}:${m[2]}` : ''; };
  const vazio = v => v == null || v === '' || (typeof v === 'number' && !isFinite(v));
  const numero = v => typeof v === 'number' ? v : Number(String(v).replace(/\./g, '').replace(',', '.'));

  /* Uma célula pode trazer o próprio tipo: { v: 1234.5, tipo: 'dinheiro' }.
     É o caso da coluna "Valor" do resumo, que mistura dinheiro, contagem e
     texto; a coluna dela é do tipo 'auto' (à direita, sem cortar). */
  const celula = (v, tipo) => (v && typeof v === 'object' && !Array.isArray(v) && 'v' in v)
    ? [v.v, v.tipo || 'texto'] : [v, tipo === 'auto' || !tipo ? 'texto' : tipo];

  function paraLer(v, tipo){
    [v, tipo] = celula(v, tipo);
    if(vazio(v)) return '';
    switch(tipo){
      case 'dinheiro': return 'R$ ' + milhar(numero(v), 2);
      case 'inteiro':  return milhar(Math.round(numero(v)), 0);
      case 'numero':   { const n = numero(v); return milhar(n, Number.isInteger(n) ? 0 : 2); }
      case 'data':     return dataBr(v);
      case 'datahora': return (dataBr(v) + ' ' + horaDe(v)).trim();
      default:         return String(v);
    }
  }

  /* ── Baixar ───────────────────────────────────────────────────────────── */
  function baixar(blob, nome){
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url; a.download = nome; a.rel = 'noopener';
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 60000);
  }

  // Nome de arquivo sem acento nem espaço: "Relatório de março" → "relatorio-de-marco".
  function nomeDeArquivo(t){
    return String(t || 'pedihub').normalize('NFD').replace(/[̀-ͯ]/g, '')
      .toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 80) || 'pedihub';
  }

  /* ══════════════════════════════════════════════════════════════════════
     CSV
     ══════════════════════════════════════════════════════════════════════ */
  function celulaCsv(v, tipo){
    [v, tipo] = celula(v, tipo);
    if(vazio(v)) return '';
    let t;
    switch(tipo){
      case 'dinheiro': t = numero(v).toFixed(2).replace('.', ','); break;
      case 'inteiro':  t = String(Math.round(numero(v))); break;
      case 'numero':   { const n = numero(v); t = (Number.isInteger(n) ? String(n) : n.toFixed(2)).replace('.', ','); break; }
      case 'data':     t = dataBr(v); break;
      case 'datahora': t = (dataBr(v) + ' ' + horaDe(v)).trim(); break;
      default:         t = String(v);
    }
    // Começar com = + - @ faria a planilha ler como fórmula: um nome de
    // cliente "=HYPERLINK(...)" viraria link. O apóstrofo desarma.
    // ("+12%" e "-3" são número, não fórmula: passam como estão.)
    if(tipo === 'texto' || !tipo){ if(/^[=+\-@\t\r]/.test(t) && !/^[+-]?\d[\d.,]*%?$/.test(t)) t = "'" + t; }
    return /[;"\r\n]/.test(t) ? '"' + t.replace(/"/g, '""') + '"' : t;
  }
  function csv(colunas, linhas){
    const tipos = colunas.map(c => c.tipo || 'texto');
    const out = [colunas.map(c => celulaCsv(c.titulo, 'texto')).join(';')];
    for(const l of linhas) out.push(l.map((v, i) => celulaCsv(v, tipos[i])).join(';'));
    return new Blob(['﻿' + out.join('\r\n') + '\r\n'], { type: 'text/csv;charset=utf-8' });
  }

  /* ══════════════════════════════════════════════════════════════════════
     EXCEL (.xlsx)
     Um .xlsx é um zip de XMLs. O zip aqui é "guardado" (sem compressão),
     que todo leitor aceita, e o CRC32 é o de sempre.
     ══════════════════════════════════════════════════════════════════════ */
  const TABELA_CRC = (() => {
    const t = new Uint32Array(256);
    for(let n = 0; n < 256; n++){ let c = n; for(let k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1; t[n] = c >>> 0; }
    return t;
  })();
  function crc32(bytes){
    let c = 0xFFFFFFFF;
    for(let i = 0; i < bytes.length; i++) c = TABELA_CRC[(c ^ bytes[i]) & 0xFF] ^ (c >>> 8);
    return (c ^ 0xFFFFFFFF) >>> 0;
  }
  function zip(arquivos){   // [{ nome, texto }] → partes para o Blob
    const enc = new TextEncoder();
    const u16 = v => [v & 0xFF, (v >>> 8) & 0xFF];
    const u32 = v => [v & 0xFF, (v >>> 8) & 0xFF, (v >>> 16) & 0xFF, (v >>> 24) & 0xFF];
    // Data fixa (1/1/2026 00:00): o mesmo conteúdo dá sempre o mesmo arquivo.
    const hora = 0, dia = ((2026 - 1980) << 9) | (1 << 5) | 1;
    const locais = [], centrais = [];
    let pos = 0, tamCentral = 0;
    for(const a of arquivos){
      const nome = enc.encode(a.nome), dados = enc.encode(a.texto), crc = crc32(dados);
      // 0x0800: o nome vai em UTF-8.
      const cab = new Uint8Array([].concat(u32(0x04034b50), u16(20), u16(0x0800), u16(0), u16(hora), u16(dia),
        u32(crc), u32(dados.length), u32(dados.length), u16(nome.length), u16(0)));
      const cen = new Uint8Array([].concat(u32(0x02014b50), u16(20), u16(20), u16(0x0800), u16(0), u16(hora), u16(dia),
        u32(crc), u32(dados.length), u32(dados.length), u16(nome.length), u16(0), u16(0), u16(0), u16(0),
        u32(0), u32(pos)));
      locais.push(cab, nome, dados);
      centrais.push(cen, nome);
      pos += cab.length + nome.length + dados.length;
      tamCentral += cen.length + nome.length;
    }
    const n = arquivos.length;
    const fimCentral = new Uint8Array([].concat(u32(0x06054b50), u16(0), u16(0), u16(n), u16(n),
      u32(tamCentral), u32(pos), u16(0)));
    return locais.concat(centrais, [fimCentral]);
  }

  const xml = t => String(t).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, '');
  const letraCol = i => { let s = ''; i++; while(i > 0){ const r = (i - 1) % 26; s = String.fromCharCode(65 + r) + s; i = Math.floor((i - 1) / 26); } return s; };
  // Data do Excel: dias desde 30/12/1899, com a hora como fração.
  function serial(v, comHora){
    const m = /^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2}))?/.exec(String(v || ''));
    if(!m) return null;
    const dias = Date.UTC(+m[1], +m[2] - 1, +m[3]) / 86400000 + 25569;
    return comHora && m[4] ? dias + (+m[4] * 60 + +m[5]) / 1440 : dias;
  }
  // Estilos: 0 normal · 1 cabeçalho · 2 dinheiro · 3 inteiro · 4 data · 5 data e hora · 6 número · 7 título
  const ESTILO = { texto: 0, dinheiro: 2, inteiro: 3, data: 4, datahora: 5, numero: 6 };
  const ESTILOS_XML = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    + '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
    + '<numFmts count="3"><numFmt numFmtId="164" formatCode="&quot;R$&quot;\\ #,##0.00"/>'
    + '<numFmt numFmtId="165" formatCode="dd/mm/yyyy"/><numFmt numFmtId="166" formatCode="dd/mm/yyyy\\ hh:mm"/></numFmts>'
    + '<fonts count="3"><font><sz val="11"/><name val="Calibri"/></font>'
    + '<font><b/><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="14"/><name val="Calibri"/></font></fonts>'
    + '<fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>'
    + '<fill><patternFill patternType="solid"><fgColor rgb="FFFDEBD9"/><bgColor indexed="64"/></patternFill></fill></fills>'
    + '<borders count="2"><border><left/><right/><top/><bottom/><diagonal/></border>'
    + '<border><left/><right/><top/><bottom style="thin"><color rgb="FFD9CDBF"/></bottom><diagonal/></border></borders>'
    + '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
    + '<cellXfs count="8">'
    + '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
    + '<xf numFmtId="0" fontId="1" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1"/>'
    + '<xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>'
    + '<xf numFmtId="3" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>'
    + '<xf numFmtId="165" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>'
    + '<xf numFmtId="166" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>'
    + '<xf numFmtId="4" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>'
    + '<xf numFmtId="0" fontId="2" fillId="0" borderId="0" xfId="0" applyFont="1"/>'
    + '</cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>';

  function celulaXlsx(ref, v, tipo){
    [v, tipo] = celula(v, tipo);
    if(vazio(v)) return '';
    const s = ESTILO[tipo] || 0;
    if(tipo === 'dinheiro' || tipo === 'inteiro' || tipo === 'numero'){
      const n = numero(v);
      if(isFinite(n)) return `<c r="${ref}" s="${s}"><v>${tipo === 'inteiro' ? Math.round(n) : n}</v></c>`;
    }
    if(tipo === 'data' || tipo === 'datahora'){
      const d = serial(v, tipo === 'datahora');
      if(d != null) return `<c r="${ref}" s="${s}"><v>${d}</v></c>`;
    }
    return `<c r="${ref}" t="inlineStr"><is><t xml:space="preserve">${xml(v)}</t></is></c>`;
  }
  function larguraDe(c, linhas, i){
    if(c.largura) return c.largura;
    let m = String(c.titulo || '').length;
    for(let k = 0; k < Math.min(linhas.length, 300); k++) m = Math.max(m, paraLer(linhas[k][i], c.tipo).length);
    return Math.max(8, Math.min(60, m + 2));
  }
  function folhaXml(f){
    const cols = f.colunas, tipos = cols.map(c => c.tipo || 'texto');
    const topo = (f.topo || []).filter(Boolean);       // linhas de título acima da tabela
    const linhasXml = [];
    let r = 1;
    topo.forEach((t, k) => {
      linhasXml.push(`<row r="${r}"><c r="A${r}" t="inlineStr"${k === 0 ? ' s="7"' : ''}><is><t xml:space="preserve">${xml(t)}</t></is></c></row>`);
      r++;
    });
    if(topo.length) r++;                               // uma linha em branco
    const cab = r;
    linhasXml.push(`<row r="${r}">` + cols.map((c, i) =>
      `<c r="${letraCol(i)}${r}" t="inlineStr" s="1"><is><t xml:space="preserve">${xml(c.titulo)}</t></is></c>`).join('') + '</row>');
    r++;
    for(const l of f.linhas){
      linhasXml.push(`<row r="${r}">` + l.map((v, i) => celulaXlsx(letraCol(i) + r, v, tipos[i])).join('') + '</row>');
      r++;
    }
    const ultima = Math.max(cab, r - 1), ultCol = letraCol(Math.max(0, cols.length - 1));
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      + '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
      + 'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
      + `<sheetViews><sheetView workbookViewId="0"><pane ySplit="${cab}" topLeftCell="A${cab + 1}" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>`
      + '<cols>' + cols.map((c, i) => `<col min="${i + 1}" max="${i + 1}" width="${larguraDe(c, f.linhas, i)}" customWidth="1"/>`).join('') + '</cols>'
      + '<sheetData>' + linhasXml.join('') + '</sheetData>'
      + (cols.length ? `<autoFilter ref="A${cab}:${ultCol}${ultima}"/>` : '')
      + '</worksheet>';
  }
  function nomeDeFolha(t, usados){
    let n = String(t || 'Planilha').replace(/[\[\]:*?\/\\]/g, ' ').trim().slice(0, 31) || 'Planilha';
    let k = 2; const base = n;
    while(usados.has(n.toLowerCase())){ n = (base.slice(0, 28) + ' ' + k++).slice(0, 31); }
    usados.add(n.toLowerCase());
    return n;
  }
  function xlsx(folhas){   // [{ nome, topo?, colunas, linhas }]
    const usados = new Set();
    const nomes = folhas.map(f => nomeDeFolha(f.nome, usados));
    const arquivos = [
      { nome: '[Content_Types].xml', texto: '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        + '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        + '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        + '<Default Extension="xml" ContentType="application/xml"/>'
        + '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        + '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
        + folhas.map((f, i) => `<Override PartName="/xl/worksheets/sheet${i + 1}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>`).join('')
        + '</Types>' },
      { nome: '_rels/.rels', texto: '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        + '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        + '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
        + '</Relationships>' },
      { nome: 'xl/workbook.xml', texto: '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        + '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        + '<sheets>' + nomes.map((n, i) => `<sheet name="${xml(n)}" sheetId="${i + 1}" r:id="rId${i + 1}"/>`).join('') + '</sheets>'
        + '<definedNames>' + folhas.map((f, i) => {
            if(!f.colunas.length) return '';
            const cab = (f.topo || []).filter(Boolean).length ? (f.topo || []).filter(Boolean).length + 2 : 1;
            const fim = cab + f.linhas.length;
            return `<definedName name="_xlnm._FilterDatabase" localSheetId="${i}" hidden="1">'${xml(n2(nomes[i]))}'!$A$${cab}:$${letraCol(f.colunas.length - 1)}$${fim}</definedName>`;
          }).join('') + '</definedNames>'
        + '</workbook>' },
      { nome: 'xl/_rels/workbook.xml.rels', texto: '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        + '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        + folhas.map((f, i) => `<Relationship Id="rId${i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet${i + 1}.xml"/>`).join('')
        + `<Relationship Id="rId${folhas.length + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>`
        + '</Relationships>' },
      { nome: 'xl/styles.xml', texto: ESTILOS_XML },
    ].concat(folhas.map((f, i) => ({ nome: `xl/worksheets/sheet${i + 1}.xml`, texto: folhaXml(f) })));
    return new Blob(zip(arquivos), { type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' });
  }
  const n2 = n => n.replace(/'/g, "''");   // nome de folha entre aspas simples, na referência

  /* ══════════════════════════════════════════════════════════════════════
     PDF
     Helvetica (a letra que todo leitor de PDF já tem), na codificação
     WinAnsi, que cobre os acentos do português. A largura de cada letra vem
     da tabela da própria fonte, para a coluna caber sem estourar.
     ══════════════════════════════════════════════════════════════════════ */
  // Larguras (milésimos do corpo) da Helvetica e da Helvetica-Bold, de " " a "~".
  const LARG = ('278,278,355,556,556,889,667,191,333,333,389,584,278,333,278,278,556,556,556,556,556,556,556,556,556,556,'
    + '278,278,584,584,584,556,1015,667,667,722,722,667,611,778,722,278,500,667,556,833,722,778,667,778,722,667,611,722,'
    + '667,944,667,667,611,278,278,278,469,556,333,556,556,500,556,556,278,556,556,222,222,500,222,833,556,556,556,556,'
    + '333,500,278,556,500,722,500,500,500,334,260,334,584').split(',').map(Number);
  const LARG_B = ('278,333,474,556,556,889,722,238,333,333,389,584,278,333,278,278,556,556,556,556,556,556,556,556,556,556,'
    + '333,333,584,584,584,611,975,722,722,722,722,667,611,778,722,278,556,722,611,833,722,778,667,778,722,667,611,722,'
    + '667,944,667,667,611,333,278,333,584,556,333,556,611,556,611,556,333,611,611,278,278,556,278,889,611,611,611,611,'
    + '389,556,333,611,556,778,556,556,500,389,280,389,584').split(',').map(Number);
  const EXTRA = { '·': 278, '•': 350, '–': 556, '—': 1000, '…': 1000, 'º': 365, 'ª': 370, '°': 400, '€': 556,
                  '‘': 222, '’': 222, '“': 333, '”': 333, '×': 584 };
  function largLetra(ch, negrito){
    const c = ch.charCodeAt(0);
    if(c >= 32 && c <= 126) return (negrito ? LARG_B : LARG)[c - 32];
    if(EXTRA[ch] != null) return EXTRA[ch];
    const base = ch.normalize('NFD')[0];            // "ã" mede como "a"
    const b = base.charCodeAt(0);
    if(base !== ch && b >= 32 && b <= 126) return (negrito ? LARG_B : LARG)[b - 32];
    return 556;
  }
  const largTexto = (t, corpo, negrito) => { let w = 0; for(const ch of String(t)) w += largLetra(ch, negrito); return w * corpo / 1000; };

  const WIN = { '€':0x80, '‚':0x82, 'ƒ':0x83, '„':0x84, '…':0x85, '†':0x86, '‡':0x87, 'ˆ':0x88, '‰':0x89, 'Š':0x8A, '‹':0x8B,
    'Œ':0x8C, 'Ž':0x8E, '‘':0x91, '’':0x92, '“':0x93, '”':0x94, '•':0x95, '–':0x96, '—':0x97, '˜':0x98, '™':0x99,
    'š':0x9A, '›':0x9B, 'œ':0x9C, 'ž':0x9E, 'Ÿ':0x9F };
  function winAnsi(t){
    let s = '';
    for(const ch of String(t)){
      const c = ch.codePointAt(0);
      let b;
      if(c < 128) b = c;
      else if(WIN[ch] != null) b = WIN[ch];
      else if(c >= 160 && c <= 255) b = c;
      else { const base = ch.normalize('NFD')[0]; b = base.charCodeAt(0) < 128 ? base.charCodeAt(0) : 63; }
      if(b === 40 || b === 41 || b === 92) s += '\\' + String.fromCharCode(b);
      else if(b < 32) s += ' ';
      else s += String.fromCharCode(b);
    }
    return s;
  }
  // Corta o texto para caber em `max` pontos, com reticências.
  function caber(t, corpo, negrito, max){
    t = String(t);
    if(largTexto(t, corpo, negrito) <= max) return t;
    const ret = largTexto('…', corpo, negrito);
    let w = 0, out = '';
    for(const ch of t){
      const l = largLetra(ch, negrito) * corpo / 1000;
      if(w + l + ret > max) break;
      w += l; out += ch;
    }
    return out.replace(/\s+$/, '') + '…';
  }
  // Quebra em linhas de até `max` pontos (para os textos de cima e as notas).
  function quebrar(t, corpo, negrito, max){
    const linhas = []; let atual = '';
    for(const p of String(t).split(/\s+/)){
      const tent = atual ? atual + ' ' + p : p;
      if(largTexto(tent, corpo, negrito) <= max || !atual) atual = tent;
      else { linhas.push(atual); atual = p; }
    }
    if(atual) linhas.push(atual);
    return linhas.map(l => caber(l, corpo, negrito, max));
  }

  /* doc = { titulo, linhasTopo: [texto], secoes: [{ titulo?, nota?, colunas, linhas, total? }],
             paisagem?, rodape? }  (total: uma linha a mais, em negrito, no fim da tabela) */
  function pdf(doc){
    const temMuitas = (doc.secoes || []).some(s => (s.colunas || []).length > 7);
    const paisagem = doc.paisagem != null ? doc.paisagem : temMuitas;
    const LW = paisagem ? 842 : 595, LH = paisagem ? 595 : 842;
    const M = 36, UTIL = LW - 2 * M, CORPO = 8.5, LINHA = 14, CAB = 15;
    const paginas = [];
    let ops = null, y = 0;
    const cor = (r, g, b) => `${r} ${g} ${b}`;
    const texto = (t, x, yy, corpo, negrito, c) =>
      ops.push(`BT /${negrito ? 'F2' : 'F1'} ${corpo} Tf ${c || cor(0.11, 0.1, 0.09)} rg ${x.toFixed(2)} ${yy.toFixed(2)} Td (${winAnsi(t)}) Tj ET`);
    const caixa = (x, yy, w, h, c) => ops.push(`${c} rg ${x.toFixed(2)} ${yy.toFixed(2)} ${w.toFixed(2)} ${h.toFixed(2)} re f`);
    const traco = (x1, yy, x2, c) => ops.push(`${c} RG 0.5 w ${x1.toFixed(2)} ${yy.toFixed(2)} m ${x2.toFixed(2)} ${yy.toFixed(2)} l S`);
    const novaPagina = () => { ops = []; paginas.push(ops); y = LH - M; };
    const cabe = h => { if(y - h < M + 18){ novaPagina(); return false; } return true; };

    novaPagina();
    // O título e as linhas de cima (restaurante, período, filtros).
    for(const l of quebrar(doc.titulo || 'Relatório', 16, true, UTIL)){ texto(l, M, y - 16, 16, true); y -= 21; }
    for(const t of (doc.linhasTopo || []).filter(Boolean)){
      for(const l of quebrar(t, 9.5, false, UTIL)){ texto(l, M, y - 10, 9.5, false, cor(0.36, 0.33, 0.3)); y -= 13; }
    }
    y -= 6;
    traco(M, y, M + UTIL, cor(0.92, 0.35, 0.05));
    y -= 12;

    for(const s of (doc.secoes || [])){
      const cols = s.colunas || [], tipos = cols.map(c => c.tipo || 'texto');
      const dir = tipos.map(t => t === 'dinheiro' || t === 'inteiro' || t === 'numero' || t === 'auto');
      const txt = (s.linhas || []).map(l => l.map((v, i) => paraLer(v, tipos[i])));
      const tot = s.total ? s.total.map((v, i) => paraLer(v, tipos[i])) : null;
      // A largura de cada coluna: o que o conteúdo pede, dentro da folha.
      // Número, dinheiro e data nunca se cortam ("R$ 1.2…" não serve para
      // nada). Quem cede espaço é o texto, começando pelo mais largo: o nome
      // comprido de um cliente encolhe até todas caberem.
      const fixa = tipos.map(t => t !== 'texto');
      const nat = cols.map((c, i) => {
        let w = largTexto(c.titulo, CORPO, true);
        for(let k = 0; k < Math.min(txt.length, 400); k++) w = Math.max(w, largTexto(txt[k][i], CORPO, false));
        if(tot) w = Math.max(w, largTexto(tot[i], CORPO, true));
        return w + 10;
      });
      const minTexto = i => Math.min(nat[i], Math.max(40, largTexto(cols[i].titulo, CORPO, true) + 10));
      const somaCom = teto => nat.reduce((a, w, i) => a + (fixa[i] ? w : Math.max(minTexto(i), Math.min(w, teto))), 0);
      // Tabela pequena (o resumo, de duas colunas) não se estica a folha toda.
      const somaNat = nat.reduce((a, b) => a + b, 0);
      const TW = somaNat < UTIL * 0.6 ? UTIL * 0.6 : UTIL;
      let larg;
      if(somaNat <= TW){
        larg = nat.slice();
      } else if(somaCom(0) <= UTIL){
        let lo = 0, hi = Math.max(...nat);
        for(let k = 0; k < 40; k++){ const m = (lo + hi) / 2; if(somaCom(m) <= UTIL) lo = m; else hi = m; }
        larg = nat.map((w, i) => fixa[i] ? w : Math.max(minTexto(i), Math.min(w, lo)));
      } else {
        // Nem o texto no mínimo cabe: tudo encolhe por igual.
        const base = nat.map((w, i) => fixa[i] ? w : minTexto(i));
        const sb = base.reduce((a, b) => a + b, 0);
        larg = base.map(w => w * UTIL / sb);
      }
      // A sobra vai para as colunas de texto (ou para todas, se não houver).
      const sobra = TW - larg.reduce((a, b) => a + b, 0);
      if(sobra > 0.5){
        const quem = larg.map((w, i) => !fixa[i]);
        const alvo = quem.some(Boolean) ? quem : larg.map(() => true);
        const base = larg.reduce((a, w, i) => a + (alvo[i] ? w : 0), 0) || 1;
        larg = larg.map((w, i) => alvo[i] ? w + sobra * w / base : w);
      }

      const precisa = (s.titulo ? 20 : 0) + (s.nota ? 13 : 0) + CAB + LINHA * Math.min(2, Math.max(1, txt.length));
      cabe(precisa);
      if(s.titulo){ texto(s.titulo, M, y - 12, 12, true); y -= 19; }
      if(s.nota){ for(const l of quebrar(s.nota, 8.5, false, UTIL)){ texto(l, M, y - 9, 8.5, false, cor(0.4, 0.37, 0.34)); y -= 12; } y -= 2; }
      if(!cols.length) { y -= 6; continue; }

      const cabecalho = () => {
        caixa(M, y - CAB, TW, CAB, cor(0.99, 0.92, 0.85));
        let x = M;
        cols.forEach((c, i) => {
          const t = caber(c.titulo, CORPO, true, larg[i] - 8);
          const tx = dir[i] ? x + larg[i] - 4 - largTexto(t, CORPO, true) : x + 4;
          texto(t, tx, y - CAB + 4.5, CORPO, true);
          x += larg[i];
        });
        y -= CAB;
      };
      const linha = (cel, negrito, zebra) => {
        if(zebra) caixa(M, y - LINHA, TW, LINHA, cor(0.985, 0.975, 0.965));
        let x = M;
        cel.forEach((v, i) => {
          const t = caber(v, CORPO, negrito, larg[i] - 8);
          const tx = dir[i] ? x + larg[i] - 4 - largTexto(t, CORPO, negrito) : x + 4;
          texto(t, tx, y - LINHA + 4.5, CORPO, negrito);
          x += larg[i];
        });
        y -= LINHA;
        traco(M, y, M + TW, cor(0.9, 0.88, 0.85));
      };
      cabecalho();
      if(!txt.length){ texto('Nada neste período.', M + 4, y - LINHA + 4.5, CORPO, false, cor(0.45, 0.42, 0.4)); y -= LINHA; }
      txt.forEach((l, k) => {
        if(!cabe(LINHA)) cabecalho();               // página nova: o cabeçalho repete
        linha(l, false, k % 2 === 1);
      });
      if(tot){ if(!cabe(LINHA)) cabecalho(); linha(tot, true, false); }
      y -= 16;
    }

    // O rodapé, com o total de páginas (só se sabe agora).
    const rod = doc.rodape || 'PediHub';
    paginas.forEach((p, i) => {
      ops = p;
      const pag = `página ${i + 1} de ${paginas.length}`;
      texto(rod, M, M - 14, 7.5, false, cor(0.5, 0.47, 0.44));
      texto(pag, LW - M - largTexto(pag, 7.5, false), M - 14, 7.5, false, cor(0.5, 0.47, 0.44));
    });

    // Os objetos: catálogo, páginas, duas fontes, e cada página com o conteúdo.
    const objs = [];
    const add = o => { objs.push(o); return objs.length; };
    const catalogo = add(null), raizPag = add(null);
    const f1 = add('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>');
    const f2 = add('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>');
    const kids = [];
    for(const p of paginas){
      const corpo = p.join('\n');
      const cont = add(`<< /Length ${corpo.length} >>\nstream\n${corpo}\nendstream`);
      kids.push(add(`<< /Type /Page /Parent ${raizPag} 0 R /MediaBox [0 0 ${LW} ${LH}] `
        + `/Resources << /Font << /F1 ${f1} 0 R /F2 ${f2} 0 R >> >> /Contents ${cont} 0 R >>`));
    }
    objs[catalogo - 1] = `<< /Type /Catalog /Pages ${raizPag} 0 R >>`;
    objs[raizPag - 1] = `<< /Type /Pages /Kids [${kids.map(k => k + ' 0 R').join(' ')}] /Count ${kids.length} >>`;
    const info = add(`<< /Title (${winAnsi(doc.titulo || 'Relatório')}) /Producer (PediHub) >>`);

    let s = '%PDF-1.4\n%\xE2\xE3\xCF\xD3\n';
    const pos = [];
    objs.forEach((o, i) => { pos.push(s.length); s += `${i + 1} 0 obj\n${o}\nendobj\n`; });
    const xref = s.length;
    s += `xref\n0 ${objs.length + 1}\n0000000000 65535 f \n`
      + pos.map(p => String(p).padStart(10, '0') + ' 00000 n \n').join('')
      + `trailer\n<< /Size ${objs.length + 1} /Root ${catalogo} 0 R /Info ${info} 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
    const bytes = new Uint8Array(s.length);
    for(let i = 0; i < s.length; i++) bytes[i] = s.charCodeAt(i) & 0xFF;
    return new Blob([bytes], { type: 'application/pdf' });
  }

  global.Exportar = { csv, xlsx, pdf, baixar, nomeDeArquivo, paraLer };
})(typeof window !== 'undefined' ? window : globalThis);
