/* ===========================================================================
   PediHub — o WhatsApp da lanchonete, conectado pela Meta (101)

   JavaScript puro, sem nada do Deno nem do Node: o MESMO arquivo roda na
   função de borda `whatsapp-conectar`, no worker `enviar-notificacoes` e na
   bancada de testes, que troca o `fetch` por uma Meta de mentira. Assim o
   que o teste aprova é exatamente o que vai para o ar.

   Tudo o que vem de fora chega por `ctx`:
     ctx.fetch   o fetch (o de verdade, ou o falso da bancada)
     ctx.rpc     chama uma função do banco como SERVIDOR (service_role)
     ctx.env     appId, appSecret, versao (v27.0), idioma (pt_BR), graph
                 (https://graph.facebook.com, ou a Meta falsa)

   ── COMO A CASA CONECTA ──────────────────────────────────────────────────
   O painel abre o "cadastro incorporado" da Meta (o FB.login com a
   configuração do PediHub). A casa entra com o Facebook, escolhe o número
   da loja e lê o QR Code com o WhatsApp Business do celular (coexistência:
   o app continua funcionando). A janela devolve ao painel um CÓDIGO de uso
   único, e o painel manda o código para cá. Aqui:
     1. troca o código pelo token da casa (só o servidor tem o App Secret);
     2. confere no próprio token quais contas a casa liberou, e só aceita a
        conta e o número que estão lá (um painel mentiroso não pendura o
        número de outra casa);
     3. assina a conta para os avisos de entregue e lido (o webhook);
     4. registra o número, quando NÃO é coexistência (o número só da API);
     5. cria os modelos de mensagem do pedido na conta da casa (os quatro
        curtos do 101 e os três completos do 102);
     6. grava tudo no banco, com o token numa tabela que só o servidor lê.

   ── ⚠ O QUE NUNCA SAI ────────────────────────────────────────────────────
   O token da casa e o App Secret não voltam ao navegador, nem no erro. O
   erro da Meta vai para o log (sem token); a tela recebe uma frase.
   =========================================================================== */

export const GRAPH = 'https://graph.facebook.com';

/* Os quatro avisos do pedido para o cliente, com o texto de MODELOS.md
   (enviar-notificacoes/MODELOS.md, 7 a 10). A ordem das variáveis é a de
   `variaveis_pedido()` no banco: é um contrato. */
export const MODELOS = {
  pedihub_pedido_confirmado: {
    texto: 'Olá, {{1}}! O {{2}} confirmou o seu pedido #{{3}}.\n\n💰 Total: {{4}}\n⏱️ Previsão: {{5}}\n\nObrigado pela preferência!',
    exemplo: ['Bruna', 'Lanche do Zé', '12', 'R$ 58,00', '40 a 60 min'] },
  pedihub_pedido_a_caminho: {
    texto: 'Olá, {{1}}! O seu pedido #{{2}} saiu para entrega.\n\n🏪 {{3}}\n\nAté já!',
    exemplo: ['Bruna', '12', 'Lanche do Zé'] },
  pedihub_pedido_pronto: {
    texto: 'Olá, {{1}}! O seu pedido #{{2}} está pronto para retirar.\n\n🏪 {{3}}\n\nAté já!',
    exemplo: ['Bruna', '12', 'Lanche do Zé'] },
  pedihub_pedido_cancelado: {
    texto: 'Olá, {{1}}. O pedido #{{2}} foi cancelado.\n\n🏪 {{3}}\nMotivo: {{4}}\n\nQualquer dúvida, fale com o estabelecimento.',
    exemplo: ['Bruna', '12', 'Lanche do Zé', 'acabou a massa'] },

  /* Os COMPLETOS (102): o pedido inteiro, com o botão "Acompanhar o pedido".
     A ordem das variáveis é a de `aviso_completo()` no banco. A Meta não
     aceita quebra de linha dentro de um valor: os itens vêm numa linha só,
     separados por " · ". Enquanto um destes está em análise, sai o curto. */
  pedihub_pedido_completo: {
    texto: '✅ *Pedido confirmado!*\n\nOlá, {{1}}! O seu pedido #{{2}} foi confirmado.\n\n🏪 {{3}}\n🧾 Itens: {{4}}\n📍 {{5}}\n💳 Pagamento: {{6}}\n💰 Total: {{7}}\n⏱️ Previsão: {{8}}\n\nObrigado pela preferência!',
    exemplo: ['Bruna', '12', 'Lanche do Zé', '1x X-Salada, obs.: sem cebola (R$ 22,00) · 1x Milk-shake, Sabor: Morango (R$ 18,00)',
      'Entrega: Rua das Flores, 120 · Cidade Nova', 'Dinheiro, troco para R$ 50,00', 'R$ 45,00 (com R$ 5,00 de entrega)', '30 min'],
    botao: true },
  pedihub_pedido_saiu: {
    texto: '🛵 *Seu pedido saiu para entrega!*\n\nOlá, {{1}}! O pedido #{{2}} já está a caminho.\n\n🏪 {{3}}\n📍 {{4}}\n💰 Total: {{5}}\n💳 Pagamento: {{6}}\n\nAté já!',
    exemplo: ['Bruna', '12', 'Lanche do Zé', 'Entrega: Rua das Flores, 120 · Cidade Nova', 'R$ 45,00', 'Dinheiro, troco para R$ 50,00'],
    botao: true },
  pedihub_pedido_retirar: {
    texto: '✅ *Seu pedido está pronto para retirada!*\n\nOlá, {{1}}! O pedido #{{2}} já está pronto. Pode vir buscar.\n\n🏪 {{3}}\n📍 {{4}}\n💰 Total: {{5}}\n💳 Pagamento: {{6}}\n\nAté já!',
    exemplo: ['Bruna', '12', 'Lanche do Zé', 'Retirar em: Rua Principal, 45 · Centro', 'R$ 40,00', 'Pix, já pago'] },
};

/* O botão "Acompanhar o pedido": o endereço do link do cliente, com o código
   do pedido no fim (a Meta só deixa a parte variável no fim). O cardápio
   acha a casa pelo código (cardapio.html, tokenDoPedidoNoLink). */
export const SITE = 'https://pedihubgestao.com.br';
const urlDoBotao = ctx => ((ctx.env && ctx.env.site) || SITE) + '/cardapio.html?pedido={{1}}';

const versao = ctx => (ctx.env && ctx.env.versao) || 'v27.0';
const idioma = ctx => (ctx.env && ctx.env.idioma) || 'pt_BR';
const base = ctx => ((ctx.env && ctx.env.graph) || GRAPH) + '/' + versao(ctx);

/* Uma chamada à Graph API. Erro vira exceção com o código da Meta (e nunca
   com o token: ele vai no cabeçalho, e o cabeçalho não entra na mensagem). */
async function graph(ctx, caminho, { metodo = 'GET', token, corpo, query } = {}) {
  const u = new URL(base(ctx) + caminho);
  for (const [k, v] of Object.entries(query || {})) u.searchParams.set(k, v);
  const headers = { 'Content-Type': 'application/json' };
  if (token) headers.Authorization = 'Bearer ' + token;
  const r = await ctx.fetch(u.toString(), {
    method: metodo, headers, body: corpo ? JSON.stringify(corpo) : undefined });
  const dados = await r.json().catch(() => ({}));
  if (!r.ok || dados.error) {
    const er = dados.error || {};
    const e = new Error('Meta ' + metodo + ' ' + caminho.split('?')[0].replace(/\d{6,}/g, '…') + ': '
      + (er.code || r.status) + ' ' + String(er.message || '').slice(0, 160));
    e.codigo = String(er.code || r.status);
    e.sub = er.error_subcode ? String(er.error_subcode) : '';
    /* O motivo que a Meta escreveu ("Parameter of type text is missing…").
       Sem ele, o código 100 diz só "algum dado não confere" e ninguém sabe
       qual. Não leva o token: ele vai no cabeçalho, e a Meta não o repete. */
    e.detalhe = String((er.error_data && er.error_data.details) || er.error_user_msg || er.message || '')
      .replace(/\s+/g, ' ').trim().slice(0, 200);
    throw e;
  }
  return dados;
}

const so = v => String(v == null ? '' : v).replace(/\D/g, '');
const resposta = (status, corpo) => ({ status, corpo });

/* As frases que a casa lê. Quando a frase não explica tudo, vai junto o
   motivo que a Meta escreveu (e.detalhe), para o suporte saber o que houve. */
export function fraseDoErro(e) {
  const c = String((e && e.codigo) || '');
  const meta = e && e.detalhe ? ' Motivo da Meta: ' + e.detalhe : '';
  if (c === '131042') return 'Falta o cartão na Meta. Cadastre a forma de pagamento da conta do WhatsApp e confira de novo.';
  if (c === '132001') return 'O modelo da mensagem ainda está em análise na Meta. Costuma levar alguns minutos.';
  if (c === '131026' || c === '131030') return 'Este número não recebe mensagens pelo WhatsApp (confira o número).';
  if (c === '190' || c === '10' || c === '200') return 'A conexão com a Meta caiu. Toque em Conectar WhatsApp de novo.';
  if (c === '133010') return 'O número ainda não terminou de conectar na Meta. Tente de novo em alguns minutos.';
  if (c === '133005' || c === '133006') return 'A Meta pediu a confirmação de duas etapas do número. Desconecte e conecte de novo.';
  if (c === '131021') return 'O número do cliente é o mesmo da lanchonete: o WhatsApp não manda mensagem para o próprio número.';
  if (c === '100') return 'A Meta recusou a mensagem: algum dado não confere.' + meta;
  return 'A Meta não aceitou agora. Tente de novo em alguns minutos.' + meta;
}

/* ── 1) CONECTAR ────────────────────────────────────────────────────────── */
/* corpo: { salaoId, code, wabaId?, phoneId?, coexistencia? }
   comoDono(nome, args): chama o banco COMO quem está no painel (o banco diz
   se é dono ou quem administra). */
export async function conectar(ctx, corpo, comoDono) {
  const salao = String((corpo && corpo.salaoId) || '');
  const code = String((corpo && corpo.code) || '');
  if (!/^[0-9a-f-]{36}$/i.test(salao) || !code) return resposta(400, { erro: 'Faltou a resposta da Meta. Tente de novo.' });
  if (!ctx.env.appId || !ctx.env.appSecret) {
    return resposta(503, { erro: 'A conexão com o WhatsApp ainda não foi liberada no PediHub.' });
  }
  try { await comoDono('whatsapp_posso_conectar', { p_salao: salao }); }
  catch (e) { return resposta(403, { erro: 'Só o dono ou quem administra conecta o WhatsApp.' }); }

  let token;
  try {
    const t = await graph(ctx, '/oauth/access_token', { query: {
      client_id: ctx.env.appId, client_secret: ctx.env.appSecret, code } });
    token = t.access_token;
  } catch (e) {
    console.error('whatsapp-conectar: troca do código', e.message);
    return resposta(400, { erro: 'A Meta não confirmou a conexão (o código venceu). Toque em Conectar WhatsApp de novo.' });
  }
  if (!token) return resposta(400, { erro: 'A Meta não confirmou a conexão. Tente de novo.' });

  try {
    /* As contas que a casa liberou para o PediHub, lidas do próprio token. */
    const dbg = await graph(ctx, '/debug_token', { query: {
      input_token: token, access_token: ctx.env.appId + '|' + ctx.env.appSecret } });
    const contas = new Set();
    for (const g of ((dbg.data && dbg.data.granular_scopes) || [])) {
      if (g.scope === 'whatsapp_business_management' || g.scope === 'whatsapp_business_messaging') {
        for (const id of (g.target_ids || [])) contas.add(String(id));
      }
    }
    let waba = so(corpo.wabaId);
    if (waba && !contas.has(waba)) {
      console.error('whatsapp-conectar: conta fora do token');
      return resposta(403, { erro: 'Esta conta do WhatsApp não foi liberada na janela da Meta. Tente de novo.' });
    }
    if (!waba) {
      if (contas.size !== 1) return resposta(400, { erro: 'Escolha uma conta do WhatsApp na janela da Meta.' });
      waba = [...contas][0];
    }

    const nums = await graph(ctx, '/' + waba + '/phone_numbers', { token,
      query: { fields: 'id,display_phone_number,verified_name' } });
    const lista = (nums && nums.data) || [];
    let phone = so(corpo.phoneId);
    const num = phone ? lista.find(n => String(n.id) === phone) : (lista.length === 1 ? lista[0] : null);
    if (!num) return resposta(400, { erro: 'Não achei o número da loja nesta conta do WhatsApp. Tente de novo.' });
    phone = String(num.id);

    await graph(ctx, '/' + waba + '/subscribed_apps', { metodo: 'POST', token });

    /* Número só da API (sem o app no celular): registrar, com um PIN de duas
       etapas guardado no banco. Na coexistência, o número já está no app e
       a Meta pede para NÃO registrar. */
    const coex = !!(corpo && corpo.coexistencia);
    let pin = null;
    if (!coex) {
      pin = String(100000 + Math.floor(Math.random() * 900000));
      await graph(ctx, '/' + phone + '/register', { metodo: 'POST', token,
        corpo: { messaging_product: 'whatsapp', pin } });
    }

    const modelos = await criarModelos(ctx, waba, token);
    await ctx.rpc('whatsapp_loja_gravar', {
      p_salao: salao, p_waba: waba, p_phone: phone,
      p_telefone: num.display_phone_number || null, p_nome: num.verified_name || null,
      p_token: token, p_coexistencia: coex, p_pin: pin, p_modelos: modelos });
    return resposta(200, { ok: true, telefone: num.display_phone_number || null, modelos });
  } catch (e) {
    console.error('whatsapp-conectar: conectar', e.message);
    return resposta(502, { erro: fraseDoErro(e) });
  }
}

/* Cria os modelos na conta da casa (o que já existe fica) e devolve o status
   de cada um na Meta: { nome: 'APPROVED' | 'PENDING' | ... }. */
export async function criarModelos(ctx, waba, token) {
  const atuais = await statusDosModelos(ctx, waba, token);
  for (const [nome, m] of Object.entries(MODELOS)) {
    if (atuais[nome]) continue;
    try {
      const r = await graph(ctx, '/' + waba + '/message_templates', { metodo: 'POST', token, corpo: {
        name: nome, language: idioma(ctx), category: 'UTILITY',
        components: [{ type: 'BODY', text: m.texto, example: { body_text: [m.exemplo] } }].concat(m.botao
          ? [{ type: 'BUTTONS', buttons: [{ type: 'URL', text: 'Acompanhar o pedido', url: urlDoBotao(ctx),
                 example: [urlDoBotao(ctx).replace('{{1}}', '6f1c2d3e-4b5a-4c6d-8e7f-901234567890')] }] }]
          : []) } });
      atuais[nome] = String(r.status || 'PENDING');
    } catch (e) {
      console.error('whatsapp-conectar: modelo', nome, e.message);
      atuais[nome] = 'ERRO';
    }
  }
  return atuais;
}

export async function statusDosModelos(ctx, waba, token) {
  const r = await graph(ctx, '/' + waba + '/message_templates', { token,
    query: { fields: 'name,status,language', limit: '200' } });
  const out = {};
  for (const t of ((r && r.data) || [])) {
    if (MODELOS[t.name] && (!t.language || t.language === idioma(ctx))) out[t.name] = String(t.status || '');
  }
  return out;
}

/* ── 2) CONFERIR (os modelos e, se a casa estava parada, religar) ──────── */
export async function conferir(ctx, salao) {
  const w = await ctx.rpc('whatsapp_loja_ler', { p_salao: salao });
  if (!w) return resposta(404, { erro: 'O WhatsApp desta casa não está conectado.' });
  try {
    const modelos = await criarModelos(ctx, w.waba, w.token);
    await ctx.rpc('whatsapp_loja_modelos', { p_salao: salao, p_modelos: modelos, p_religar: true });
    return resposta(200, { ok: true, modelos });
  } catch (e) {
    console.error('whatsapp-conectar: conferir', e.message);
    if (['190', '10', '200'].includes(e.codigo)) {
      await ctx.rpc('whatsapp_loja_estado', { p_salao: salao, p_estado: 'erro', p_erro: fraseDoErro(e) });
    }
    return resposta(502, { erro: fraseDoErro(e) });
  }
}

/* ── 3) A MENSAGEM DE TESTE (o "pedido aceito", com valores de exemplo) ── */
export async function teste(ctx, salao, telefone) {
  const tel = so(telefone);
  if (tel.length < 10 || tel.length > 13) return resposta(400, { erro: 'Digite o número com DDD.' });
  const w = await ctx.rpc('whatsapp_loja_ler', { p_salao: salao });
  if (!w) return resposta(404, { erro: 'O WhatsApp desta casa não está conectado.' });
  const vars = ['Teste', w.nome || 'Sua loja', '1', 'R$ 0,00', 'mensagem de teste'];
  const r = await mandar(ctx, { phone_id: w.phone, token: w.token, destino: tel,
    modelo: 'pedihub_pedido_confirmado', variaveis: vars });
  if (r.ok) return resposta(200, { ok: true });
  await registrarParada(ctx, salao, r.codigo);
  return resposta(502, { erro: r.msg });
}

/* ── 4) DESCONECTAR ────────────────────────────────────────────────────── */
export async function desconectar(ctx, salao) {
  const w = await ctx.rpc('whatsapp_loja_ler', { p_salao: salao });
  if (w) {
    /* Tira a assinatura do PediHub na conta da casa. Se a Meta não responder,
       desconecta do mesmo jeito: o token sai do banco e nada mais é enviado. */
    try { await graph(ctx, '/' + w.waba + '/subscribed_apps', { metodo: 'DELETE', token: w.token }); }
    catch (e) { console.error('whatsapp-conectar: desconectar', e.message); }
    await ctx.rpc('whatsapp_loja_desligar', { p_salao: salao });
  }
  return resposta(200, { ok: true });
}

/* A porta da função `whatsapp-conectar` (POST, com a sessão do painel). */
export async function acao(ctx, corpo, comoDono) {
  const a = String((corpo && corpo.acao) || 'conectar');
  if (a === 'conectar') return conectar(ctx, corpo, comoDono);
  const salao = String((corpo && corpo.salaoId) || '');
  if (!/^[0-9a-f-]{36}$/i.test(salao)) return resposta(400, { erro: 'Faltou o estabelecimento.' });
  /* "Demorou para chegar": o painel pede o envio NA HORA em que a casa toca
     em Aceitar, Saiu, Pronto ou Cancelar, sem esperar o despertador. Quem
     atende também muda o pedido, por isso a porta é a da equipe (e não a do
     dono). Só a fila desta casa; o despertador continua para o resto. */
  if (a === 'agora') {
    try { await comoDono('whatsapp_da_loja', { p_salao: salao }); }
    catch (e) { return resposta(403, { erro: 'Sem permissão neste estabelecimento.' }); }
    return resposta(200, Object.assign({ ok: true }, await despachar(ctx, Date.now() + 6000, 0, salao)));
  }
  try { await comoDono('whatsapp_posso_conectar', { p_salao: salao }); }
  catch (e) { return resposta(403, { erro: 'Só o dono ou quem administra mexe na conexão do WhatsApp.' }); }
  if (a === 'conferir') return conferir(ctx, salao);
  if (a === 'teste') return teste(ctx, salao, corpo.telefone);
  if (a === 'desconectar') return desconectar(ctx, salao);
  return resposta(400, { erro: 'Ação desconhecida.' });
}

/* ── 5) O ENVIO PELO NÚMERO DA CASA (worker enviar-notificacoes) ───────── */
function paraMeta(digitos) {
  const s = so(digitos);
  if (s.length >= 12 && s.startsWith('55')) return s;
  if (s.length === 10 || s.length === 11) return '55' + s;
  return s;
}

export async function mandar(ctx, alvo) {
  try {
    const r = await graph(ctx, '/' + alvo.phone_id + '/messages', { metodo: 'POST', token: alvo.token, corpo: {
      messaging_product: 'whatsapp', to: paraMeta(alvo.destino), type: 'template',
      template: { name: alvo.modelo, language: { code: idioma(ctx) },
        components: ((alvo.variaveis || []).length
          ? [{ type: 'body', parameters: alvo.variaveis.map(v => ({ type: 'text', text: String(v) })) }] : [])
          .concat(alvo.botao
            ? [{ type: 'button', sub_type: 'url', index: '0', parameters: [{ type: 'text', text: String(alvo.botao) }] }]
            : []) } } });
    return { ok: true, wamId: (r.messages && r.messages[0] && r.messages[0].id) || null };
  } catch (e) {
    console.error('whatsapp: a Meta recusou', e.codigo || 'rede', e.detalhe || '');
    return { ok: false, codigo: e.codigo || 'rede', msg: fraseDoErro(e) };
  }
}

/* Erro que é da CONTA (e não da mensagem) para a casa toda: sem cartão, ou
   a conexão caiu. A fila da casa para até ela conferir de novo, e o painel
   mostra o motivo. */
async function registrarParada(ctx, salao, codigo) {
  if (codigo === '131042') {
    await ctx.rpc('whatsapp_loja_estado', { p_salao: salao, p_estado: 'sem_cartao',
      p_erro: 'Falta o cartão na Meta.' });
    return true;
  }
  if (['190', '10', '200'].includes(String(codigo))) {
    await ctx.rpc('whatsapp_loja_estado', { p_salao: salao, p_estado: 'erro',
      p_erro: 'A conexão com a Meta caiu. Conecte de novo.' });
    return true;
  }
  return false;
}

/* O aviso completo (102), e o curto de reserva. O completo sai primeiro; se
   a Meta diz que o modelo não existe ou ainda está em análise (os erros 132…),
   sai o curto na mesma volta, e a casa que ainda não tem os completos ganha
   os modelos (uma vez: depois eles constam em `modelos`). O modelo que a
   Meta recusou de vez nem é tentado. */
async function mandarOMelhor(ctx, alvo) {
  const c = alvo.completo;
  const ja = alvo.modelos || {};
  if (!c || !c.modelo || !MODELOS[c.modelo] || ja[c.modelo] === 'REJECTED') return mandar(ctx, alvo);
  const r = await mandar(ctx, Object.assign({}, alvo, { modelo: c.modelo, variaveis: c.variaveis || [], botao: c.botao || null }));
  if (r.ok) {
    if (ja[c.modelo] !== 'APPROVED') await anotarModelo(ctx, alvo, { [c.modelo]: 'APPROVED' });
    return r;
  }
  if (!/^132/.test(String(r.codigo))) return r;
  if (Object.keys(MODELOS).some(n => !ja[n]) && alvo.waba_id) {
    try { await anotarModelo(ctx, alvo, await criarModelos(ctx, alvo.waba_id, alvo.token)); }
    catch (e) { console.error('whatsapp: criar os modelos completos', e.codigo || '', e.detalhe || ''); }
  }
  return mandar(ctx, alvo);
}
async function anotarModelo(ctx, alvo, novos) {
  alvo.modelos = Object.assign({}, alvo.modelos || {}, novos);
  await ctx.rpc('whatsapp_loja_modelos', { p_salao: alvo.salao_id, p_modelos: alvo.modelos, p_religar: false });
}

/* Despacha a fila das casas conectadas até `ate` (ms). Devolve as contas.
   Com `salao`, só a fila daquela casa (o envio na hora, pelo painel). */
export async function despachar(ctx, ate, entreMs = 900, salao = null) {
  let enviadas = 0, falhas = 0;
  const args = salao ? { p_lote: 1, p_salao: salao } : { p_lote: 1 };
  while (Date.now() < ate) {
    const lote = await ctx.rpc('notificacao_proxima_loja', args);
    if (!lote || !lote.length) break;
    const alvo = lote[0];
    const r = await mandarOMelhor(ctx, alvo);
    await ctx.rpc('notificacao_resultado', {
      p_id: alvo.id, p_ok: r.ok, p_wam_id: r.ok ? r.wamId : null,
      p_codigo: r.ok ? null : r.codigo, p_msg: r.ok ? null : r.msg });
    if (r.ok) enviadas++;
    else {
      falhas++;
      await registrarParada(ctx, alvo.salao_id, r.codigo);
      console.error('enviar-notificacoes: loja falhou', alvo.tipo, r.codigo);
    }
    if (entreMs) await new Promise(s => setTimeout(s, entreMs));
  }
  return { enviadas, falhas };
}
