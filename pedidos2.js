/* ===========================================================================
   PediHub — Pedidos 2
   ---------------------------------------------------------------------------
   Uma segunda tela de pedidos, em quadro: os números do dia no alto e três
   colunas (Novos, Em preparo, Saiu para entrega). A tela "Pedidos" de sempre
   continua do jeito que está, e as duas convivem no menu.

   OS DADOS SÃO OS MESMOS. A lista é a `pedidosLista` que o `carregarPedidos()`
   lê do banco (pedidos_da_loja) a cada 20 segundos, para as duas telas. Esta
   tela não grava nada por conta própria: cada botão chama a MESMA função da
   tela original (mudarPedido, imprimirPedido, escolherTempoEntrega,
   alternarAlarme, abrirAcertoEntregadores…). Mudou aqui, a outra vê na hora;
   mudou lá, esta vê na próxima volta. Cancelar passa pela mesma regra (motivo
   obrigatório e senha do gerente depois de aceito), que o banco confere.

   A única leitura própria é a comparação com ontem nos números do alto: o
   mesmo pedidos_da_loja, com 48 horas, no máximo a cada 2 minutos. Só lê.

   SEM CONFLITO COM O RESTO: um objeto global só (P2), classes e ids com o
   prefixo p2-, e o estilo em pedidos2.css, preso em #tela-pedidos2 e em
   body.p2-ativo (a classe que só existe com esta tela aberta).
   =========================================================================== */
(function(global){
'use strict';

const P2 = {
  coluna: 'novos',       // no celular, a coluna à vista
  concluidos: false,     // "Ver todos os pedidos" aberto
  ontem: null,           // { salao, lista, em }: a leitura de 48 horas
  ontemBuscando: null,
  detalhe: null,         // o id do pedido aberto em "Ver detalhes"
  limparNovos: null,
};

/* ── Ícones desta tela (traço, herdam a cor do texto) ────────────────────── */
const IC = {
  sacola:   '<path d="M5.5 8h13l-1 12h-11l-1-12Z"/><path d="M9 8V6.5a3 3 0 0 1 6 0V8"/>',
  ok:       '<circle cx="12" cy="12" r="8.5"/><path d="m8.5 12.4 2.4 2.4 4.6-5"/>',
  chama:    '<path d="M12 3.5c.8 2.6 4.5 4.3 4.5 8.6a4.5 4.5 0 0 1-9 0c0-1.9.9-3.2 2-4.1.1 1.5.8 2.4 1.9 2.6-.4-2.4-.3-4.6.6-7.1Z"/>',
  moto:     '<circle cx="6" cy="16.5" r="2.6"/><circle cx="18" cy="16.5" r="2.6"/><path d="M8.6 16.5h5.9l2.2-5.5h-4.2L10.4 8H8"/><path d="M14.8 6.5h2.4l1.6 4.5"/>',
  relogio:  '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>',
  impressora:'<path d="M7 9V4.5h10V9"/><rect x="4" y="9" width="16" height="7" rx="2"/><path d="M7.5 13.5h9V20h-9z"/>',
  atualizar:'<path d="M19.5 12a7.5 7.5 0 1 1-2.2-5.3"/><path d="M19.5 4.5v4h-4"/>',
  ajuste:   '<path d="M4 7h9M17 7h3M4 17h3M11 17h9"/><circle cx="15" cy="7" r="2"/><circle cx="9" cy="17" r="2"/>',
  mais:     '<path d="M12 5v14M5 12h14"/>',
  suporte:  '<path d="M4.5 14v-2a7.5 7.5 0 0 1 15 0v2"/><rect x="3.5" y="13" width="4" height="6" rx="1.5"/><rect x="16.5" y="13" width="4" height="6" rx="1.5"/><path d="M18.5 19a3 3 0 0 1-3 3H13"/>',
  sobe:     '<path d="m4.5 15.5 5.5-5.5 3.5 3.5 6-6"/><path d="M15 7.5h4.5V12"/>',
  desce:    '<path d="m4.5 8.5 5.5 5.5 3.5-3.5 6 6"/><path d="M15 16.5h4.5V12"/>',
  seta:     '<path d="m9.5 6 6 6-6 6"/>',
  setaLonga:'<path d="M5 12h14M13.5 6.5 19 12l-5.5 5.5"/>',
  loja:     '<path d="M4.5 9.5 6 5h12l1.5 4.5"/><path d="M5.5 9.5V19h13V9.5"/><path d="M4.5 9.5h15"/><path d="M10 19v-4.5h4V19"/>',
  mesa:     '<path d="M3.5 9.5h17"/><path d="M6 9.5V19M18 9.5V19"/><path d="M9 13.5h6"/>',
  pessoa:   '<circle cx="12" cy="8" r="3.5"/><path d="M4.5 20a7.5 7.5 0 0 1 15 0"/>',
  bolo:     '<path d="M4.5 20h15v-7a2 2 0 0 0-2-2h-11a2 2 0 0 0-2 2v7Z"/><path d="M4.5 15c1.5 1.2 3 1.2 4.5 0s3-1.2 4.5 0 3 1.2 4.5 0 1.5-.6 1.5-.6"/><path d="M12 11V8"/><path d="M12 5.5c.7.6.7 1.4 0 2-.7-.6-.7-1.4 0-2Z"/>',
  alerta:   '<path d="M12 4 3 19.5h18L12 4Z"/><path d="M12 10v4.5M12 17.2v.3"/>',
  som:      '<path d="M4.5 9.5h3l4-3.5v12l-4-3.5h-3z"/><path d="M15.5 9a4 4 0 0 1 0 6M18 6.5a7.5 7.5 0 0 1 0 11"/>',
};
const ico = (k, cls) => '<svg class="p2-ic' + (cls ? ' ' + cls : '') + '" viewBox="0 0 24 24" fill="none" '
  + 'stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">'
  + IC[k] + '</svg>';

/* ── Pequenas contas ─────────────────────────────────────────────────────── */
const fusoDaCasa = () => (acharSalao(salaoAtual) || {}).fuso || 'America/Sao_Paulo';
const lista = () => Array.isArray(pedidosLista) ? pedidosLista : [];
const minutosDesde = iso => {
  const t = new Date(iso).getTime();
  return isNaN(t) ? null : Math.max(0, Math.floor((Date.now() - t) / 60000));
};
const tempoCurto = min => min == null ? '' : min < 1 ? 'menos de 1 min' : duracaoCurta(min);   // quanto durou
const haTempo = min => min == null ? '' : min < 1 ? 'agora' : 'há ' + duracaoCurta(min);         // quando foi
const plural = (n, um, varios) => n + ' ' + (n === 1 ? um : varios);

// Em qual coluna o pedido mora.
function colunaDo(p){
  if(p.status === 'recebido') return 'novos';
  if(p.status === 'em_preparo') return 'preparo';
  if(p.status === 'saiu' || p.status === 'pronto') return 'caminho';
  if(p.status === 'entregue' || p.status === 'cancelado') return 'fim';
  return '';   // aguardando o Pix online: ainda não é pedido para a cozinha
}

/* O próximo passo do pedido, com o nome certo para cada jeito de receber:
   na entrega "Saiu para entrega" e "Entregue"; na retirada "Pronto para
   retirar" e "Retirado"; na mesa "Pronto para servir" e "Servido". O status
   gravado é o mesmo da tela original (entregue vale para os três). */
function nomeDoFim(p){ return p.entrega === 'mesa' ? 'Servido' : p.entrega === 'entrega' ? 'Entregue' : 'Retirado'; }
function passosDo(p){
  if(p.status === 'recebido') return [['em_preparo', 'Aceitar', 'Aceita o pedido e já começa o preparo']];
  if(p.status === 'em_preparo'){
    const prox = p.entrega === 'entrega' ? ['saiu', 'Saiu para entrega', 'Avisa que o pedido saiu']
      : ['pronto', etapaDoPedido(p, 'pronto'), 'Avisa que o pedido está pronto'];
    return [prox, ['entregue', nomeDoFim(p), 'Fecha o pedido direto']];
  }
  if(p.status === 'saiu' || p.status === 'pronto') return [['entregue', nomeDoFim(p), 'Fecha o pedido']];
  return [];
}

/* ── A comparação com ontem (48 horas, no máximo a cada 2 minutos) ──────── */
function buscarOntem(forcar){
  if(!NA_NUVEM || P2.ontemBuscando || !moduloLiberado('loja')) return;
  const salao = salaoAtual;
  if(!forcar && P2.ontem && P2.ontem.salao === salao && Date.now() - P2.ontem.em < 120000) return;
  P2.ontemBuscando = Dados.chamar('pedidos_da_loja', { p_salao: salao, p_horas: 48 })
    .then(r => { if(salao === salaoAtual) P2.ontem = { salao, lista: Array.isArray(r) ? r : [], em: Date.now() }; })
    .catch(e => {
      console.warn('[PediHub] Pedidos 2 ficou sem a comparação com ontem:', e && e.message);
      if(salao === salaoAtual) P2.ontem = { salao, lista: null, em: Date.now() };
    })
    .finally(() => { P2.ontemBuscando = null; if(telaAtual === 'pedidos2') desenhar(); });
}

/* Quantos de `fonte` caíram no dia `dia` (fuso da casa), até o minuto `ate`. */
function contarNoDia(fonte, filtro, campo, dia, ate){
  const fuso = fusoDaCasa();
  let n = 0;
  for(const p of fonte){
    if(!filtro(p)) continue;
    const iso = campo(p);
    if(!iso) continue;
    const t = instanteParaTela(iso, fuso);
    if(t.data === dia && (ate == null || t.min <= ate)) n++;
  }
  return n;
}

// Quantos por hora, nas últimas `horas` horas (a mais antiga primeiro).
function porHora(fonte, filtro, campo, horas){
  const agora = Date.now(), v = new Array(horas).fill(0);
  for(const p of fonte){
    if(!filtro(p)) continue;
    const t = new Date(campo(p) || '').getTime();
    if(isNaN(t)) continue;
    const h = Math.floor((agora - t) / 3600000);
    if(h >= 0 && h < horas) v[horas - 1 - h]++;
  }
  return v;
}

/* As barrinhas do cartão de número: uma por hora, nas últimas 8 horas, da
   mais antiga para a de agora. As horas que passaram ficam em cinza e a hora
   de agora na cor do cartão. Hora sem pedido vira um tracinho no chão (é zero,
   não falta de dado). O texto alternativo diz os números. */
function faisca(valores, rotulo){
  const max = Math.max(1, ...valores);
  const txt = escapar(rotulo + ': ' + valores.join(', '));
  return '<span class="p2-faisca" role="img" aria-label="' + txt + '" title="' + txt + ' (a última é a hora de agora)">'
    + valores.map(v => '<i style="height:' + (v > 0 ? Math.max(12, Math.round(v / max * 100)) : 0) + '%"></i>').join('')
    + '</span>';
}

function tendencia(hj, ont){
  if(ont == null) return '<span class="p2-tend p2-tend-neutra">comparando com ontem…</span>';
  const dica = ' title="Ontem, até esta mesma hora: ' + ont + '"';
  if(ont === 0) return '<span class="p2-tend p2-tend-neutra"' + dica + '>ontem: 0 até esta hora</span>';
  const pct = Math.round((hj - ont) / ont * 100);
  if(pct === 0) return '<span class="p2-tend p2-tend-neutra"' + dica + '>igual a ontem</span>';
  return '<span class="p2-tend ' + (pct > 0 ? 'p2-sobe' : 'p2-desce') + '"' + dica + '>'
    + ico(pct > 0 ? 'sobe' : 'desce') + (pct > 0 ? '+' : '−') + Math.abs(pct) + '% <small>vs ontem</small></span>';
}

/* ── O esqueleto: montado uma vez, e só as partes vivas se redesenham ──── */
function montarEsqueleto(raiz){
  if(raiz.dataset.pronto === '1') return;
  raiz.dataset.pronto = '1';
  raiz.innerHTML = `
    <div class="modo-pedidos-lugar" id="p2Modo" hidden></div>
    <div class="p2-barra" role="group" aria-label="Controles dos pedidos">
      <label class="p2-chave" title="Desligado, o link mostra o cardápio, mas não deixa pedir.">
        <input type="checkbox" id="p2Recebendo" onchange="P2.recebendo(this.checked)">
        <span class="p2-trilho" aria-hidden="true"></span>
        <span id="p2RecebendoTxt">Recebendo pedidos</span></label>
      <span class="p2-sep" aria-hidden="true"></span>
      <label class="p2-check" title="Toca a cada 6 segundos enquanto houver pedido novo esperando Aceitar. Vale só NESTE aparelho.">
        <input type="checkbox" id="p2Alarme" onchange="P2.alarme(this.checked)"><span>Som até aceitar</span></label>
      <span class="p2-check-par">
        <label class="p2-check" title="Liga só NESTE aparelho (o computador do balcão, com a impressora).">
          <input type="checkbox" id="p2AutoImprimir" onchange="P2.autoImprimir(this.checked)"><span>Imprimir sozinho</span></label>
        <button type="button" class="p2-ajuda" onclick="ajudaImpressaoDireta()"
          title="Como imprimir direto, sem a janela de confirmação" aria-label="Como imprimir direto">?</button>
      </span>
      <label class="p2-check" title="Cada coluna com a sua cor. Vale só neste aparelho.">
        <input type="checkbox" id="p2Cores" onchange="P2.cores(this.checked)"><span>Cores por etapa</span></label>
      <label class="p2-check" title="O celular ou tablet não apaga a tela enquanto o PediHub estiver aberto. Vale só NESTE aparelho.">
        <input type="checkbox" id="p2TelaAcesa" onchange="P2.telaAcesa(this.checked)"><span>Manter a tela acesa</span></label>
      <span class="p2-espaco"></span>
      <button type="button" class="p2-btn" id="p2Atualizar" onclick="P2.atualizar()">${ico('atualizar')}Atualizar</button>
      <button type="button" class="p2-btn" onclick="abrirAcertoEntregadores('hoje')">${ico('moto')}Entregadores</button>
      <!-- No celular, também aqui em cima: lá embaixo ele ficava depois dos
           quatro cartões de números, e o dono não achava (relato com print). -->
      <button type="button" class="p2-btn p2-so-cel" onclick="abrirConfigPedidos()" title="Taxas, bairros, pagamento e entregadores">${ico('ajuste')}Entrega e pagamento</button>
    </div>
    <div class="p2-avisos" id="p2Avisos"></div>
    <div class="p2-kpis" id="p2Kpis"></div>
    <div class="p2-tempo-fila">
      <div class="p2-tempo" id="p2Tempo"></div>
      <div class="p2-tempo-acoes">
        <button type="button" class="p2-btn p2-so-largo" onclick="abrirConfigPedidos()" title="Taxas, bairros, pagamento e entregadores">${ico('ajuste')}Entrega e pagamento</button>
        <button type="button" class="p2-btn p2-btn-p" onclick="abrirNovoPedido()">${ico('mais')}Novo pedido</button>
      </div>
    </div>
    <div class="p2-abas" id="p2Abas" role="tablist" aria-label="Etapas"></div>
    <div class="p2-quadro" id="p2Quadro"></div>
    <div class="p2-rodape" id="p2Rodape"></div>
    <div class="p2-fim" id="p2Fim" hidden></div>`;
}

// As caixas de marcar acompanham o que vale neste aparelho e no restaurante.
function sincronizarChaves(){
  const c = cfgPedidosDoSalao();
  const marca = (id, v) => { const el = document.getElementById(id); if(el) el.checked = !!v; };
  marca('p2Recebendo', c.aceitando);
  marca('p2Alarme', alarmeLigado());
  marca('p2AutoImprimir', autoImprimirLigado());
  marca('p2Cores', coresEtapaLigadas());
  marca('p2TelaAcesa', telaAcesaLigada() && telaAcesaPossivel());
  const rot = document.getElementById('p2RecebendoTxt');
  if(rot) rot.textContent = c.aceitando ? 'Recebendo pedidos' : 'Pedidos pausados';
  const chave = document.querySelector('#tela-pedidos2 .p2-chave');
  if(chave) chave.classList.toggle('p2-pausado', !c.aceitando);
}

/* ── Os avisos (uma linha cada, só quando há o que dizer) ───────────────── */
function pintarAvisos(){
  const el = document.getElementById('p2Avisos');
  if(!el) return;
  const c = cfgPedidosDoSalao();
  const av = [];
  const aviso = (tipo, icone, html) => av.push('<div class="p2-aviso p2-aviso-' + tipo + '">' + ico(icone) + '<span>' + html + '</span></div>');
  if(!NA_NUVEM) aviso('info', 'alerta', 'Os pedidos ficam gravados no servidor. Nesta demonstração não há servidor: '
    + 'ligado no Supabase, os pedidos feitos no seu link aparecem aqui.');
  if(pedidosErro) aviso('erro', 'alerta', escapar(pedidosErro));
  if(NA_NUVEM && alarmeLigado() && !somLiberado()) aviso('atencao', 'som',
    '<b>O som dos pedidos está parado.</b> O navegador só toca depois de um toque na página. '
    + '<button type="button" class="p2-btn p2-btn-p p2-btn-peq" onclick="P2.liberarSom()">Ativar o som</button>');
  if(!c.aceitando) aviso('erro', 'alerta', 'Os pedidos pelo link estão <b>pausados</b>. O cliente vê o cardápio, '
    + 'mas não consegue pedir. Ligue "Recebendo pedidos" quando quiser voltar.');
  const atrasados = lista().filter(p => { const z = prazoDoPedido(p); return z && z.atraso > 0; }).length;
  if(atrasados) aviso('erro', 'relogio', '<b>' + plural(atrasados, 'pedido atrasado', 'pedidos atrasados') + '</b>: '
    + (atrasados === 1 ? 'passou' : 'passaram') + ' do tempo de entrega (' + escapar(c.tempo) + ').');
  const noCardapio = doSalao(bd.produtos || []).filter(x => x.ativo !== false && x.vendaOnline).length;
  if(NA_NUVEM && !noCardapio) aviso('info', 'sacola', 'O cardápio do seu link ainda está vazio: sem item publicado, '
    + 'não chega pedido. <button type="button" class="p2-btn p2-btn-peq" onclick="irPara(\'produtos\')">Abrir o Cardápio</button>');
  el.innerHTML = av.join('');
  el.hidden = !av.length;
}

/* ── Os quatro números do dia ────────────────────────────────────────────── */
function pintarKpis(){
  const el = document.getElementById('p2Kpis');
  if(!el) return;
  const L = lista();
  const dia = hoje();
  const fuso = fusoDaCasa();
  const agoraMin = instanteParaTela(new Date().toISOString(), fuso).min;
  const ontemDia = somarDias(dia, -1);
  const ontemLista = P2.ontem && P2.ontem.salao === salaoAtual ? P2.ontem.lista : null;

  const valeu = p => p.status !== 'cancelado' && p.status !== 'aguardando_pagamento';
  const entregue = p => p.status === 'entregue';
  const quandoEntregue = p => p.entregue_em || p.criado_em;
  const feitoEm = p => p.criado_em;

  const pedidosHoje = contarNoDia(L, valeu, feitoEm, dia);
  const entreguesHoje = contarNoDia(L, entregue, quandoEntregue, dia);
  const preparo = L.filter(p => p.status === 'em_preparo');
  const caminho = L.filter(p => p.status === 'saiu' || p.status === 'pronto');
  const preparoAtrasado = preparo.filter(p => { const z = prazoDoPedido(p); return z && z.atraso > 0; }).length;
  const prontos = caminho.filter(p => p.status === 'pronto').length;

  const ontemPedidos = ontemLista ? contarNoDia(ontemLista, valeu, feitoEm, ontemDia, agoraMin) : null;
  const ontemEntregues = ontemLista ? contarNoDia(ontemLista, entregue, quandoEntregue, ontemDia, agoraMin) : null;
  const semOntem = P2.ontem && P2.ontem.salao === salaoAtual && P2.ontem.lista === null;

  const cartao = (cor, icone, rotulo, n, rodape, serie, rotuloSerie) => `
    <div class="p2-kpi p2-kpi-${cor}">
      <div class="p2-kpi-topo"><span class="p2-kpi-ic">${ico(icone)}</span><span class="p2-kpi-rot">${rotulo}</span></div>
      <b class="p2-kpi-num">${Number(n)}</b>
      ${faisca(serie, rotuloSerie)}
      ${rodape}
    </div>`;
  const nota = t => '<span class="p2-tend p2-tend-neutra">' + t + '</span>';
  el.innerHTML =
    cartao('laranja', 'sacola', 'Pedidos hoje', pedidosHoje,
      semOntem ? nota('sem a comparação com ontem') : tendencia(pedidosHoje, ontemPedidos),
      porHora(L, valeu, feitoEm, 8), 'Pedidos por hora, nas últimas 8 horas')
    + cartao('verde', 'ok', 'Entregues', entreguesHoje,
      semOntem ? nota('sem a comparação com ontem') : tendencia(entreguesHoje, ontemEntregues),
      porHora(L, entregue, quandoEntregue, 8), 'Entregues por hora, nas últimas 8 horas')
    + cartao('azul', 'chama', 'Em preparo', preparo.length,
      preparoAtrasado ? '<span class="p2-tend p2-desce">' + ico('alerta') + plural(preparoAtrasado, 'atrasado', 'atrasados') + '</span>'
        : nota(preparo.length ? 'na cozinha agora' : 'cozinha livre'),
      porHora(L, p => !!p.aceito_em, p => p.aceito_em, 8), 'Aceitos por hora, nas últimas 8 horas')
    + cartao('roxo', 'moto', 'Em entrega', caminho.length,
      nota(prontos ? plural(prontos, 'pronto para retirar', 'prontos para retirar') : caminho.length ? 'a caminho agora' : 'nenhum na rua'),
      porHora(L, p => !!(p.saiu_em || p.pronto_em), p => p.saiu_em || p.pronto_em, 8), 'Saídas por hora, nas últimas 8 horas');
}

/* ── O tempo de entrega, num toque (o mesmo da tela original) ──────────── */
function pintarTempo(){
  const el = document.getElementById('p2Tempo');
  if(!el) return;
  const t = cfgPedidosDoSalao().tempo || '';
  const outro = t && !TEMPOS_ENTREGA.includes(t);
  const rot = '<span class="p2-tempo-rot">' + ico('relogio') + 'Tempo de entrega</span>';
  if(!souGestor()){
    el.innerHTML = rot + '<span class="p2-tempo-chip on" aria-disabled="true">' + (t ? escapar(t) : 'não definido') + '</span>'
      + '<span class="p2-tempo-dica">Quem muda é o dono ou quem administra.</span>';
    return;
  }
  el.innerHTML = rot
    + TEMPOS_ENTREGA.map(x => `<button type="button" class="p2-tempo-chip${t === x ? ' on' : ''}" aria-pressed="${t === x}"
        data-t="${x}" onclick="P2.tempo(this.dataset.t)">${x}</button>`).join('')
    + `<button type="button" class="p2-tempo-chip${outro ? ' on' : ''}" aria-pressed="${!!outro}"
        onclick="P2.outroTempo()">${outro ? escapar(t) + ' ✎' : 'Outro'}</button>`
    + '<span class="p2-tempo-dica">' + (t ? 'O cliente vê no link, com a hora prevista.' : 'Escolha um: o cliente vê no link.') + '</span>';
}

/* ── O cartão do pedido ──────────────────────────────────────────────────── */
function chipsDo(p){
  const ch = [];
  const chip = (txt, cls, icone) => ch.push('<span class="p2-chip' + (cls ? ' ' + cls : '') + '">' + ico(icone || 'relogio') + txt + '</span>');
  if(p.status === 'recebido') chip('chegou ' + haTempo(minutosDesde(p.criado_em)));
  else if(p.status === 'em_preparo'){
    const m = p.minutos != null ? Number(p.minutos) : minutosDesde(p.aceito_em || p.criado_em);
    chip('preparo ' + tempoCurto(m), '', 'chama');
  } else if(p.status === 'saiu' || p.status === 'pronto'){
    const desde = p.status === 'saiu' ? p.saiu_em : p.pronto_em;
    if(desde) chip((p.status === 'saiu' ? 'saiu ' : 'pronto ') + haTempo(minutosDesde(desde)), '', p.status === 'saiu' ? 'moto' : 'ok');
    const ini = new Date(p.aceito_em || '').getTime(), fim = new Date(desde || '').getTime();
    if(!isNaN(ini) && !isNaN(fim) && fim >= ini) chip('preparo ' + tempoCurto(Math.round((fim - ini) / 60000)), '', 'chama');
  } else if(p.status === 'entregue'){
    chip(nomeDoFim(p).toLowerCase() + ' ' + horaDoPedido(p.entregue_em || p.criado_em), 'p2-chip-ok', 'ok');
  } else if(p.status === 'cancelado'){
    chip('cancelado ' + horaDoPedido(p.cancelado_em || p.criado_em), 'p2-chip-erro', 'alerta');
  }
  // 97: bairro fora da lista. Ao aceitar, a casa diz a taxa.
  if(p.taxaACombinar) chip('taxa a combinar', 'p2-chip-atencao', 'moto');
  const z = prazoDoPedido(p);
  if(z){
    if(z.atraso > 0) chip('atrasado ' + duracaoCurta(z.atraso), 'p2-chip-erro', 'alerta');
    else if(z.atraso > -10) chip('vence em ' + (-z.atraso || 1) + ' min', 'p2-chip-atencao');
    else chip('até ' + z.hora);
  }
  const itensAtrasados = (p.itens || []).filter(i => i.atrasado).length;
  if(itensAtrasados) chip(plural(itensAtrasados, 'item atrasado', 'itens atrasados'), 'p2-chip-erro', 'alerta');
  return ch.join('');
}

function modoDo(p){
  if(p.entrega === 'entrega') return ico('moto') + '<span>Entrega' + (p.bairro ? ' · ' + escapar(p.bairro) : '') + '</span>';
  if(p.entrega === 'mesa') return ico('mesa') + '<span>Mesa ' + escapar(p.mesa || '') + '</span>';
  return ico('loja') + '<span>Retirada</span>';
}
function pagamentoDo(p){
  if(p.pagoOnline) return '<span class="p2-pago">PAGO · Pix online</span>';
  // 100: o Pix pela chave que a casa marcou como recebido.
  if(p.pagamento === 'pix' && p.pagoEm && p.status !== 'cancelado') return '<span class="p2-pago">PAGO · Pix</span>';
  return '<span>' + escapar(PEDIDO_PAGAMENTO[p.pagamento] || p.pagamento || '') + (p.troco ? ' · troco' : '') + '</span>';
}

function cartao(p, niver){
  const itens = p.itens || [];
  const MAX = 3;
  const atrasado = (z => z && z.atraso > 0)(prazoDoPedido(p)) || itens.some(i => i.atrasado);
  const mexendo = pedidoMexendo === p.id;
  const aniv = niver.get(soDigitosTel(p.telefone));
  const passo = passosDo(p)[0];
  const linhas = itens.slice(0, MAX).map(i => {
    const x = linhasDoItem(i);
    const extra = x.linhas.map(l => String(l).trim()).filter(Boolean).join(' · ');
    return `<li${i.pronto ? ' class="p2-item-pronto"' : ''}><b>${Number(i.quantidade)}x</b>
      <span class="p2-item-txt">${escapar(x.produto)}${extra ? ` <small>${escapar(extra)}</small>` : ''}${
      i.observacao ? ` <small class="p2-item-obs">${escapar(i.observacao)}</small>` : ''}</span></li>`;
  }).join('');
  return `<article class="p2-card p2-card-${colunaDo(p) || 'fim'}${pedidosNovos.has(p.id) ? ' p2-novo' : ''}${atrasado ? ' p2-atrasado' : ''}${
      p.status === 'cancelado' ? ' p2-cancelado' : ''}" data-pedido="${p.id}">
    <div class="p2-card-topo">
      <b class="p2-num">#${escapar(String(p.numero))}</b>
      ${p.origem && p.origem !== 'link' ? `<span class="p2-origem">${escapar(ORIGEM_DO_PEDIDO[p.origem] || 'balcão')}</span>` : ''}
      <span class="p2-hora">${horaDoPedido(p.criado_em)}</span>
    </div>
    <div class="p2-cliente"><span class="p2-cliente-nome">${escapar(p.nome)}</span>${aniv
      ? `<span class="p2-niver" title="Aniversário ${aniv.faltam === 0 ? 'hoje' : escapar(quandoNiver(aniv))}">${ico('bolo')}${aniv.faltam === 0 ? 'hoje' : escapar(quandoNiver(aniv))}</span>` : ''}</div>
    <div class="p2-div" aria-hidden="true"></div>
    <ul class="p2-itens">${linhas}${itens.length > MAX
      ? `<li class="p2-mais-itens">+ ${plural(itens.length - MAX, 'item', 'itens')}</li>` : ''}</ul>
    ${p.observacao ? `<p class="p2-obs"><b>Obs.:</b> ${escapar(p.observacao)}</p>` : ''}
    <div class="p2-meta">
      <span class="p2-modo">${modoDo(p)}</span>
      <span class="p2-pag">${pagamentoDo(p)}</span>
      <b class="p2-total">${real(Number(p.total))}${p.taxaACombinar ? ' <small>+ taxa</small>' : ''}</b>
    </div>
    <div class="p2-chips">${chipsDo(p)}</div>
    <div class="p2-acoes">
      ${passo ? `<button type="button" class="p2-btn p2-btn-p p2-btn-passo" title="${passo[2]}" ${mexendo ? 'disabled' : ''}
        onclick="P2.mudar('${p.id}', '${passo[0]}')">${passo[1]}</button>` : ''}
      <button type="button" class="p2-ver" onclick="P2.detalhes('${p.id}')">Ver detalhes${ico('seta')}</button>
      <button type="button" class="p2-btn p2-btn-icone" title="Imprimir o pedido" aria-label="Imprimir o pedido #${escapar(String(p.numero))}"
        onclick="P2.imprimir('${p.id}')">${ico('impressora')}</button>
    </div>
  </article>`;
}

/* ── O quadro: três colunas, e abas no celular ──────────────────────────── */
const COLUNAS = [
  ['novos',   'Novos',             'sacola', 'Nenhum pedido esperando. Os pedidos do seu link aparecem aqui sozinhos.'],
  ['preparo', 'Em preparo',        'chama',  'Nada no fogo agora.'],
  ['caminho', 'Saiu para entrega', 'moto',   'Nenhum a caminho nem pronto para retirar.'],
];

function pintarQuadro(){
  const el = document.getElementById('p2Quadro');
  const abas = document.getElementById('p2Abas');
  if(!el) return;
  el.classList.toggle('p2-neutro', !coresEtapaLigadas());
  el.dataset.ver = P2.coluna;
  const carregando = NA_NUVEM && pedidosLista === null;
  // Em andamento, o mais ANTIGO primeiro: quem pediu antes sai antes.
  const porColuna = {};
  for(const [k] of COLUNAS) porColuna[k] = [];
  for(const p of lista()){ const k = colunaDo(p); if(porColuna[k]) porColuna[k].push(p); }
  for(const k in porColuna) porColuna[k].sort((a, b) => String(a.criado_em).localeCompare(String(b.criado_em)));
  const niver = mapaDeAniversariosDosPedidos(aniversariantesDosPedidos());
  if(abas) abas.innerHTML = COLUNAS.map(([k, rot]) => `<button type="button" role="tab" class="p2-aba p2-aba-${k}${P2.coluna === k ? ' on' : ''}"
      aria-selected="${P2.coluna === k}" onclick="P2.verColuna('${k}')">${rot}<span class="p2-conta">${porColuna[k].length}</span></button>`).join('');
  el.innerHTML = COLUNAS.map(([k, rot, icone, vazio]) => `
    <section class="p2-col p2-col-${k}" aria-label="${rot}">
      <header class="p2-col-cab">
        <span class="p2-col-ic">${ico(icone)}</span>
        <h3>${rot}</h3>
        <span class="p2-conta">${porColuna[k].length}</span>
      </header>
      ${k === 'caminho' && porColuna[k].some(p => p.status === 'pronto') ? '<p class="p2-col-sub">e prontos para retirar</p>' : ''}
      <div class="p2-col-lista">${carregando ? '<p class="p2-vazio">Carregando os pedidos…</p>'
        : porColuna[k].length ? porColuna[k].map(p => cartao(p, niver)).join('') : `<p class="p2-vazio">${vazio}</p>`}</div>
    </section>`).join('');
}

/* ── O rodapé: os concluídos das últimas 24 horas ───────────────────────── */
function pintarRodape(){
  const el = document.getElementById('p2Rodape');
  const fimEl = document.getElementById('p2Fim');
  if(!el) return;
  const fim = lista().filter(p => colunaDo(p) === 'fim')
    .sort((a, b) => String(b.criado_em).localeCompare(String(a.criado_em)));
  const entregues = fim.filter(p => p.status === 'entregue');
  const cancelados = fim.length - entregues.length;
  const soma = entregues.reduce((s, p) => s + Number(p.total || 0), 0);
  const suporte = typeof abrirSuporte === 'function';
  el.innerHTML = `
    <span class="p2-rodape-ic">${ico('ok')}</span>
    <span class="p2-rodape-txt"><b>Concluídos nas últimas 24 horas:</b>
      ${plural(entregues.length, 'entregue', 'entregues')} <span class="p2-rodape-sep" aria-hidden="true">|</span> ${real(soma)}${
      cancelados ? ' · ' + plural(cancelados, 'cancelado', 'cancelados') : ''}</span>
    <span class="p2-espaco"></span>
    ${suporte ? `<button type="button" class="p2-link" onclick="abrirSuporte()">${ico('suporte')}Suporte</button>` : ''}
    <button type="button" class="p2-link p2-link-forte" aria-expanded="${P2.concluidos}" aria-controls="p2Fim"
      onclick="P2.verTodos()">${P2.concluidos ? 'Ocultar os concluídos' : 'Ver todos os pedidos'}${ico('setaLonga')}</button>`;
  if(!fimEl) return;
  fimEl.hidden = !P2.concluidos;
  if(P2.concluidos){
    const niver = mapaDeAniversariosDosPedidos(aniversariantesDosPedidos());
    fimEl.innerHTML = '<h3 class="p2-fim-tit">Concluídos nas últimas 24 horas</h3>'
      + (fim.length ? '<div class="p2-fim-grade">' + fim.map(p => cartao(p, niver)).join('') + '</div>'
        : '<p class="p2-vazio">Nenhum ainda.</p>');
  }
}

/* ── O avatar de quem está usando, no topo (só com esta tela aberta) ─────── */
function avatarNoTopo(){
  const topo = document.querySelector('header.topo');
  if(!topo) return;
  let a = document.getElementById('p2Avatar');
  if(!a){
    a = document.createElement('span');
    a.id = 'p2Avatar';
    a.className = 'p2-avatar';
    a.setAttribute('aria-hidden', 'true');
    topo.appendChild(a);
  }
  const ini = ((document.getElementById('latQuemIni') || {}).textContent || '').trim();
  a.textContent = ini;
  a.title = ((document.getElementById('latQuemNome') || {}).textContent || '').trim();
  a.hidden = !ini;
}

/* ── Desenhar ────────────────────────────────────────────────────────────── */
function desenhar(){
  const raiz = document.getElementById('p2Raiz');
  if(!raiz) return;
  montarEsqueleto(raiz);
  avatarNoTopo();
  sincronizarChaves();
  pintarAvisos();
  pintarKpis();
  pintarTempo();
  pintarQuadro();
  pintarRodape();
  segurarTela();
  buscarOntem();
  // Como na tela original: viu a tela, o destaque de "novo" some na próxima volta.
  clearTimeout(P2.limparNovos);
  P2.limparNovos = setTimeout(() => pedidosNovos.clear(), 15000);
}

// O selo do menu: quantos esperando "Aceitar" (como o de Pedidos).
function selo(){
  const n = lista().filter(p => p.status === 'recebido').length;
  const aba = document.querySelector('#abas .aba[data-chave="pedidos2"] .aba-txt');
  if(aba) aba.innerHTML = 'Pedidos 2' + (n ? ' <span class="selo-pedidos">' + n + '</span>' : '');
}

/* ── Ver detalhes: tudo do pedido, com as ações ─────────────────────────── */
function detalhes(id){
  const p = lista().find(x => x.id === id);
  if(!p){ alert('Este pedido não está mais na lista. Toque em Atualizar.'); return; }
  P2.detalhe = id;
  const tel = String(p.telefone || '').replace(/\D/g, '');
  const zap = tel ? 'https://wa.me/' + (tel.length > 11 ? tel : '55' + tel) : '';
  const vivo = !['entregue', 'cancelado'].includes(p.status);
  const ficha = tel ? clientesDo().find(c => soDigitosTel(c.telefone) === soDigitosTel(tel)) : null;
  const vejoClientes = minhasTelas().some(t => t[0] === 'clientes');
  const aniv = mapaDeAniversariosDosPedidos(aniversariantesDosPedidos()).get(soDigitosTel(p.telefone));
  const z = prazoDoPedido(p);
  const vivoHa = vivo ? ' · ' + haQuanto(p.criado_em) : '';
  const itens = (p.itens || []).map(i => `<li class="${i.atrasado ? 'p2-det-atrasado' : ''}${i.pronto ? ' p2-item-pronto' : ''}">
      ${p.status === 'em_preparo' && i.id ? `<button type="button" class="p2-det-check" aria-pressed="${i.pronto ? 'true' : 'false'}"
        title="${i.pronto ? 'Desmarcar' : 'Marcar este item pronto'}" onclick="P2.itemPronto('${p.id}', '${i.id}', ${!i.pronto})">✓</button>` : ''}
      <div class="p2-det-item"><b>${Number(i.quantidade)}×</b> ${itemDetalhado(i, i.quantidade)}${
        i.observacao ? ` <small>(${escapar(i.observacao)})</small>` : ''}${
        (r => r ? `<div>${r}</div>` : '')(relogioDoItem(i, p.status === 'em_preparo' ? p.minutos : null))}</div>
      <span class="p2-det-preco">${real(Number(i.preco) * i.quantidade)}</span></li>`).join('');
  const entrega = p.entrega === 'entrega'
    ? '<b>Entrega</b>: ' + escapar(enderecoDoPedido(p)) + (p.entregador ? ' · com <b>' + escapar(p.entregador) + '</b>' : '')
      + (mapaDoPedido(p) ? ' · <a href="' + mapaDoPedido(p) + '" target="_blank" rel="noopener">Ver no mapa</a>' : '')
    : p.entrega === 'mesa' ? '<b>Mesa ' + escapar(p.mesa || '') + '</b>' + (p.garcom ? ' · garçom <b>' + escapar(p.garcom) + '</b>' : '')
    : '<b>Retirada</b> no balcão';
  const corpo = `<div class="p2-det">
    <div class="p2-det-topo">
      <span class="p2-etapa p2-etapa-${colunaDo(p) || 'fim'}${p.status === 'cancelado' ? ' p2-etapa-cancelado' : ''}">${escapar(etapaDoPedido(p))}</span>
      <span>${horaDoPedido(p.criado_em)}${vivoHa}</span>
      ${p.origem && p.origem !== 'link' ? `<span class="p2-origem">${escapar(ORIGEM_DO_PEDIDO[p.origem] || 'balcão')}</span>` : ''}
    </div>
    <section class="p2-det-bloco">
      <h4>${ico('pessoa')}Cliente</h4>
      <p><b>${escapar(p.nome)}</b>${zap ? ` · <a href="${zap}" target="_blank" rel="noopener">${escapar(telefoneNaTela(tel))}</a>` : ''}${
        aniv ? ` <span class="p2-niver">${ico('bolo')}Aniversário ${aniv.faltam === 0 ? 'hoje' : escapar(quandoNiver(aniv))}</span>` : ''}</p>
      ${ficha && vejoClientes ? `<button type="button" class="p2-btn p2-btn-peq" onclick="P2.ficha('${ficha.id}')">Ver a ficha do cliente</button>`
        : tel && !ficha ? '<p class="p2-det-nota">Ainda sem ficha em Clientes: ela é criada sozinha quando o pedido é entregue.</p>' : ''}
    </section>
    <section class="p2-det-bloco">
      <h4>${ico('sacola')}Itens</h4>
      <ul class="p2-det-itens">${itens}</ul>
      ${p.observacao ? `<p class="p2-obs"><b>Observação:</b> ${escapar(p.observacao)}</p>` : ''}
    </section>
    <section class="p2-det-bloco">
      <h4>${ico(p.entrega === 'entrega' ? 'moto' : p.entrega === 'mesa' ? 'mesa' : 'loja')}Como recebe</h4>
      <p>${entrega}</p>
      ${p.taxaACombinar ? '<p class="p2-det-fora">Bairro fora da lista de entrega: a taxa está <b>a combinar</b>. Ao aceitar, você diz o valor e o cliente vê na tela do pedido.</p>'
        : p.taxaCombinada ? '<p class="p2-det-nota">Bairro fora da lista: a taxa de entrega foi combinada (' + real(Number(p.taxa)) + ').</p>' : ''}
      ${z ? `<p class="${z.atraso > 0 ? 'p2-det-fora' : 'p2-det-nota'}">${z.atraso > 0
        ? 'Atrasado ' + duracaoCurta(z.atraso) + ': o prometido ao cliente era até <b>' + z.hora + '</b> (' + escapar(z.tempo) + ').'
        : 'Prometido ao cliente até <b>' + z.hora + '</b> (' + escapar(z.tempo) + ').'}</p>` : ''}
    </section>
    <section class="p2-det-bloco">
      <h4>${ico('ok')}Pagamento</h4>
      <p>${p.pagoOnline ? '<b class="p2-pago">PAGO · Pix online</b>'
        : p.pagamento === 'pix' && p.pagoEm && p.status !== 'cancelado' ? '<b class="p2-pago">PAGO · Pix</b>'
        : escapar(PEDIDO_PAGAMENTO[p.pagamento] || p.pagamento || '')}${
        p.troco ? ' · troco para ' + real(Number(p.troco)) + ' (levar ' + real(Number(p.troco) - Number(p.total)) + ')' : ''}</p>
      <p class="p2-det-conta">${Number(p.desconto) ? '<span>Cupom ' + escapar(p.cupom || '') + ' − ' + real(Number(p.desconto)) + '</span> ' : ''}${
        p.taxaACombinar ? '<span>Taxa de entrega a combinar</span> ' : Number(p.taxa) ? '<span>Taxa de entrega ' + real(Number(p.taxa)) + '</span> ' : ''}<b>Total ${real(Number(p.total))}${p.taxaACombinar ? ' + taxa' : ''}</b></p>
      ${p.vendaErro ? `<p class="p2-det-fora">${escapar(p.vendaErro)}</p>` : ''}
      ${typeof caixaPixRecebido === 'function' ? caixaPixRecebido(p) : ''}
    </section>
    ${caixaZapDoPedido(p)}
    ${p.status === 'cancelado' ? `<p class="p2-det-nota">${textoDoCancelamento(p)}</p>` : ''}
  </div>`;
  const botoes = passosDo(p).map(([st, rot], i) => [rot, `P2.mudar('${p.id}', '${st}')`, i === 0 ? 'btn-p' : '']);
  if(vivo) botoes.push(['Cancelar o pedido', `P2.mudar('${p.id}', 'cancelado')`, 'btn-perigo']);
  botoes.push(['Imprimir', `P2.imprimir('${p.id}')`, '']);
  botoes.push(['Fechar', 'fecharModal()', '']);
  abrirModal('Pedido #' + p.numero, corpo, botoes);
}
// A janela aberta agora é a de detalhes desta tela? (e não outra que a trocou)
const detalheNaTela = () => !!document.querySelector('#fundo.on #modalCorpo .p2-det');

/* ── As ações: sempre as funções da tela original ───────────────────────── */
function fecharDetalhe(){
  if(detalheNaTela()) fecharModal();
  P2.detalhe = null;
}

Object.assign(P2, {
  pintar(){ desenhar(); carregarPedidos(); },
  desenhar,
  aposCarregar(){ selo(); if(telaAtual === 'pedidos2') desenhar(); },
  detalhes,
  async mudar(id, st){
    fecharDetalhe();
    try{ await mudarPedido(id, st); }
    finally{ if(telaAtual === 'pedidos2') desenhar(); }
  },
  imprimir(id){ imprimirPedido(id); },
  async itemPronto(pid, iid, pronto){
    await marcarItemPronto(pid, iid, pronto);
    if(P2.detalhe === pid && detalheNaTela()) detalhes(pid);
    if(telaAtual === 'pedidos2') desenhar();
  },
  ficha(cid){ P2.detalhe = null; abrirCliente(cid); },
  recebendo(v){ alternarRecebendo(v); desenhar(); },
  alarme(v){ alternarAlarme(v); desenhar(); },
  autoImprimir(v){ alternarAutoImprimir(v); sincronizarChaves(); },
  cores(v){ alternarCoresEtapa(v); desenhar(); },
  telaAcesa(v){ alternarTelaAcesa(v); sincronizarChaves(); },
  liberarSom(){ liberarSom(); setTimeout(() => { if(telaAtual === 'pedidos2') desenhar(); }, 300); },
  tempo(t){ escolherTempoEntrega(t); desenhar(); },
  outroTempo(){ outroTempoEntrega(); desenhar(); },
  atualizar(){
    return umaVez('p2:atualizar', ['Atualizar', 'Atualizando…'], async () => {
      buscarOntem(true);
      await carregarPedidos();
      desenhar();
    });
  },
  verColuna(k){ P2.coluna = k; pintarQuadro(); },
  verTodos(){
    P2.concluidos = !P2.concluidos;
    pintarRodape();
    if(P2.concluidos){ const f = document.getElementById('p2Fim'); if(f && f.scrollIntoView) f.scrollIntoView({ behavior:'smooth', block:'start' }); }
  },
});

global.P2 = P2;
})(window);
