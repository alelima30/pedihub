/* ===========================================================================
   PediHub — a conta dos complementos (a mesma no link e no painel)

   O banco confere tudo de novo no pedido (`preco_com_opcoes`, 91). Esta é a
   PRÉVIA, e por isso mora num arquivo só: o link do cliente e o Novo pedido
   do painel mostravam cada um a sua cópia, e duas cópias de uma conta de
   dinheiro cedo ou tarde discordam.

   A escolha de um item é `sel`: { idDoGrupo: [ids das opções] }. No grupo que
   REPETE (91, "2x leite em pó"), a mesma opção aparece tantas vezes quantas
   foram pedidas; nos outros, uma vez só.

   OS GRÁTIS DO ITEM (90 e 91). O item pode ter "N grátis no total"
   (`gratisTotal`, repetido em cada grupo). Contam todas as unidades dos grupos
   que entram na conta (e que somam). As de R$ 0 gastam os grátis primeiro e não
   podem passar do limite (não há o que cobrar); as com preço ocupam o que
   sobrar, as mais caras antes, e o resto é cobrado: "4 grátis; do 5º em
   diante, R$ 2,00 cada".
   =========================================================================== */
(function(){
  const num = v => Number(v || 0);
  const somaDe = l => l.reduce((a, b) => a + b, 0);

  function teto(grupos){
    const n = num(((grupos || [])[0] || {}).gratisTotal);
    return n > 0 ? n : null;
  }
  // O grupo entra na conta dos grátis (meio a meio, não: lá o preço é outro).
  const contaGratis = g => g.contaGratis !== false && (g.regra || 'soma') === 'soma';
  /* ⚠ O BANCO AINDA SEM O 91. O grupo vem sem a chave `repetir`, e o banco
     ainda conta só as opções de R$ 0 (as pagas, sempre cobradas). A prévia
     segue o banco que está no ar: se mostrasse a regra nova, a Nutella
     apareceria grátis no link e viria cobrada no pedido. */
  const regraNova = grupos => (grupos || []).some(g => g && 'repetir' in g);
  // A opção entra na conta: na regra nova, tudo do grupo; na antiga, só as de R$ 0.
  const contaOpcao = (grupos, g, o) => contaGratis(g) && (regraNova(grupos) || !num(o.preco));
  const repete = g => !!g.repetir && (g.regra || 'soma') === 'soma' && num(g.max) > 1;

  /* O TAMANHO (Média, Grande). "Aparecer só Grande e R$ 38,00, e não 30 + 8."
     O grupo chamado Tamanho, de uma escolha só e que soma, é parte do preço
     do item, não um adicional: cada opção mostra o preço cheio (Média
     R$ 30,00, Grande R$ 38,00) e, no pedido, a escolha sai só "Grande", sem
     o "+ R$ 8,00"; a conta "+ adicionais" fica só para os adicionais de
     verdade. Vale para qualquer casa: a regra é o nome do grupo, como no
     Brinde. Grupo de tamanho sem nenhuma opção paga fica como sempre. */
  const semAc = t => String(t || '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
  const nomeDeTamanho = nome => semAc(nome).includes('tamanho');
  const ehTamanho = g => !!g && nomeDeTamanho(g.nome) && num(g.max) === 1 && (g.regra || 'soma') === 'soma'
    && (g.opcoes || []).some(o => o && o.ativo !== false && num(o.preco) > 0);
  // O preço cheio ao lado da opção do tamanho: o preço do item mais a opção. Fora do tamanho, null.
  function precoDoTamanho(g, o, base){
    return ehTamanho(g) ? Math.round((num(base) + num(o && o.preco)) * 100) / 100 : null;
  }
  /* No detalhe (do pedido ou da escolha): a escolha do tamanho entra no
     preço base do item e sai da conta dos adicionais. Só quando é uma
     escolha só, inteira e cobrada (nada de grátis no meio). */
  function comTamanho(d){
    if(!d) return d;
    let extra = 0, nome = '';
    for(const g of d.grupos || []){
      if(!nomeDeTamanho(g.grupo) || g.itens.length !== 1) continue;
      const i = g.itens[0];
      if(i.qtd !== 1 || i.cobrado == null || i.gratis || !(i.preco > 0)) continue;
      i.cheio = true; extra += i.cobrado; nome = nome || i.nome;
    }
    if(!nome) return d;
    d.tamanho = nome;
    d.cobrado = Math.round((d.cobrado - extra) * 100) / 100;
    if(d.base != null) d.base = Math.round((d.base + extra) * 100) / 100;
    return d;
  }

  // Quantas vezes a opção está escolhida no grupo.
  function qtd(sel, g, oid){
    const s = (sel || {})[g.id] || [];
    const n = s.filter(x => x === oid).length;
    return repete(g) ? n : Math.min(n, 1);
  }
  // As unidades do grupo, na ordem das opções: [{ o, qtd }].
  function unidades(g, sel){
    return (g.opcoes || []).map(o => ({ o, qtd: qtd(sel, g, o.id) })).filter(u => u.qtd > 0);
  }
  const unidadesNoGrupo = (g, sel) => somaDe(unidades(g, sel).map(u => u.qtd));

  /* A conta dos grátis: quantos foram usados, quanto sai de desconto e se
     passou do limite com opções de R$ 0. Sem limite no item: null. */
  function gratis(grupos, sel){
    const t = teto(grupos); if(!t) return null;
    let zeros = 0, total = 0; const precos = [];
    for(const g of grupos || []){
      if(!contaGratis(g)) continue;
      for(const u of unidades(g, sel)){
        if(u.o.ativo === false || !contaOpcao(grupos, g, u.o)) continue;
        total += u.qtd;
        if(!num(u.o.preco)) zeros += u.qtd;
        else for(let i = 0; i < u.qtd; i++) precos.push(num(u.o.preco));
      }
    }
    precos.sort((a, b) => b - a);
    const desconto = somaDe(precos.slice(0, Math.max(0, t - zeros)));
    return { teto: t, unidades: total, usados: Math.min(total, t), cobrados: Math.max(0, total - t),
             zeros, desconto: Math.round(desconto * 100) / 100, passou: zeros > t };
  }

  /* O preço do item com as escolhas, o texto ("Adicionais: 2x Leite em pó,
     Paçoca · Calda: Chocolate"), a lista de ids para o pedido e o que falta. */
  function calcular(grupos, sel, base){
    let preco = num(base); const partes = [], ids = []; let falta = null;
    for(const g of grupos || []){
      const us = unidades(g, sel).filter(u => u.o.ativo !== false);
      const n = somaDe(us.map(u => u.qtd));
      if(n < num(g.min) && !falta)
        falta = num(g.min) === 1 ? `Escolha ${String(g.nome).toLowerCase()}.`
              : `Em "${g.nome}", escolha pelo menos ${g.min}.`;
      if(!n) continue;
      const v = us.map(u => num(u.o.preco));
      preco += g.regra === 'maior' ? Math.max(...v)
             : g.regra === 'media' ? somaDe(v) / v.length
             : somaDe(us.map(u => num(u.o.preco) * u.qtd));
      const k = us.length;
      const fr = k === 2 ? '½' : k === 3 ? '⅓' : k === 4 ? '¼' : '1/' + k;
      partes.push(g.nome + ': ' + (g.regra !== 'soma' && k > 1
        ? us.map(u => fr + ' ' + u.o.nome).join(', ')
        : us.map(u => (u.qtd > 1 ? u.qtd + 'x ' : '') + u.o.nome).join(', ')));
      us.forEach(u => { for(let i = 0; i < u.qtd; i++) ids.push(u.o.id); });
    }
    const gr = gratis(grupos, sel);
    if(gr){
      preco -= gr.desconto;
      if(gr.passou && !falta) falta = `São até ${gr.teto} grátis no total neste item.`;
    }
    return { preco: Math.round(preco * 100) / 100, texto: partes.join(' · '), ids, falta, gratis: gr };
  }

  /* A escolha com que a folha abre. Grupo OBRIGATÓRIO com uma opção só (o
     brinde do combo: "Brinde: Fanta Laranja 2L") já vem marcado: não há o
     que escolher, e assim ele não fica de fora do pedido. O resto, vazio. */
  function deSaida(grupos){
    const sel = {};
    for(const g of grupos || []){
      const ativas = (g.opcoes || []).filter(o => o.ativo !== false);
      if(num(g.min) >= 1 && ativas.length === 1)
        sel[g.id] = Array(repete(g) ? Math.max(1, Math.min(num(g.min), num(g.max))) : 1).fill(ativas[0].id);
    }
    return sel;
  }

  /* O que fica ao lado do nome do grupo. "Incluso" no obrigatório de uma
     opção só (o brinde, que já vem marcado); "escolha 2" quando o mínimo e o
     máximo são iguais, e não "de 2 a 2". */
  function regraDoGrupo(g){
    const min = num(g.min), max = num(g.max);
    if(min >= 1 && (g.opcoes || []).filter(o => o.ativo !== false).length === 1) return 'Incluso';
    if(min >= 1) return min === max || max === 1 ? 'Obrigatório · escolha ' + max : 'Obrigatório · de ' + min + ' a ' + max;
    return 'Opcional · até ' + max;
  }

  /* Tocar numa opção de um grupo que NÃO repete: marca, desmarca, ou troca
     (grupo de um). Devolve a escolha nova, ou { bloqueado } quando passaria
     dos grátis com uma opção de R$ 0. Cheio (o máximo do grupo), não muda. */
  function alternar(grupos, sel, gid, oid){
    const g = (grupos || []).find(x => x.id === gid); if(!g) return { sel };
    let s = (sel[gid] || []).filter((x, i, a) => a.indexOf(x) === i);
    if(s.includes(oid)) s = s.filter(x => x !== oid);
    else if(num(g.max) === 1) s = [oid];
    else if(s.length < num(g.max)) s = s.concat(oid);
    const nova = Object.assign({}, sel, { [gid]: s });
    const gr = gratis(grupos, nova);
    if(gr && gr.passou) return { sel, bloqueado: true };
    return { sel: nova };
  }
  /* − e + num grupo que repete. Respeita o máximo do grupo (em unidades) e
     não deixa as de R$ 0 passarem dos grátis. */
  function somar(grupos, sel, gid, oid, delta){
    const g = (grupos || []).find(x => x.id === gid); if(!g) return { sel };
    let s = (sel[gid] || []).slice();
    if(delta < 0){
      const i = s.lastIndexOf(oid); if(i < 0) return { sel };
      s.splice(i, 1);
    }else{
      if(s.length >= num(g.max)) return { sel, cheio: true };
      s.push(oid);
    }
    const nova = Object.assign({}, sel, { [gid]: s });
    const gr = gratis(grupos, nova);
    if(delta > 0 && gr && gr.passou) return { sel, bloqueado: true };
    return { sel: nova };
  }
  /* A opção de R$ 0 que passaria dos grátis fica PARADA: acabados os grátis,
     as de R$ 0 que faltam não entram (as pagas, sim, cobrando). No grupo de
     um, trocar uma de R$ 0 por outra não muda a conta, e a troca passa. */
  function parada(grupos, sel, g, o){
    if(!teto(grupos) || !contaGratis(g) || num(o.preco)) return false;
    const gr = gratis(grupos, sel);
    if(repete(g)) return gr.zeros >= gr.teto;
    if(qtd(sel, g, o.id)) return false;
    if(num(g.max) === 1 && (g.opcoes || []).some(x => !num(x.preco) && qtd(sel, g, x.id))) return false;
    return gr.zeros >= gr.teto;
  }
  // O + do grupo que repete: chegou ao máximo do grupo.
  const grupoCheio = (g, sel) => unidadesNoGrupo(g, sel) >= num(g.max);

  /* O preço que aparece ao lado da opção. Nos grupos da conta, enquanto
     sobra grátis, "grátis"; depois, o preço. Fora da conta, sempre o preço.
     Devolve o número (0 = grátis) ou null quando não há o que mostrar. */
  function custoAoLado(grupos, sel, g, o){
    const p = num(o.preco), gr = gratis(grupos, sel);
    if(gr && contaOpcao(grupos, g, o)) return gr.unidades < gr.teto ? 0 : (p || 0);
    return p || null;
  }

  // "Adicionais, Calda e Frutas": os grupos que entram na conta.
  function gruposDaConta(grupos){
    const nomes = (grupos || []).filter(g => (g.opcoes || []).some(o => contaOpcao(grupos, g, o))).map(g => g.nome);
    return nomes.length > 1 ? nomes.slice(0, -1).join(', ') + ' e ' + nomes[nomes.length - 1] : nomes.join('');
  }
  /* O que o cliente tem direito, numa frase: "Você tem 4 grátis somando
     Adicionais, Calda e Frutas. Do 5º em diante, cada um custa R$ 2,00.
     Premium é cobrado à parte." `real` formata o dinheiro (cada tela tem o
     seu). Texto puro: quem mostra escapa. */
  function direito(grupos, real){
    const t = teto(grupos); if(!t) return '';
    const conta = (grupos || []).filter(g => (g.opcoes || []).some(o => contaOpcao(grupos, g, o)));
    const todos = conta.flatMap(g => (g.opcoes || []).filter(o => o.ativo !== false && contaOpcao(grupos, g, o))
      .map(o => num(o.preco)));
    const precos = [...new Set(todos.filter(Boolean))], temZero = todos.some(p => !p);
    let f = `Você tem ${t} ${t === 1 ? 'item grátis' : 'itens grátis'}`
          + (conta.length ? ` somando ${gruposDaConta(grupos)}` : '') + '.';
    // Um preço só, e nenhum de R$ 0: "cada um custa R$ 2,00". Misturado: "o preço ao lado".
    if(precos.length === 1 && !temZero) f += ` Do ${t + 1}º em diante, cada um custa ${real(precos[0])}.`;
    else if(precos.length) f += ` Do ${t + 1}º em diante, cada um custa o preço ao lado.`;
    const aParte = (grupos || []).filter(g => (g.opcoes || [])
      .some(o => num(o.preco) && o.ativo !== false && !contaOpcao(grupos, g, o))).map(g => g.nome);
    if(aParte.length)
      f += ` ${aParte.length > 1 ? aParte.slice(0, -1).join(', ') + ' e ' + aParte[aParte.length - 1] + ' são cobrados'
                                 : aParte[0] + ' é cobrado'} à parte.`;
    return f;
  }

  /* O nome de um item com complementos, separado para mostrar organizado.
     "AÇAÍ 300 ML — Adicionais: Leite condensado, 2x Leite em pó · Calda:
     Chocolate" (o banco grava com travessão; o carrinho escreve com ·) vira
     { produto: 'AÇAÍ 300 ML', grupos: [{ grupo: 'Adicionais', itens:
     [{ nome: 'Leite condensado', qtd: 1 }, { nome: 'Leite em pó', qtd: 2 }] },
     …] }. Item sem complemento: grupos vazio, e o nome inteiro no produto. */
  function separar(nome){
    const s = String(nome || '');
    let produto, resto;
    const i = s.indexOf(' — ');
    if(i >= 0){ produto = s.slice(0, i); resto = s.slice(i + 3); }
    else{
      const j = s.indexOf(' · ');
      if(j < 0 || s.indexOf(': ', j) < 0) return { produto: s, grupos: [] };
      produto = s.slice(0, j); resto = s.slice(j + 3);
    }
    const grupos = resto.split(' · ').map(parte => {
      const k = parte.indexOf(': ');
      const lista = (k > 0 ? parte.slice(k + 2) : parte).split(', ').filter(Boolean).map(x => {
        const m = /^(\d+)x (.+)$/.exec(x);
        return m ? { nome: m[2], qtd: Number(m[1]) } : { nome: x, qtd: 1 };
      });
      return { grupo: k > 0 ? parte.slice(0, k) : '', itens: lista };
    }).filter(g => g.itens.length);
    return { produto, grupos };
  }
  /* O mesmo, em linhas de texto (impressão e WhatsApp): o produto, e cada
     grupo numa linha, "Adicionais: Leite condensado, 2x Leite em pó". */
  function linhasDoNome(nome){
    const x = separar(nome);
    return { produto: x.produto, linhas: x.grupos.map(g => (g.grupo ? g.grupo + ': ' : '')
      + g.itens.map(i => (i.qtd > 1 ? i.qtd + 'x ' : '') + i.nome).join(', ')) };
  }

  /* O item de um PEDIDO com o detalhe do 92: cada escolha com quanto saiu de
     graça e quanto foi cobrado, como o banco gravou. Pedido de antes do 92
     (sem o detalhe): null, e quem mostra usa o separar() do nome. `base` é o
     preço do produto sem os complementos (só quando todos os grupos somam). */
  function detalheDoPedido(item){
    const ops = item && Array.isArray(item.opcoes) ? item.opcoes : null;
    if(!ops || !ops.length || !ops.some(g => g && Array.isArray(g.itens))) return null;
    const grupos = ops.filter(g => g && Array.isArray(g.itens)).map(g => ({
      grupo: String(g.grupo || ''), teto: num(g.gratisDoItem) || null,
      itens: g.itens.map(i => ({ nome: String(i.nome || ''), qtd: num(i.qtd) || 1, preco: num(i.preco),
                                  gratis: num(i.gratis), cobrado: i.cobrado == null ? null : num(i.cobrado) })),
    }));
    const todos = grupos.flatMap(g => g.itens);
    const cobrado = Math.round(somaDe(todos.map(i => i.cobrado || 0)) * 100) / 100;
    return comTamanho({ produto: separar(item.nome).produto, grupos, cobrado,
             teto: (grupos.find(g => g.teto) || {}).teto || null,
             base: todos.every(i => i.cobrado != null) ? Math.round((num(item.preco) - cobrado) * 100) / 100 : null });
  }
  /* Ao lado da escolha, no pedido: "grátis", "+ R$ 2,00" ou, quando parte
     saiu de graça e parte não, "1 grátis, 1 a R$ 2,00". R$ 0 fora da conta
     (o "sem cebola") e grupo que não soma (o sabor da pizza, que vale pelo
     maior): nada. `real` formata o dinheiro. */
  function rotuloDoCusto(i, real){
    if(i.cobrado == null || i.cheio) return '';   // o tamanho já está no preço do item
    if(!i.preco && !i.gratis) return '';
    if(i.gratis >= i.qtd) return 'grátis';
    if(!i.gratis) return '+ ' + real(i.cobrado);
    return i.gratis + ' grátis, ' + (i.qtd - i.gratis) + ' a ' + real(i.preco);
  }
  // A classe da etiqueta: grátis (verde), pago, metade de cada.
  const tipoDoCusto = i => i.cobrado == null || i.cheio ? '' : i.gratis >= i.qtd && (i.preco || i.gratis) ? 'gratis'
                        : i.gratis ? 'misto' : i.preco ? 'pago' : '';
  // "Adicionais · 4 grátis, 2 cobrados": a conta do grupo que entra nos grátis.
  function contaDoGrupo(g){
    if(!g.teto) return '';
    const gr = somaDe(g.itens.map(i => Math.min(i.gratis, i.qtd)));
    const pg = somaDe(g.itens.map(i => i.preco ? i.qtd - Math.min(i.gratis, i.qtd) : 0));
    return gr + ' grátis' + (pg ? ', ' + pg + (pg === 1 ? ' cobrado' : ' cobrados') : '');
  }
  // "AÇAÍ 500 ML R$ 24,00 + adicionais R$ 4,00": de onde sai o preço do item.
  // Com tamanho: "CALAFRANGO Grande R$ 38,00 + adicionais R$ 5,00"; só o tamanho, nada.
  const contaDoItem = (d, real) => d && d.base != null && d.cobrado
    ? d.produto + (d.tamanho ? ' ' + d.tamanho : '') + ' ' + real(d.base) + ' + adicionais ' + real(d.cobrado) : '';
  /* O mesmo, em linhas de texto (a notinha e o WhatsApp): o grupo com a conta,
     cada escolha com o custo, e a conta do item à parte. */
  function linhasDoPedido(item, real){
    const d = detalheDoPedido(item);
    if(!d) return Object.assign({ conta: '' }, linhasDoNome(item && item.nome));
    const linhas = [];
    for(const g of d.grupos){
      const c = contaDoGrupo(g);
      linhas.push(g.grupo + (c ? ' (' + c + ')' : '') + ':');
      for(const i of g.itens){
        const r = rotuloDoCusto(i, real);
        linhas.push('  ' + (i.qtd > 1 ? i.qtd + 'x ' : '') + i.nome + (r ? ' (' + r + ')' : ''));
      }
    }
    return { produto: d.produto, linhas, conta: contaDoItem(d, real) };
  }

  /* A MESMA conta do banco (preco_com_opcoes, 92), feita na escolha: cada
     opção com quantas unidades saíram de graça e quanto foi cobrado. É o que o
     carrinho do cliente mostra antes de mandar o pedido, no mesmo formato do
     detalheDoPedido. A ordem dos grátis é a do banco: as de R$ 0 primeiro,
     depois as mais caras, e no empate o grupo, a opção e o nome. */
  function detalheDaEscolha(grupos, sel, base, produto){
    const t = teto(grupos);
    const lista = [];
    (grupos || []).forEach((g, gi) => {
      if(!t || !contaGratis(g)) return;
      unidades(g, sel).forEach(u => {
        if(u.o.ativo === false || !contaOpcao(grupos, g, u.o)) return;
        const oi = (g.opcoes || []).indexOf(u.o);
        for(let i = 0; i < u.qtd; i++)
          lista.push({ id: u.o.id, gi, oi, nome: String(u.o.nome || ''), preco: num(u.o.preco) });
      });
    });
    lista.sort((a, b) => (b.preco === 0) - (a.preco === 0) || b.preco - a.preco
      || a.gi - b.gi || a.oi - b.oi || a.nome.localeCompare(b.nome));
    const livres = {};
    lista.slice(0, t || 0).forEach(x => { livres[x.id] = (livres[x.id] || 0) + 1; });
    const gs = [];
    for(const g of grupos || []){
      const us = unidades(g, sel).filter(u => u.o.ativo !== false);
      if(!us.length) continue;
      const soma = (g.regra || 'soma') === 'soma';
      gs.push({ grupo: String(g.nome || ''), teto: t && contaGratis(g) ? t : null,
        itens: us.map(u => {
          const gr = Math.min(livres[u.o.id] || 0, u.qtd);
          return { nome: String(u.o.nome || ''), qtd: u.qtd, preco: num(u.o.preco), gratis: gr,
                   cobrado: soma ? Math.round(num(u.o.preco) * (u.qtd - gr) * 100) / 100 : null };
        }) });
    }
    if(!gs.length) return null;
    const todos = gs.flatMap(g => g.itens);
    return comTamanho({ produto: String(produto || ''), grupos: gs, teto: t,
             cobrado: Math.round(somaDe(todos.map(i => i.cobrado || 0)) * 100) / 100,
             base: todos.every(i => i.cobrado != null) ? num(base) : null });
  }
  /* O detalhe em HTML: o produto, cada grupo com a conta ("4 grátis, 1
     cobrado") e cada escolha com a etiqueta "grátis" ou "+ R$ 2,00", e
     embaixo de onde sai o preço. O mesmo desenho no cartão do atendente, no
     carrinho e no acompanhamento do cliente. `esc` escapa (todo texto passa
     por ele) e `real` formata o dinheiro. */
  function htmlDoDetalhe(d, esc, real, qtd){
    const etiqueta = o => {
      const r = rotuloDoCusto(o, real), tipo = tipoDoCusto(o);
      return '<span class="it-op' + (tipo ? ' it-' + tipo : '') + '">' + (o.qtd > 1 ? '<b>' + o.qtd + 'x</b> ' : '')
        + esc(o.nome) + (r ? ' <i class="it-custo">' + esc(r) + '</i>' : '') + '</span>';
    };
    const conta = contaDoItem(d, real);
    return esc(d.produto) + '<span class="it-ops">' + d.grupos.map(g => {
      const c = contaDoGrupo(g);
      return '<span class="it-op-grupo"><em>' + esc(g.grupo)
        + (c ? ' <span class="it-conta-grupo">· ' + esc(c) + '</span>' : '') + '</em>'
        + g.itens.map(etiqueta).join('') + '</span>';
    }).join('') + (conta ? '<span class="it-conta">' + (qtd > 1 ? 'Cada: ' : '') + esc(conta) + '</span>' : '')
      + '</span>';
  }

  window.Opcoes = { teto, contaGratis, repete, qtd, unidadesNoGrupo, gratis, calcular,
                    deSaida, regraDoGrupo, alternar, ehTamanho, precoDoTamanho, somar, parada, grupoCheio, custoAoLado, gruposDaConta, direito,
                    separar, linhasDoNome, detalheDoPedido, rotuloDoCusto, tipoDoCusto, contaDoGrupo,
                    contaDoItem, linhasDoPedido, detalheDaEscolha, htmlDoDetalhe };
})();
