/* ===========================================================================
   PediHub — Pedidos Simples
   ---------------------------------------------------------------------------
   "Os clientes estão falando que está com muita informação. Precisa ter uma
   tela simplificada, só do necessário, que são os pedidos."

   A terceira forma de ver os pedidos, ao lado da Lista (a tela original, que
   não muda) e do Quadro (pedidos2.js). Aqui fica SÓ o que se usa a cada
   pedido:

     · no alto, "Recebendo pedidos", "Ajustes" e "+ Novo pedido";
     · os pedidos NOVOS primeiro, depois os EM ANDAMENTO, cada um num cartão
       com o número, o cliente, os itens, como recebe, o total e UM botão:
       o próximo passo (Aceitar, Saiu para entrega, Pronto, Entregue);
     · os concluídos numa linha só, que se abre se precisar.

   O resto (som, impressão, tela acesa, tempo de entrega, entregadores,
   entrega e pagamento) não sumiu: mora na janela "Ajustes". E tudo do pedido
   (cliente, endereço, WhatsApp, cancelar, imprimir) está em "Detalhes", a
   mesma janela do Quadro.

   OS DADOS SÃO OS MESMOS: a `pedidosLista` que o `carregarPedidos()` lê a
   cada 20 segundos. Esta tela não grava nada por conta própria: cada botão
   chama a função da tela original (mudarPedido, imprimirPedido,
   alternarRecebendo…), e o banco continua conferindo tudo (a ordem das
   etapas, o motivo e a senha do gerente para cancelar).

   SEM CONFLITO COM O RESTO: um objeto global só (PS), ids com o prefixo ps
   e classes ps-, e o estilo em pedidos-simples.css, preso em #tela-pedidos3.
   =========================================================================== */
(function(global){
'use strict';

const PS = {
  concluidos: false,   // a lista dos concluídos aberta
  limparNovos: null,
};

/* ── Pequenas contas ─────────────────────────────────────────────────────── */
const lista = () => Array.isArray(pedidosLista) ? pedidosLista : [];
const plural = (n, um, varios) => n + ' ' + (n === 1 ? um : varios);
const minutosDesde = iso => {
  const t = new Date(iso).getTime();
  return isNaN(t) ? null : Math.max(0, Math.floor((Date.now() - t) / 60000));
};
const haTempo = iso => {
  const m = minutosDesde(iso);
  return m == null ? '' : m < 1 ? 'agora' : 'há ' + duracaoCurta(m);
};
const naTela = () => telaAtual === 'pedidos3';

// Novos esperam "Aceitar"; em andamento já foram aceitos e ainda não fecharam.
const ehNovo = p => p.status === 'recebido';
const emAndamento = p => p.status === 'em_preparo' || p.status === 'saiu' || p.status === 'pronto';
const concluido = p => p.status === 'entregue' || p.status === 'cancelado';
const maisAntigoPrimeiro = (a, b) => String(a.criado_em).localeCompare(String(b.criado_em));

/* O próximo passo, com o nome de cada jeito de receber. Do preparo, a
   entrega vai para "Saiu para entrega"; a retirada e a mesa, para "Pronto". */
function fimDo(p){ return p.entrega === 'mesa' ? 'Servido' : p.entrega === 'entrega' ? 'Entregue' : 'Retirado'; }
function passoDo(p){
  if(p.status === 'recebido') return ['em_preparo', 'Aceitar'];
  if(p.status === 'em_preparo') return p.entrega === 'entrega' ? ['saiu', 'Saiu para entrega']
    : ['pronto', p.entrega === 'mesa' ? 'Pronto para servir' : 'Pronto para retirar'];
  if(p.status === 'saiu' || p.status === 'pronto') return ['entregue', fimDo(p)];
  return null;
}
function etapaDo(p){
  if(p.status === 'em_preparo') return ['preparo', 'Em preparo'];
  if(p.status === 'saiu') return ['caminho', 'Saiu para entrega'];
  if(p.status === 'pronto') return ['caminho', p.entrega === 'mesa' ? 'Pronto para servir' : 'Pronto para retirar'];
  if(p.status === 'entregue') return ['fim', fimDo(p)];
  if(p.status === 'cancelado') return ['cancelado', 'Cancelado'];
  return ['novo', 'Novo'];
}
function comoRecebe(p){
  if(p.entrega === 'entrega') return 'Entrega' + (p.bairro ? ' · ' + escapar(p.bairro) : '');
  if(p.entrega === 'mesa') return 'Mesa ' + escapar(p.mesa || '');
  return 'Retirada';
}
/* O aviso "saiu para entrega" (app.html, mensagemSaiuZap): na Simples é um
   botão só, verde, acima do próximo passo. Enviado, vira uma linha. */
function zapSaiu(p){
  /* O WhatsApp da lanchonete (101): o aviso que já saiu sozinho. */
  const auto = typeof caixaAutoDoPedido === 'function' ? caixaAutoDoPedido(p, true) : '';
  if(auto) return auto;
  if(typeof temZapPronto === 'function' && temZapPronto(p)) return zapPronto(p);
  if(typeof temZapSaiu !== 'function' || !temZapSaiu(p)) return '';
  if(NA_NUVEM) buscarTokenDoPedido(p.id);
  const href = escapar(hrefSaiuZap(p));
  if(zapEnviados()[p.id + ':saiu']) return `<p class="ps-zap-feito"><span>✓ <b>Avisado que saiu</b></span>
      <a href="${href}" target="_blank" rel="noopener" data-id="${p.id}" data-zap="saiu"
         onclick="marcarZapEnviado(this.dataset.id + ':saiu')">Enviar de novo</a></p>`;
  return `<a class="ps-zap" href="${href}" target="_blank" rel="noopener" data-id="${p.id}" data-zap="saiu"
      onclick="marcarZapEnviado(this.dataset.id + ':saiu')">${ico('whatsapp')}Avisar que saiu, no WhatsApp</a>`;
}
/* O aviso "pronto para retirada" (app.html, mensagemProntoZap): o mesmo
   botão verde, para a retirada que ficou pronta. */
function zapPronto(p){
  const href = escapar(hrefProntoZap(p));
  if(zapEnviados()[p.id + ':pronto']) return `<p class="ps-zap-feito"><span>✓ <b>Avisado que está pronto</b></span>
      <a href="${href}" target="_blank" rel="noopener" data-id="${p.id}" data-zap="pronto"
         onclick="marcarZapEnviado(this.dataset.id + ':pronto')">Enviar de novo</a></p>`;
  return `<a class="ps-zap" href="${href}" target="_blank" rel="noopener" data-id="${p.id}" data-zap="pronto"
      onclick="marcarZapEnviado(this.dataset.id + ':pronto')">${ico('whatsapp')}Avisar que está pronto, no WhatsApp</a>`;
}
/* Pix recebido (100): o Pix pela chave, a casa confere no banco e marca. */
function pixRecebido(p){
  if(typeof pixPelaChave !== 'function' || !pixPelaChave(p)) return '';
  const trava = typeof pixMexendo !== 'undefined' && pixMexendo === p.id ? ' disabled' : '';
  if(p.pagoEm) return `<p class="ps-pix feito"><span>✓ <b>Pix recebido</b></span>
      <button type="button" class="ps-pix-desfazer" data-id="${p.id}"${trava}
        onclick="marcarPixRecebido(this.dataset.id, false)">Desfazer</button></p>`;
  return `<p class="ps-pix"><span>Pix: confira no banco</span>
      <button type="button" class="ps-pix-b" data-id="${p.id}"${trava}
        onclick="marcarPixRecebido(this.dataset.id, true)">Pix recebido</button></p>`;
}
function pagamento(p){
  if(p.pagoOnline) return '<span class="ps-pago">Pago no Pix</span>';
  if(p.pagamento === 'pix' && p.pagoEm && p.status !== 'cancelado') return '<span class="ps-pago">Pago no Pix</span>';
  return escapar(PEDIDO_PAGAMENTO[p.pagamento] || p.pagamento || '') + (p.troco ? ' · troco para ' + real(Number(p.troco)) : '');
}

/* ── O esqueleto: montado uma vez ────────────────────────────────────────── */
function montar(raiz){
  if(raiz.dataset.pronto === '1') return;
  raiz.dataset.pronto = '1';
  raiz.innerHTML = `
    <div class="modo-pedidos-lugar" id="p3Modo" hidden></div>
    <div class="ps-topo">
      <label class="ps-chave" title="Desligado, o link mostra o cardápio, mas não deixa pedir.">
        <input type="checkbox" id="psRecebendo" onchange="PS.recebendo(this.checked)">
        <span class="ps-trilho" aria-hidden="true"></span>
        <span id="psRecebendoTxt">Recebendo pedidos</span></label>
      <span class="ps-espaco"></span>
      <button type="button" class="ps-btn" onclick="PS.ajustes()">Ajustes</button>
      <button type="button" class="ps-btn ps-btn-p" onclick="abrirNovoPedido()">+ Novo pedido</button>
    </div>
    <div class="ps-avisos" id="psAvisos" hidden></div>
    <div id="psLista"></div>
    <div class="ps-fim" id="psFim"></div>`;
}

/* ── Os avisos: só o que impede de receber pedido ───────────────────────── */
function pintarAvisos(){
  const el = document.getElementById('psAvisos');
  if(!el) return;
  const c = cfgPedidosDoSalao();
  const av = [];
  const aviso = (tipo, html) => av.push('<div class="ps-aviso ps-aviso-' + tipo + '">' + html + '</div>');
  if(!NA_NUVEM) aviso('info', 'Demonstração: os pedidos ficam gravados no servidor. Ligado no Supabase, '
    + 'os pedidos feitos no seu link aparecem aqui.');
  if(pedidosErro) aviso('erro', escapar(pedidosErro));
  if(NA_NUVEM && alarmeLigado() && !somLiberado()) aviso('atencao',
    '<b>O som dos pedidos está parado.</b> <button type="button" class="ps-btn ps-btn-p ps-btn-peq" onclick="PS.liberarSom()">Ativar o som</button>');
  if(!c.aceitando) aviso('erro', '<b>Pedidos pausados.</b> O cliente vê o cardápio, mas não consegue pedir.');
  el.innerHTML = av.join('');
  el.hidden = !av.length;
}

function sincronizarChave(){
  const c = cfgPedidosDoSalao();
  const ch = document.getElementById('psRecebendo');
  if(ch) ch.checked = !!c.aceitando;
  const rot = document.getElementById('psRecebendoTxt');
  if(rot) rot.textContent = c.aceitando ? 'Recebendo pedidos' : 'Pedidos pausados';
  const lab = document.querySelector('#tela-pedidos3 .ps-chave');
  if(lab) lab.classList.toggle('ps-pausado', !c.aceitando);
}

/* ── O cartão do pedido ──────────────────────────────────────────────────── */
function cartao(p){
  const [etapa, rotEtapa] = etapaDo(p);
  const passo = passoDo(p);
  const z = prazoDoPedido(p);
  const atrasado = !!(z && z.atraso > 0);
  const mexendo = pedidoMexendo === p.id;
  const itens = (p.itens || []).map(i => {
    const x = linhasDoItem(i);
    const extra = x.linhas.map(l => String(l).trim()).filter(Boolean).join(' · ');
    return `<li><b>${Number(i.quantidade)}x</b> <span>${escapar(x.produto)}${extra ? ` <small>${escapar(extra)}</small>` : ''}${
      i.observacao ? ` <small class="ps-item-obs">${escapar(i.observacao)}</small>` : ''}</span></li>`;
  }).join('');
  return `<article class="ps-card ps-${etapa}${pedidosNovos.has(p.id) ? ' ps-chegou' : ''}${atrasado ? ' ps-atrasado' : ''}" data-pedido="${p.id}">
    <div class="ps-cab">
      <b class="ps-num">#${escapar(String(p.numero))}</b>
      <span class="ps-nome">${escapar(p.nome || '')}</span>
      <span class="ps-quando">${concluido(p) ? horaDoPedido(p.criado_em) : haTempo(p.criado_em)}</span>
    </div>
    <div class="ps-etiquetas"><span class="ps-etapa ps-etapa-st">${escapar(rotEtapa)}</span>${
      atrasado ? `<span class="ps-etapa ps-etapa-atraso">Atrasado ${duracaoCurta(z.atraso)}</span>` : ''}${
      p.taxaACombinar ? '<span class="ps-etapa ps-etapa-taxa">Taxa a combinar</span>' : ''}</div>
    <ul class="ps-itens">${itens}</ul>
    ${p.observacao ? `<p class="ps-obs"><b>Obs.:</b> ${escapar(p.observacao)}</p>` : ''}
    <div class="ps-linha">
      <span>${comoRecebe(p)}${mapaDoPedido(p) && p.entrega === 'entrega'
        ? ` <a class="ps-mapa" href="${mapaDoPedido(p)}" target="_blank" rel="noopener">Ver no mapa</a>` : ''}</span><span class="ps-ponto" aria-hidden="true">·</span><span>${pagamento(p)}</span>
      <b class="ps-total">${real(Number(p.total))}${p.taxaACombinar ? ' <small>+ taxa</small>' : ''}</b>
    </div>
    ${p.taxaACombinar ? '<p class="ps-fora">Bairro fora da lista: ao aceitar, você diz a taxa de entrega.</p>' : ''}
    ${pixRecebido(p)}
    ${zapSaiu(p)}
    <div class="ps-acoes">
      ${passo ? `<button type="button" class="ps-btn ps-btn-p ps-passo" ${mexendo ? 'disabled' : ''}
        onclick="PS.mudar('${p.id}', '${passo[0]}')">${mexendo ? 'Um momento…' : passo[1]}</button>` : ''}
      <button type="button" class="ps-btn ps-detalhes" onclick="PS.detalhes('${p.id}')">Detalhes</button>
    </div>
  </article>`;
}

/* ── A lista: novos primeiro, depois em andamento ───────────────────────── */
function pintarLista(){
  const el = document.getElementById('psLista');
  if(!el) return;
  if(NA_NUVEM && pedidosLista === null){ el.innerHTML = '<p class="ps-vazio">Carregando os pedidos…</p>'; return; }
  const novos = lista().filter(ehNovo).sort(maisAntigoPrimeiro);
  const andando = lista().filter(emAndamento).sort(maisAntigoPrimeiro);
  if(!novos.length && !andando.length){
    el.innerHTML = `<div class="ps-nada">
      <b>Nenhum pedido agora.</b>
      <span>Os pedidos feitos no seu link aparecem aqui sozinhos, com som.</span></div>`;
    return;
  }
  const bloco = (cls, titulo, l) => l.length ? `<section class="ps-bloco ps-bloco-${cls}">
      <h3 class="ps-tit">${titulo} <span class="ps-conta">${l.length}</span></h3>
      <div class="ps-grade">${l.map(cartao).join('')}</div>
    </section>` : '';
  el.innerHTML = bloco('novos', 'Novos', novos) + bloco('andamento', 'Em andamento', andando);
}

/* ── Os concluídos: uma linha, que se abre ─────────────────────────────── */
function pintarFim(){
  const el = document.getElementById('psFim');
  if(!el) return;
  const fim = lista().filter(concluido).sort((a, b) => maisAntigoPrimeiro(b, a));
  if(!fim.length){ el.innerHTML = ''; return; }
  const entregues = fim.filter(p => p.status === 'entregue');
  const cancelados = fim.length - entregues.length;
  const soma = entregues.reduce((s, p) => s + Number(p.total || 0), 0);
  el.innerHTML = `<button type="button" class="ps-fim-linha" aria-expanded="${PS.concluidos}" onclick="PS.verConcluidos()">
      <span><b>Concluídos nas últimas 24 horas:</b> ${plural(entregues.length, 'entregue', 'entregues')} · ${real(soma)}${
        cancelados ? ' · ' + plural(cancelados, 'cancelado', 'cancelados') : ''}</span>
      <span class="ps-fim-ver">${PS.concluidos ? 'Esconder' : 'Ver'}</span></button>
    ${PS.concluidos ? `<ul class="ps-fim-lista">${fim.map(p => {
      const [etapa, rot] = etapaDo(p);
      return `<li><button type="button" class="ps-fim-item ps-${etapa}" onclick="PS.detalhes('${p.id}')">
          <b>#${escapar(String(p.numero))}</b><span class="ps-fim-nome">${escapar(p.nome || '')}</span>
          <span class="ps-fim-st">${escapar(rot)} · ${horaDoPedido(p.entregue_em || p.cancelado_em || p.criado_em)}</span>
          <span class="ps-fim-val">${real(Number(p.total))}</span></button></li>`;
    }).join('')}</ul>` : ''}`;
}

/* ── Ajustes: o que saiu do alto da tela, numa janela ───────────────────── */
function ajustesHtml(){
  const c = cfgPedidosDoSalao();
  const t = c.tempo || '';
  const outro = t && !TEMPOS_ENTREGA.includes(t);
  const marca = v => v ? 'checked' : '';
  const tempo = souGestor()
    ? TEMPOS_ENTREGA.map(x => `<button type="button" class="btn btn-peq${t === x ? ' btn-p' : ''}" aria-pressed="${t === x}"
        data-t="${x}" onclick="PS.tempo(this.dataset.t)">${x}</button>`).join('')
      + `<button type="button" class="btn btn-peq${outro ? ' btn-p' : ''}" aria-pressed="${!!outro}" onclick="PS.outroTempo()">${
        outro ? escapar(t) + ' ✎' : 'Outro'}</button>`
    : `<b>${t ? escapar(t) : 'não definido'}</b> <span class="ajuda">Quem muda é o dono ou quem administra.</span>`;
  return `<div class="ps-ajustes" id="psAjustes">
    <h4>Neste aparelho</h4>
    <label class="check"><input type="checkbox" ${marca(alarmeLigado())} onchange="PS.alarme(this.checked)">
      <span>Som até aceitar</span></label>
    <label class="check"><input type="checkbox" ${marca(autoImprimirLigado())} onchange="PS.autoImprimir(this.checked)">
      <span>Imprimir sozinho</span></label>
    <label class="check"><input type="checkbox" ${marca(telaAcesaLigada() && telaAcesaPossivel())} onchange="PS.telaAcesa(this.checked)">
      <span>Manter a tela acesa</span></label>
    <p class="ajuda">Valem só para este celular, tablet ou computador.</p>
    <h4>Tempo de entrega</h4>
    <div class="ps-ajustes-tempo">${tempo}</div>
    <p class="ajuda">O cliente vê no link, com a hora prevista.</p>
    <h4>Mais</h4>
    <div class="ps-ajustes-bts">
      <button type="button" class="btn btn-peq" onclick="fecharModal(); abrirConfigPedidos()">Entrega e pagamento</button>
      <button type="button" class="btn btn-peq" onclick="fecharModal(); abrirAcertoEntregadores('hoje')">Entregadores</button>
      <button type="button" class="btn btn-peq" onclick="fecharModal(); PS.atualizar()">Atualizar a lista</button>
    </div>
  </div>`;
}
function redesenharAjustes(){
  const el = document.getElementById('psAjustes');
  if(el) el.outerHTML = ajustesHtml();
}

/* ── Desenhar ────────────────────────────────────────────────────────────── */
function desenhar(){
  const raiz = document.getElementById('psRaiz');
  if(!raiz) return;
  montar(raiz);
  sincronizarChave();
  pintarAvisos();
  pintarLista();
  pintarFim();
  segurarTela();
  // Como nas outras telas: viu a tela, o destaque de "chegou agora" some na próxima volta.
  clearTimeout(PS.limparNovos);
  PS.limparNovos = setTimeout(() => pedidosNovos.clear(), 15000);
}

Object.assign(PS, {
  pintar(){ desenhar(); carregarPedidos(); },
  desenhar,
  aposCarregar(){ if(naTela()) desenhar(); },
  async mudar(id, st){
    const pronto = mudarPedido(id, st);
    if(naTela()) desenhar();          // mostra o "Um momento…" enquanto o banco responde
    try{ await pronto; }
    finally{ if(naTela()) desenhar(); }
  },
  // Tudo do pedido, com cancelar, imprimir e WhatsApp: a janela do Quadro.
  detalhes(id){ if(global.P2) P2.detalhes(id); },
  recebendo(v){ alternarRecebendo(v); desenhar(); },
  liberarSom(){ liberarSom(); setTimeout(() => { if(naTela()) desenhar(); }, 300); },
  ajustes(){ abrirModal('Ajustes dos pedidos', ajustesHtml(), [['Fechar', 'fecharModal()', 'btn-p']]); },
  alarme(v){ alternarAlarme(v); redesenharAjustes(); desenhar(); },
  autoImprimir(v){ alternarAutoImprimir(v); redesenharAjustes(); },
  telaAcesa(v){ alternarTelaAcesa(v); redesenharAjustes(); },
  tempo(t){ escolherTempoEntrega(t); redesenharAjustes(); },
  outroTempo(){ outroTempoEntrega(); redesenharAjustes(); },
  atualizar(){
    return umaVez('ps:atualizar', null, async () => { await carregarPedidos(); desenhar(); });
  },
  verConcluidos(){ PS.concluidos = !PS.concluidos; pintarFim(); },
});

global.PS = PS;
})(window);
