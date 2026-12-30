/* PostgREST caseiro — só o pedaço que o PediHub usa.
   Serve para provar que dados.js fala com um Postgres REAL, com o schema
   real e o RLS real, sem precisar de um projeto Supabase no ar.
   Não é para produção: é bancada de teste. */
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import pg from 'pg';
import * as MP from '../../supabase/functions/_mp/pix.js';
import * as WA from '../../supabase/functions/_wa/loja.js';

const RAIZ = new URL('../..', import.meta.url).pathname;
/* ── DATA É TEXTO, COMO O POSTGREST DE VERDADE DEVOLVE ────────────────────
   O driver `pg` converte uma coluna `date` em objeto Date do JavaScript, e
   `JSON.stringify` transforma isso em "2026-08-28T00:00:00.000Z". O PostgREST
   do Supabase devolve "2026-08-28", e ponto.

   A diferença não é acadêmica: a tela do plano faz
   `trialAte.split('-')` para contar quantos dias faltam no teste grátis. Com
   o formato do PostgREST, dá 28. Com o formato do driver, o terceiro pedaço
   vira "28T00:00:00.000Z", o Number disso é NaN, e a tela mostra "faltam NaN
   dia(s)".

   Passei um tempo atrás desse defeito no produto. Ele não existe no produto:
   existia AQUI. Bancada que mente é pior que bancada que falta — ela inventa
   defeito e, do outro lado da moeda, esconde os de verdade.

   1082 é o `date`, que sai cru: "2026-08-28", igual ao PostgREST.
   1114 e 1184 são os timestamps. Esses o Postgres devolve com espaço no meio
   ("2026-08-21 09:41:40+00") e o PostgREST devolve em ISO, com o T. Deixar o
   formato do Postgres aqui seria trocar uma infidelidade por outra.
   ──────────────────────────────────────────────────────────────────────── */
pg.types.setTypeParser(1082, v => v);
for(const oid of [1114, 1184]){
  pg.types.setTypeParser(oid, v => (v == null ? v : new Date(v).toISOString()));
}

/* Aqui na máquina de desenvolvimento o Postgres atende num socket em /tmp,
   na porta 5444. No CI ele é um serviço em localhost:5432, com senha. Ler do
   ambiente é o que deixa o mesmo arquivo servir aos dois — e as variáveis são
   as mesmas que o `psql` já entende, então quem roda não aprende nada novo. */
const pool = new pg.Pool({
  host:     process.env.PGHOST     || '/tmp',
  port:     Number(process.env.PGPORT || 5444),
  user:     process.env.PGUSER     || 'postgres',
  password: process.env.PGPASSWORD || undefined,
  database: process.env.PGDATABASE || 'app',
});

const TIPOS = { '.html':'text/html; charset=utf-8', '.js':'text/javascript; charset=utf-8',
  // .svg entrou quando o logotipo apareceu quebrado no painel da plataforma:
  // sem o tipo certo, o navegador recebe o arquivo e não sabe desenhá-lo.
  '.svg':'image/svg+xml',
  '.css':'text/css', '.png':'image/png', '.webmanifest':'application/manifest+json' };

// token → id do usuário. O Supabase usa JWT assinado; aqui basta o mapa,
// porque quem confere de verdade é o RLS a partir de request.jwt.claim.sub.
const sessoes = new Map();

/* ── O TOKEN DO SUPABASE MORRE EM UMA HORA ────────────────────────────────
   Aqui ele não morria nunca, e essa diferença escondeu um defeito inteiro:
   o `dados.js` guardava o `refresh_token` e NUNCA o usava. Em produção, uma
   hora depois do login toda requisição volta 401, o `baixar()` engolia como
   "é o RLS funcionando" e o painel abria com tudo vazio — "nenhum restaurante
   nesta conta" para quem tem restaurante. Na bancada isso era impossível de
   reproduzir, porque o token era eterno.

   Então agora ele expira, dá para renová-lo, e dá para matá-lo na hora pela
   porta `/_expirar`. `validade` guarda quando cada token morre; `renovacoes`
   liga refresh_token ao dono. */
const validade   = new Map();   // access_token  → instante em que morre
const renovacoes = new Map();   // refresh_token → id do usuário
const parDe      = new Map();   // access_token  → o refresh_token que veio junto
const HORA = 3600;

function novaSessao(id, segundos){
  const s = segundos == null ? HORA : segundos;
  const tok = 't' + (++seq), ref = 'r' + seq;
  sessoes.set(tok, id);
  validade.set(tok, Date.now() + s * 1000);
  renovacoes.set(ref, id);
  parDe.set(tok, ref);
  return { access_token: tok, refresh_token: ref, token_type: 'bearer',
           expires_in: s, expires_at: Math.floor(Date.now()/1000) + s,
           user: { id } };
}

// null = sem token. `{expirado:true}` = tinha token, e ele venceu — que é
// coisa MUITO diferente de "não está logado", e o código de cima precisa
// saber a diferença para renovar em vez de mandar a pessoa fazer login.
function tokenDe(req){
  const a = (req.headers.authorization || '').replace('Bearer ', '');
  if(!a || !sessoes.has(a)) return null;
  const morre = validade.get(a);
  if(morre != null && Date.now() > morre) return { expirado: true };
  return { id: sessoes.get(a) };
}

// e-mail → token de recuperação. Só a bancada tem isto: o Supabase manda por
// e-mail, e aqui não há caixa postal. O teste pesca em /_recuperacao.
const recuperacoes = new Map();
/* O link com código (`{{ .TokenHash }}` no modelo de e-mail): código →
   { conta, usado }. Como no Supabase, o código vale UMA vez, e o pedido
   novo apaga o anterior — é o "pedi dois e-mails e abri o mais velho". */
const codigosDeSenha = new Map();
const ultimoCodigo = new Map();

// As imagens enviadas, em memória. O processo é descartável; ninguém precisa
// delas depois que o teste termina.
const arquivos = new Map();
let seq = 0;

const json = (res, code, corpo) => {
  res.writeHead(code, {'Content-Type':'application/json',
    'Access-Control-Allow-Origin':'*',
    'Access-Control-Allow-Headers':'*','Access-Control-Allow-Methods':'*'});
  res.end(JSON.stringify(corpo));
};

/* ── O ERRO DE LOGIN TEM UM FORMATO, E É ESTE ─────────────────────────────
   A bancada respondia `{ error_description: '...' }`, que é a forma ANTIGA
   do GoTrue. O `conferir()` do dados.js lia esse campo, então a suíte inteira
   ficava verde — enquanto o Supabase de verdade respondia

       { "code": 400, "error_code": "invalid_credentials",
         "msg": "Invalid login credentials" }

   com a frase em `msg`, que ninguém lia. Em produção, senha errada virava
   "Não consegui entrar: 400" na cara da pessoa (o `statusText` vem vazio em
   HTTP/2, então nem "Bad Request" sobrava).

   A bancada ser mais fácil que a produção é o erro que mais custou nesta
   base. Aqui ela passa a responder exatamente como o serviço real. */
const erroAuth = (res, codigo, frase, status) =>
  json(res, status || 400, { code: status || 400, error_code: codigo, msg: frase });

/* Token vencido é 401 com `PGRST301`, exatamente como o PostgREST responde.
   Devolver 400, ou tratar como visitante anônimo, faria o código de cima
   aprender a lidar com uma coisa que a produção não faz. */
function jwtVencido(){
  const e = new Error('JWT expired');
  e.status = 401; e.code = 'PGRST301';
  return e;
}

function usuarioDo(req){
  const t = tokenDe(req);
  if(t && t.expirado) throw jwtVencido();
  return t ? t.id : null;
}

/* ── A bancada precisa ser tão ESTRITA quanto o Supabase ───────────────────
   O Supabase trocou o formato da chave pública: `sb_publishable_...`, que não
   é JWT. Mandada no `Authorization`, a plataforma tenta lê-la como token e
   recusa a requisição.

   Uma bancada mais permissiva que o real é pior que bancada nenhuma: ela
   aprova código que quebra em produção. Foi assim que as 20 tabelas passaram
   abertas por toda a suíte. Então aqui a mesma coisa é recusada: chave do
   projeto vai no `apikey`, e o `Authorization` só carrega token de gente.

   Devolve o erro em `message` porque é de lá que o `conferir()` do dados.js
   tira a frase — assim a falha chega legível na tela em vez de "401". */
function chaveNoLugarErrado(req){
  const auth = (req.headers.authorization || '').replace('Bearer ', '');
  if(!auth) return null;
  if(auth === (req.headers.apikey || '')) {
    return 'A chave do projeto foi enviada no cabecalho Authorization. '
         + 'Ela vai apenas no apikey; o Authorization carrega o token de '
         + 'quem fez login.';
  }
  return null;
}

async function comPapel(req, fn){
  const erro = chaveNoLugarErrado(req);
  if(erro){ const e = new Error(erro); e.status = 401; throw e; }
  const cli = await pool.connect();
  try{
    await cli.query('begin');
    const uid = usuarioDo(req);
    if(uid){
      await cli.query("set local role authenticated");
      await cli.query("select set_config('request.jwt.claim.sub', $1, true)", [uid]);
    } else {
      await cli.query("set local role anon");
    }
    const r = await fn(cli);
    await cli.query('commit');
    return r;
  }catch(e){ await cli.query('rollback').catch(()=>{}); throw e; }
  finally{ cli.release(); }
}

function corpoDe(req){
  return new Promise(r => { let s=''; req.on('data',c=>s+=c); req.on('end',()=>{
    try{ r(s ? JSON.parse(s) : null); }catch(e){ r(null); } }); });
}

/* ── O MERCADO PAGO DE MENTIRA (81) ───────────────────────────────────────
   O Pix online passa pelo MESMO arquivo que vai para o ar
   (supabase/functions/_mp/pix.js); aqui só o `fetch` é trocado por este
   Mercado Pago falso, e o "banco como servidor" por uma conexão service_role.

     GET  /mp-falso/autorizar?state=…&redirect_uri=…   a tela "Autorizar"
     POST /mp-falso/pagar { token }                     a cliente pagou o Pix
                                                        (e o aviso chega) */
const BANCADA_URL = 'http://127.0.0.1:8123';
const mpFalso = { pagamentos: new Map(), seq: 0 };
async function fetchMpFalso(url, opc = {}){
  const u = new URL(url);
  const corpo = opc.body ? JSON.parse(opc.body) : {};
  const resp = (status, obj) => ({ ok: status < 400, status, json: async () => obj });
  if(u.pathname === '/oauth/token'){
    if(corpo.client_id !== 'APP-TESTE' || corpo.client_secret !== 'segredo-teste') return resp(401, { error: 'invalid_client' });
    if(corpo.grant_type === 'authorization_code' && corpo.code === 'CODIGO-FALSO'){
      return resp(200, { access_token: 'APP_USR-falso-' + (++mpFalso.seq), refresh_token: 'TG-falso',
        user_id: 123456789, public_key: 'APP_USR-pk-falsa', expires_in: 15552000 });
    }
    if(corpo.grant_type === 'refresh_token') return resp(200, { access_token: 'APP_USR-renovado-' + (++mpFalso.seq),
      refresh_token: 'TG-falso-2', user_id: 123456789, expires_in: 15552000 });
    return resp(400, { error: 'invalid_grant' });
  }
  const token = String((opc.headers || {}).Authorization || '').replace('Bearer ', '');
  if(!token.startsWith('APP_USR-')) return resp(401, { message: 'unauthorized' });
  if(u.pathname === '/v1/payments' && opc.method === 'POST'){
    const idem = (opc.headers || {})['X-Idempotency-Key'];
    const ja = [...mpFalso.pagamentos.values()].find(x => x.idem === idem);
    if(ja) return resp(201, ja);
    if(corpo.payment_method_id !== 'pix' || !(corpo.transaction_amount > 0) || !corpo.payer || !corpo.payer.email){
      return resp(400, { message: 'pedido de Pix inválido' });
    }
    const id = String(90000000 + (++mpFalso.seq));
    const pg_ = { id, idem, token, status: 'pending', transaction_amount: corpo.transaction_amount,
      external_reference: corpo.external_reference, notification_url: corpo.notification_url,
      point_of_interaction: { transaction_data: { qr_code:
        '00020126580014br.gov.bcb.pix0136pedihub-teste-' + id + '5204000053039865802BR5913PEDIHUB6009SAO PAULO6304ABCD',
        qr_code_base64: 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==' } } };
    mpFalso.pagamentos.set(id, pg_);
    return resp(201, pg_);
  }
  const m = u.pathname.match(/^\/v1\/payments\/(\w+)$/);
  if(m){
    const pg_ = mpFalso.pagamentos.get(m[1]);
    // O pagamento é da conta do restaurante: com a credencial de outra, o Mercado Pago não acha.
    return pg_ && pg_.token === token ? resp(200, pg_) : resp(404, { message: 'not found' });
  }
  return resp(404, {});
}
async function rpcServidor(nome, args){
  const nomes = Object.keys(args || {});
  const cli = await pool.connect();
  try{
    await cli.query('begin');
    await cli.query('set local role service_role');
    const r = await cli.query(`select public.${nome}(${nomes.map((n, i) => `${n} => $${i + 1}`).join(', ')}) as v`,
      nomes.map(n => args[n]));
    await cli.query('commit');
    return r.rows[0].v;
  }catch(e){ await cli.query('rollback').catch(() => {}); throw e; }
  finally{ cli.release(); }
}
const ctxMp = {
  fetch: fetchMpFalso, rpc: rpcServidor,
  env: { clientId: 'APP-TESTE', clientSecret: 'segredo-teste', pagadorEmail: 'pagador@pedihub.teste',
         redirectUri: BANCADA_URL + '/functions/v1/mp-conectar', painelUrl: BANCADA_URL + '/app.html',
         authUrl: BANCADA_URL + '/mp-falso/autorizar', mpApi: 'http://mp-falso',
         avisoUrl: id => BANCADA_URL + '/functions/v1/pix-pedido?aviso=' + id },
};

/* ── A META DE MENTIRA (101) ──────────────────────────────────────────────
   O WhatsApp da lanchonete passa pelo MESMO arquivo que vai para o ar
   (supabase/functions/_wa/loja.js); aqui só o `fetch` é trocado por esta
   Graph API falsa. Uma conta (WABA) com um número, os modelos que a casa
   cria e as mensagens que saem.

     POST /meta-falsa/estado { semCartao, recusar, aprovar (true ou nomes), apagar, zerar }   muda a Meta
     GET  /meta-falsa/enviadas                              o que saiu
     POST /bancada/despachar-whatsapp                       uma volta do worker
     POST /bancada/whatsapp-modelos { salao, modelos }      os modelos que o banco lembra */
const metaFalsa = { seq: 0, modelos: new Map(), enviadas: [], semCartao: false, recusar: '', assinada: false, registrada: false };
const META_WABA = '102030405060', META_PHONE = '908070605040';
async function fetchMetaFalsa(url, opc = {}){
  const u = new URL(url);
  const corpo = opc.body ? JSON.parse(opc.body) : {};
  const resp = (status, obj) => ({ ok: status < 400, status, json: async () => obj });
  const erro = (code, message, details) => resp(400, { error: { code, message, ...(details ? { error_data: { details } } : {}) } });
  const caminho = u.pathname.replace(/^\/v\d+\.\d+/, '');
  const metodo = opc.method || 'GET';
  if(caminho === '/oauth/access_token'){
    if(u.searchParams.get('client_id') !== 'META-APP' || u.searchParams.get('client_secret') !== 'meta-segredo') return erro(101, 'bad app');
    return u.searchParams.get('code') === 'CODIGO-META'
      ? resp(200, { access_token: 'EAA-falso-' + (++metaFalsa.seq), token_type: 'bearer' }) : erro(100, 'invalid code');
  }
  if(caminho === '/debug_token'){
    if(u.searchParams.get('access_token') !== 'META-APP|meta-segredo') return erro(190, 'bad app token');
    const ok = String(u.searchParams.get('input_token') || '').startsWith('EAA-falso-');
    return resp(200, { data: { is_valid: ok, granular_scopes: ok ? [
      { scope: 'whatsapp_business_management', target_ids: [META_WABA] },
      { scope: 'whatsapp_business_messaging', target_ids: [META_WABA] }] : [] } });
  }
  const token = String((opc.headers || {}).Authorization || '').replace('Bearer ', '');
  if(!token.startsWith('EAA-falso-')) return erro(190, 'invalid token');
  if(caminho === '/' + META_WABA + '/phone_numbers')
    return resp(200, { data: [{ id: META_PHONE, display_phone_number: '+55 11 98111-3310', verified_name: 'Lanche da Bancada' }] });
  if(caminho === '/' + META_WABA + '/subscribed_apps'){ metaFalsa.assinada = metodo !== 'DELETE'; return resp(200, { success: true }); }
  if(caminho === '/' + META_PHONE + '/register'){
    if(!/^\d{6}$/.test(String(corpo.pin || ''))) return erro(100, 'pin');
    metaFalsa.registrada = true; return resp(200, { success: true });
  }
  if(caminho === '/' + META_WABA + '/message_templates'){
    if(metodo === 'POST'){
      if(metaFalsa.modelos.has(corpo.name)) return erro(100, 'already exists');
      const n = (String((corpo.components || [])[0]?.text || '').match(/\{\{\d+\}\}/g) || []).length;
      if(corpo.category !== 'UTILITY' || n !== (((corpo.components || [])[0]?.example?.body_text || [])[0] || []).length) return erro(100, 'bad template');
      /* O botão de link (102): o endereço com a parte variável só no fim, e o
         exemplo com o endereço inteiro, como a Meta exige. */
      const bts = ((corpo.components || []).find(c => c.type === 'BUTTONS') || {}).buttons || [];
      for(const b of bts){
        if(b.type !== 'URL' || !/^https:\/\/[^{}]+\{\{1\}\}$/.test(String(b.url || ''))
           || !Array.isArray(b.example) || !String(b.example[0] || '').startsWith(String(b.url).replace('{{1}}', '')))
          return erro(100, 'bad button');
      }
      metaFalsa.modelos.set(corpo.name, { name: corpo.name, language: corpo.language, status: 'PENDING', n,
        botao: bts.length ? String(bts[0].url) : '', texto: String((corpo.components || [])[0]?.text || '') });
      return resp(200, { id: String(++metaFalsa.seq), status: 'PENDING', category: 'UTILITY' });
    }
    return resp(200, { data: [...metaFalsa.modelos.values()].map(m => ({ name: m.name, status: m.status, language: m.language })) });
  }
  if(caminho === '/' + META_PHONE + '/messages' && metodo === 'POST'){
    if(metaFalsa.semCartao) return erro(131042, 'Business eligibility payment issue');
    if(metaFalsa.recusar) return erro(100, '(#100) Invalid parameter', metaFalsa.recusar);
    const m = metaFalsa.modelos.get(corpo.template?.name);
    if(!m || m.status !== 'APPROVED') return erro(132001, 'Template name does not exist in the translation');
    const comps = corpo.template?.components || [];
    const vars = (comps.find(c => c.type === 'body') || {}).parameters || [];
    if(vars.length !== m.n) return erro(132000, 'Number of parameters does not match');
    // A Meta recusa valor vazio, com quebra de linha ou com mais de 4 espaços seguidos.
    if(vars.some(v => !String(v.text || '').trim() || /[\n\t]| {5,}/.test(String(v.text))))
      return erro(100, '(#100) Invalid parameter', 'Param text cannot have new-line/tab characters or more than 4 consecutive spaces');
    const bt = comps.find(c => c.type === 'button');
    if(!!m.botao !== !!bt || (bt && (bt.sub_type !== 'url' || String(bt.index) !== '0' || !(bt.parameters || [])[0]?.text)))
      return erro(132000, 'Number of parameters does not match');
    const id = 'wamid.FALSO.' + (++metaFalsa.seq);
    metaFalsa.enviadas.push({ id, para: corpo.to, modelo: corpo.template.name, vars: vars.map(v => v.text),
      link: bt ? m.botao.replace('{{1}}', bt.parameters[0].text) : '' });
    return resp(200, { messages: [{ id }] });
  }
  return resp(404, { error: { code: 803, message: 'not found ' + caminho } });
}
/* Como o PostgREST: função que devolve tabela vem como lista de linhas. */
async function rpcWa(nome, args){
  const ret = await pool.query('select proretset from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = $1 and p.proname = $2 limit 1', ['public', nome]);
  if(!ret.rowCount || !ret.rows[0].proretset) return rpcServidor(nome, args);
  const nomes = Object.keys(args || {});
  const cli = await pool.connect();
  try{
    await cli.query('begin');
    await cli.query('set local role service_role');
    const r = await cli.query(`select * from public.${nome}(${nomes.map((n, i) => `${n} => $${i + 1}`).join(', ')})`, nomes.map(n => args[n]));
    await cli.query('commit');
    return r.rows;
  }catch(e){ await cli.query('rollback').catch(() => {}); throw e; }
  finally{ cli.release(); }
}
const ctxWa = { fetch: fetchMetaFalsa, rpc: rpcWa,
  env: { appId: 'META-APP', appSecret: 'meta-segredo', graph: 'http://meta-falsa', versao: 'v27.0', idioma: 'pt_BR' } };

const http_ = http.createServer(async (req, res) => {
  const u = new URL(req.url, 'http://x');
  if(req.method === 'OPTIONS') return json(res, 200, {});

  try{
    // ── O PIX ONLINE E O MERCADO PAGO DE MENTIRA (81) ──
    if(u.pathname === '/mp-falso/autorizar'){
      const volta = new URL(u.searchParams.get('redirect_uri'));
      volta.searchParams.set('code', 'CODIGO-FALSO');
      volta.searchParams.set('state', u.searchParams.get('state') || '');
      res.writeHead(302, { Location: volta.toString() });
      res.end();
      return;
    }
    if(u.pathname === '/mp-falso/pagar'){
      const b = await corpoDe(req) || {};
      const ped = await pool.query('select id from public.pedidos where token = $1', [b.token || null]);
      const pg_ = ped.rowCount && [...mpFalso.pagamentos.values()].find(x => x.external_reference === ped.rows[0].id);
      if(!pg_) return json(res, 404, { erro: 'Pix não encontrado' });
      pg_.status = 'approved';
      if(b.valor != null) pg_.transaction_amount = Number(b.valor);
      // O aviso do Mercado Pago, como ele manda: só o id do pagamento.
      if(!b.semAviso){
        const avisoUrl = new URL(pg_.notification_url);
        await MP.aviso(ctxMp, avisoUrl.searchParams.get('aviso'), { type: 'payment', data: { id: pg_.id } }, avisoUrl.searchParams);
      }
      return json(res, 200, { ok: true, id: pg_.id });
    }
    if(u.pathname === '/functions/v1/pix-pedido'){
      const b = await corpoDe(req) || {};
      const r = u.searchParams.get('aviso')
        ? await MP.aviso(ctxMp, u.searchParams.get('aviso'), b, u.searchParams)
        : await MP.pix(ctxMp, b);
      return json(res, r.status, r.corpo);
    }
    // ── O WHATSAPP DA LANCHONETE E A META DE MENTIRA (101) ──
    if(u.pathname === '/meta-falsa/estado'){
      const b = await corpoDe(req) || {};
      if(b.zerar){ metaFalsa.modelos.clear(); metaFalsa.enviadas = []; metaFalsa.semCartao = false; metaFalsa.recusar = ''; metaFalsa.assinada = false; metaFalsa.registrada = false; }
      if(typeof b.semCartao === 'boolean') metaFalsa.semCartao = b.semCartao;
      if(typeof b.recusar === 'string') metaFalsa.recusar = b.recusar;
      if(b.aprovar) for(const m of metaFalsa.modelos.values())
        if(b.aprovar === true || [].concat(b.aprovar).includes(m.name)) m.status = 'APPROVED';
      // Tirar modelos (a casa conectada antes do 102 não tem os completos).
      for(const nome of [].concat(b.apagar || [])) metaFalsa.modelos.delete(nome);
      return json(res, 200, { ok: true, modelos: [...metaFalsa.modelos.keys()], assinada: metaFalsa.assinada, registrada: metaFalsa.registrada });
    }
    if(u.pathname === '/meta-falsa/enviadas') return json(res, 200, metaFalsa.enviadas);
    // A casa conectada antes do 102 (só os quatro modelos curtos no banco).
    if(u.pathname === '/bancada/whatsapp-modelos'){
      const b = await corpoDe(req) || {};
      await rpcWa('whatsapp_loja_modelos', { p_salao: b.salao, p_modelos: b.modelos, p_religar: false });
      return json(res, 200, { ok: true });
    }
    if(u.pathname === '/bancada/despachar-whatsapp'){
      return json(res, 200, await WA.despachar(ctxWa, Date.now() + 3000, 0));
    }
    if(u.pathname === '/functions/v1/whatsapp-conectar'){
      if(!usuarioDo(req)) return json(res, 401, { erro: 'Faça login de novo.' });
      const b = await corpoDe(req) || {};
      const comoDono = (nome, args) => comPapel(req, cli =>
        cli.query(`select public.${nome}(${Object.keys(args).map((n, i) => `${n} => $${i + 1}`).join(', ')}) as v`,
          Object.values(args))).then(r2 => r2.rows[0].v);
      const r = await WA.acao(ctxWa, b, comoDono);
      return json(res, r.status, r.corpo);
    }
    if(u.pathname === '/functions/v1/mp-conectar'){
      if(req.method === 'GET'){
        const r = await MP.conectarVolta(ctxMp, u.searchParams);
        res.writeHead(302, { Location: r.redirect });
        res.end();
        return;
      }
      if(!usuarioDo(req)) return json(res, 401, { erro: 'Faça login de novo.' });
      const b = await corpoDe(req) || {};
      const comoDono = (nome, args) => comPapel(req, cli =>
        cli.query(`select public.${nome}(${Object.keys(args).map((n, i) => `${n} => $${i + 1}`).join(', ')}) as v`,
          Object.values(args))).then(r2 => r2.rows[0].v);
      const r = await MP.conectarInicio(ctxMp, String(b.salaoId || ''), comoDono);
      return json(res, r.status, r.corpo);
    }

    // ── AUTH ──
    if(u.pathname.startsWith('/auth/v1/')){
      const acao = u.pathname.replace('/auth/v1/','').split('?')[0];
      const b = await corpoDe(req) || {};

      if(acao === 'signup'){
        /* ── SÓ auth.users, COMO O SUPABASE DE VERDADE ──────────────────────
           Esta parte já inseria em `public.perfis` também, imitando um
           gatilho que não existia no schema. O resultado: a suíte inteira
           verde e o cadastro quebrado em produção — quem se cadastrasse no
           Supabase levaria "Complete seu cadastro antes de criar o restaurante"
           com a conta metade criada e o e-mail preso.

           Agora a bancada faz o que o Supabase faz: cria a conta com os
           metadados e para. Quem cria o perfil é o gatilho do 08_conta.sql.
           Se ele sumir, os testes caem — que é o ponto. */
        /* E-mail repetido tem nome próprio no Supabase — `user_already_exists`
           — e é a recusa mais comum do cadastro: quem já tentou uma vez volta
           e tenta de novo. Sem isto a bancada criava DUAS contas com o mesmo
           endereço, um estado que a produção não permite, e a tela que traduz
           essa recusa não teria como ser testada. */
        const jaTem = await pool.query(
          'select 1 from auth.users where lower(email) = lower($1)', [b.email || '']);
        if(jaTem.rowCount){
          return erroAuth(res, 'user_already_exists',
            'User already registered', 422);
        }
        const id = await pool.query(
          `insert into auth.users (id, email, raw_user_meta_data, encrypted_password)
                values (gen_random_uuid(), $1, $2::jsonb, $3) returning id`,
          [b.email, JSON.stringify(b.data || {}), b.password || null])
          .then(r => r.rows[0].id);
        return json(res, 200, novaSessao(id));
      }

      if(acao === 'otp'){
        // O Supabase manda o código; aqui fixamos 123456 para o teste.
        return json(res, 200, { message_id: 'demo' });
      }

      if(acao === 'verify' && b.token_hash){
        const c = codigosDeSenha.get(b.token_hash);
        if(!c || c.usado || ultimoCodigo.get(c.id) !== b.token_hash || b.type !== 'recovery')
          return erroAuth(res, 'otp_expired', 'Email link is invalid or has expired', 403);
        c.usado = true;
        return json(res, 200, novaSessao(c.id));
      }

      if(acao === 'verify'){
        if(b.token !== '123456')
          return erroAuth(res, 'otp_expired', 'Token has expired or is invalid');
        let id = await pool.query(
          "select id from public.perfis where telefone = $1", [b.phone])
          .then(r => r.rows[0] && r.rows[0].id);
        if(!id){
          // Como no signup: aqui só nasce a conta, com o telefone nos
          // metadados. Quem cria o perfil é o gatilho do 08_conta.sql — no
          // Supabase de verdade é ele, e a bancada não pode ser mais
          // prestativa que a produção.
          id = await pool.query(
            `insert into auth.users (id, phone, raw_user_meta_data)
                  values (gen_random_uuid(), $1, $2::jsonb) returning id`,
            [b.phone, JSON.stringify({ nome: 'Cliente', telefone: b.phone })])
            .then(r => r.rows[0].id);
        }
        return json(res, 200, novaSessao(id));
      }

      if(acao.startsWith('token') && u.searchParams.get('grant_type') === 'refresh_token'){
        /* A renovação. É a metade que faltava do login: o Supabase entrega
           `refresh_token` junto com o `access_token`, e é com ele que a
           sessão continua viva depois da primeira hora.

           O refresh_token é de uso único no Supabase — cada renovação
           devolve um novo e invalida o anterior. Aqui igual, porque um
           código que reaproveita o mesmo refresh funcionaria na bancada e
           falharia em produção na segunda renovação. */
        const dono = renovacoes.get(b.refresh_token || '');
        if(!dono) return erroAuth(res, 'refresh_token_not_found',
          'Invalid Refresh Token: Refresh Token Not Found');
        renovacoes.delete(b.refresh_token);
        return json(res, 200, novaSessao(dono));
      }

      if(acao.startsWith('token')){
        /* A senha é CONFERIDA aqui. Antes não era, e isso fazia um teste
           dizer "entra com a senha nova" passando também com a senha errada
           — a asserção parecia forte e não valia nada. Trocar de senha só é
           uma funcionalidade se a velha parar de funcionar. */
        const { rows } = await pool.query(
          `select id, encrypted_password, email_confirmed_at
             from auth.users where lower(email)=lower($1)`, [b.email || '']);
        const u = rows[0];
        if(!u || (u.encrypted_password != null && u.encrypted_password !== b.password)){
          return erroAuth(res, 'invalid_credentials', 'Invalid login credentials');
        }
        if(u.email_confirmed_at == null){
          return erroAuth(res, 'email_not_confirmed', 'Email not confirmed');
        }
        const id = u.id;
        return json(res, 200, novaSessao(id));
      }

      /* Reenviar a confirmação. Como o `recover`, responde 200 sempre — dizer
         "esse e-mail não existe" transformaria a tela num verificador de
         contas. Aqui não há caixa postal; o que importa testar é que a tela
         pede, recebe 200 e conta isso para quem está esperando. */
      if(acao === 'resend'){
        return json(res, 200, {});
      }

      /* O alcance, como no Supabase: sem `scope` (ou `global`), sair encerra
         TODAS as sessões da conta, e os outros aparelhos perdem a renovação.
         Foi assim que sair no celular derrubava o computador do balcão uma
         hora depois. `scope=local` encerra só esta. */
      if(acao.startsWith('logout')){
        const a = (req.headers.authorization||'').replace('Bearer ','');
        const quem = sessoes.get(a);
        const alcance = u.searchParams.get('scope') || 'global';
        if(alcance === 'global' && quem){
          for(const [r, dono] of renovacoes) if(dono === quem) renovacoes.delete(r);
        } else {
          renovacoes.delete(parDe.get(a));
        }
        sessoes.delete(a); return json(res, 204, {});
      }

      /* ── ESQUECI MINHA SENHA ─────────────────────────────────────────
         O Supabase responde 200 mesmo para e-mail que não existe, e isso
         não é descuido: uma resposta diferente transformaria a tela num
         verificador de contas para quem quiser saber quem usa o sistema.
         A bancada faz igual — se ela distinguisse, um teste poderia passar
         aqui e vazar lá.

         O e-mail de verdade não é enviado (não há caixa postal nenhuma
         aqui). Em vez disso o token fica guardado, e o teste o pesca por
         `GET /_recuperacao?email=...` — que existe SÓ na bancada. */
      if(acao === 'recover'){
        const { rows } = await pool.query(
          'select id from auth.users where lower(email) = lower($1)', [b.email || '']);
        if(rows[0]){
          const tok = 'rec' + (++seq);
          sessoes.set(tok, rows[0].id);
          /* O `redirect_to` fica guardado junto: é ele que decide onde o link
             do e-mail deixa a pessoa, e ele vinha sendo calculado e NÃO
             enviado — o link caía no "Site URL" do projeto, que num projeto
             novo é localhost:3000. O teste agora confere que ele sai. */
          const hash = 'h' + seq + Math.random().toString(36).slice(2, 10);
          codigosDeSenha.set(hash, { id: rows[0].id, usado: false });
          ultimoCodigo.set(rows[0].id, hash);
          recuperacoes.set(String(b.email).toLowerCase(),
            { tok, hash, redirect_to: u.searchParams.get('redirect_to') || '' });
        }
        return json(res, 200, {});
      }

      /* ── QUEM SOU EU ─────────────────────────────────────────────────
         O `GET /auth/v1/user` do Supabase, que devolve a conta da sessão.
         A bancada tinha só o PUT: dava para TROCAR a senha e não dava para
         perguntar com qual e-mail a pessoa entra — e é essa pergunta que o
         cartão "Sua conta" do painel faz.

         Devolve o `auth.users`, e não o `public.perfis`, porque é isso que o
         Supabase devolve. O perfil é uma cópia gravada no cadastro; se a
         bancada respondesse por ele, um código que lê a cópia velha passaria
         aqui e mostraria o endereço errado em produção. */
      if(acao === 'user' && req.method === 'GET'){
        const id = usuarioDo(req);
        if(!id) return erroAuth(res, 'no_authorization', 'não autenticado', 401);
        const { rows } = await pool.query(
          'select id, email, phone from auth.users where id = $1', [id]);
        if(!rows[0]) return erroAuth(res, 'user_not_found', 'não encontrado', 404);
        return json(res, 200, rows[0]);
      }

      if(acao === 'user' && (req.method === 'PUT' || req.method === 'PATCH')){
        const id = usuarioDo(req);
        if(!id) return erroAuth(res, 'no_authorization', 'não autenticado', 401);
        if(b.password){
          await pool.query(
            'update auth.users set encrypted_password = $2 where id = $1',
            [id, b.password]);
        }
        const { rows } = await pool.query(
          'select id, email from auth.users where id = $1', [id]);
        return json(res, 200, rows[0] || { id });
      }

      /* As opções públicas do Auth, como o Supabase responde (sem login, só
         com o apikey). As telas leem daqui se o Google está ligado; o
         padrão do Supabase é DESLIGADO, até o dono ligar no painel — e é
         assim que a bancada responde. O google-tela.test.mjs liga por cima. */
      if(acao === 'settings' && req.method === 'GET'){
        return json(res, 200, {
          external: { email: true, phone: false, google: false },
          disable_signup: false,
        });
      }

      return erroAuth(res, 'not_found', 'auth: ' + acao, 404);
    }

    /* Outra porta só da bancada: apaga o carimbo de confirmação de uma conta,
       deixando-a no estado em que o Supabase deixa quem acabou de se
       cadastrar num projeto com "Confirm email" ligado. É o segundo motivo
       de 400 no login, e sem poder produzi-lo aqui a tela que o trata — com
       o botão de reenviar — não teria teste nenhum. */
    /* Mata o token de quem mandou o pedido, na hora. É a única forma de
       reproduzir em segundos o que em produção leva uma hora: a sessão que
       vence com a pessoa no meio do trabalho. Só a bancada tem esta porta. */
    if(u.pathname === '/_expirar'){
      const a = (req.headers.authorization || '').replace('Bearer ', '');
      if(sessoes.has(a)) validade.set(a, Date.now() - 1000);
      return json(res, 200, { expirado: sessoes.has(a) });
    }

    if(u.pathname === '/_naoconfirmado'){
      const b = await corpoDe(req) || {};
      await pool.query(
        'update auth.users set email_confirmed_at = null where lower(email) = lower($1)',
        [b.email || '']);
      return json(res, 200, {});
    }

    /* Só a bancada tem esta porta: devolve o token que o Supabase mandaria
       por e-mail. Sem ela, o caminho de recuperar senha ficaria sem teste —
       e é justamente o caminho que a pessoa usa quando já está com pressa. */
    if(u.pathname === '/_recuperacao'){
      const r = recuperacoes.get(String(u.searchParams.get('email') || '').toLowerCase());
      return json(res, r ? 200 : 404,
        r ? { access_token: r.tok, token_hash: r.hash, redirect_to: r.redirect_to } : {});
    }

    /* ── STORAGE ────────────────────────────────────────────────────────
       O Supabase guarda imagem noutro serviço, com outro caminho e corpo
       binário. Sem um arremedo dele aqui, TODA foto — logo, capa, serviço,
       profissional — ficava fora de teste no modo nuvem: a bancada respondia
       404 e o teste só sabia dizer "não consegui enviar".

       É o mesmo buraco que já custou caro três vezes nesta semana: o modo em
       que o defeito mora ser justamente o que os testes não visitam.

       Guarda na memória, não em disco: o processo é descartável e ninguém
       precisa da foto depois que o teste termina.

       O caminho `<salao_id>/<arquivo>` é a convenção de que a policy do balde
       depende. Aqui não há policy — mas o teste que confere se um restaurante
       alcança a pasta do outro é de banco, em 04_imagens.sql, não daqui. */
    /* A LISTAGEM DE UMA PASTA, como a do Storage de verdade: POST com
       { prefix }, e a resposta é a lista dos arquivos com o nome RELATIVO à
       pasta. Sem isto, o POST caía no envio logo abaixo e gravava um arquivo
       chamado "list/salao". É o que o Excluir conta usa para achar as fotos. */
    if(u.pathname.startsWith('/storage/v1/object/list/') && req.method === 'POST'){
      const balde = decodeURIComponent(u.pathname.replace('/storage/v1/object/list/', ''));
      const b = await corpoDe(req) || {};
      const pasta = balde + '/' + String(b.prefix || '').replace(/\/+$/, '') + '/';
      return json(res, 200, [...arquivos.keys()].filter(k => k.startsWith(pasta))
        .map(k => ({ name: k.slice(pasta.length), id: k })));
    }
    if(u.pathname.startsWith('/storage/v1/object/')){
      const chave = decodeURIComponent(
        u.pathname.replace('/storage/v1/object/', '')
                  .replace(/^public\//, ''));

      if(req.method === 'POST' || req.method === 'PUT'){
        const pedacos = [];
        for await (const p of req) pedacos.push(p);
        arquivos.set(chave, { tipo: req.headers['content-type'] || 'image/jpeg',
                              dados: Buffer.concat(pedacos) });
        return json(res, 200, { Key: chave });
      }
      if(req.method === 'GET'){
        const a = arquivos.get(chave);
        if(!a) return json(res, 404, { message: 'nao achei ' + chave });
        res.writeHead(200, { 'Content-Type': a.tipo,
                             'Access-Control-Allow-Origin': '*' });
        return res.end(a.dados);
      }
      if(req.method === 'DELETE'){
        arquivos.delete(chave);
        return json(res, 200, {});
      }
    }

    // ── REST ──
    if(u.pathname.startsWith('/rest/v1/')){
      const alvo = u.pathname.replace('/rest/v1/','');

      if(alvo.startsWith('rpc/')){
        const fn = alvo.slice(4);
        const b = await corpoDe(req) || {};
        const nomes = Object.keys(b);
        const args = nomes.map((n,i) => `${n} => $${i+1}`).join(', ');

        /* ── FUNÇÃO QUE NÃO EXISTE: 404 COM PGRST202, COMO O DE VERDADE ────
           O PostgREST não deixa o erro do Postgres passar. Ele casa a chamada
           contra o cache de schema ANTES de falar com o banco, e quando não
           acha responde 404 com `PGRST202` e a frase «Could not find the
           function public.x(a, b) in the schema cache» — mais um `hint`
           sugerindo a assinatura parecida que ele achou.

           A bancada mandava a chamada para o Postgres e devolvia o 42883
           dele, com outra frase, outro código e status 400. Diferença que
           parece detalhe e não é: o `dados.js` traduz PGRST202 numa
           instrução para quem é dono de restaurante ("cole o 98_modulos.sql"), e
           essa tradução não tinha como ser testada aqui — a bancada nunca
           produzia o código que ela trata.

           Aconteceu de verdade, nos dois lugares ao mesmo tempo: a tela de
           Relatórios pedindo `relatorio(p_ate, p_de, p_salao)` num banco sem
           ela, e a de convite pedindo `criar_convite` com quatro argumentos
           num banco que só tinha a de três — esta última com o `hint` que
           entregou o diagnóstico. */
        const achou = await comPapel(req, cli => cli.query(
          `select pg_get_function_identity_arguments(p.oid) as ass,
                  array(select unnest(p.proargnames)) as nomes
             from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname = $1`, [fn]));

        /* Casa por SUBCONJUNTO, não por igualdade: argumento com `default`
           pode ser omitido, e é o PostgREST de verdade que preenche o resto.
           Exigir a lista exata aqui reprovaria chamadas que lá fora passam —
           bancada mais rigorosa que o real reprova código certo, que é o
           outro lado do mesmo defeito. */
        const pedidos = [...nomes].sort().join(', ');
        const casa = achou.rows.find(l => {
          const tem = new Set(l.nomes || []);
          return nomes.every(n => tem.has(n));
        });

        if(!casa){
          const e = new Error('Could not find the function public.' + fn
            + '(' + pedidos + ') in the schema cache');
          e.status = 404;
          e.code = 'PGRST202';
          if(achou.rows.length){
            e.hint = 'Perhaps you meant to call the function public.' + fn
              + '(' + [...(achou.rows[0].nomes || [])].sort().join(', ') + ')';
          }
          throw e;
        }

        /* Lista de OBJETOS vai como JSON, como o PostgREST de verdade manda
           para um parâmetro `jsonb` (os itens do carrinho no cupom, 34). O
           `pg` transformaria a lista num array do Postgres — `{"{...}"}` —,
           e o banco recusaria com "invalid input syntax for type json": a
           bancada reprovando uma chamada que lá fora passa. Lista de uuid
           continua array, que é o que o `uuid[]` espera. */
        const paraPg = v => Array.isArray(v) && v.some(x => x && typeof x === 'object')
          ? JSON.stringify(v) : v;
        const r = await comPapel(req, cli =>
          cli.query(`select * from public.${fn}(${args})`, nomes.map(n => paraPg(b[n]))));

        /* ── DESEMBRULHAR O ESCALAR ─────────────────────────────────────────
           O PostgREST devolve o VALOR quando a função retorna um escalar:
           `vitrine()` devolve o jsonb cru, `slug_disponivel()` devolve `true`.
           A bancada devolvia a linha inteira — [{"vitrine":{...}}] — e o
           dados.js, que procurava `.salao` ali dentro, achava undefined e
           concluía que o restaurante não existia.

           Bancada que responde diferente do real é bancada que aprova código
           quebrado, ou reprova código certo. Aqui foi a segunda: o defeito
           era da bancada, e ela acusou a tela. */
        const escalar = r.rows.length === 1
          && r.fields.length === 1
          && r.fields[0].name === fn;
        return json(res, 200, escalar ? r.rows[0][fn] : r.rows);
      }

      const tabela = alvo;

      /* ── TABELA QUE NÃO EXISTE: 404 COM PGRST205, COMO O DE VERDADE ──────
         O mesmo caso da função logo acima, com tabela. O PostgREST casa o
         caminho contra o cache de schema antes de falar com o banco e, sem
         achar, responde 404 com `PGRST205` e «Could not find the table
         'public.x' in the schema cache».

         A bancada mandava o SQL direto e devolvia o 42P01 do Postgres —
         outro código, outra frase. E o `dados.js` não traduzia o 205, só o
         202 (função) e o 204 (coluna): quem salvasse uma regra de preço
         entre publicar a tela e colar o 33 leria a frase crua, em inglês.
         Nada podia pegar isso enquanto a bancada não soubesse produzir o
         código. */
      const existe = await comPapel(req, cli => cli.query(
        `select to_regclass('public.' || $1) is not null as ok`, [tabela]));
      if(!existe.rows[0].ok){
        const e = new Error("Could not find the table 'public." + tabela
          + "' in the schema cache");
        e.status = 404;
        e.code = 'PGRST205';
        throw e;
      }

      const filtros = [], valores = [];
      let ordem = null, limite = null;
      for(const [k,v] of u.searchParams){
        if(k === 'select') continue;
        if(k === 'order'){ ordem = v.split('.')[0]; continue; }
        if(k === 'limit'){ limite = parseInt(v,10); continue; }
        if(v.startsWith('eq.')){
          valores.push(v.slice(3));
          filtros.push(`${k} = $${valores.length}`);
        }
      }
      const onde = filtros.length ? ' where ' + filtros.join(' and ') : '';

      if(req.method === 'GET'){
        const sql = `select * from public.${tabela}${onde}`
          + (ordem ? ` order by ${ordem}` : '') + (limite ? ` limit ${limite}` : '');
        const r = await comPapel(req, cli => cli.query(sql, valores));
        return json(res, 200, r.rows);
      }

      if(req.method === 'POST'){
        const b = await corpoDe(req) || {};
        const cols = Object.keys(b);
        const sql = `insert into public.${tabela} (${cols.join(',')})
                     values (${cols.map((_,i)=>'$'+(i+1)).join(',')}) returning *`;
        const r = await comPapel(req, cli => cli.query(sql, cols.map(c => b[c])));
        return json(res, 201, r.rows);
      }

      if(req.method === 'PATCH'){
        const b = await corpoDe(req) || {};
        const cols = Object.keys(b);
        const sets = cols.map((c,i) => `${c} = $${valores.length + i + 1}`).join(', ');
        const sql = `update public.${tabela} set ${sets}${onde} returning *`;
        const r = await comPapel(req, cli =>
          cli.query(sql, [...valores, ...cols.map(c => b[c])]));
        return json(res, 200, r.rows);
      }

      if(req.method === 'DELETE'){
        await comPapel(req, cli =>
          cli.query(`delete from public.${tabela}${onde}`, valores));
        return json(res, 204, {});
      }
    }

    // A bancada serve um config.js próprio, apontando para ela mesma. Assim
    // o config.js do repositório continua vazio (modo demonstração) e o
    // teste em nuvem não depende de ninguém editar arquivo.
    if(u.pathname === '/config.js'){
      res.writeHead(200, {'Content-Type':'text/javascript; charset=utf-8'});
      return res.end(`window.PEDIHUB = { url:'http://127.0.0.1:8123',
        chave:'chave-de-bancada', ambiente:'bancada' };`);
    }

    // ── Arquivos ──
    let p = u.pathname === '/' ? '/app.html' : u.pathname;
    const arq = path.join(RAIZ, p);
    if(fs.existsSync(arq) && fs.statSync(arq).isFile()){
      res.writeHead(200, {'Content-Type': TIPOS[path.extname(arq)] || 'application/octet-stream'});
      return res.end(fs.readFileSync(arq));
    }
    res.writeHead(404); res.end('nao achei ' + p);

  }catch(e){
    console.error('[erro]', req.method, req.url, '→', e.message);
    /* O `status` do erro era IGNORADO: tudo saía como 400, inclusive o 401 de
       chave no lugar errado e o de token vencido. Código que só vê 400 nunca
       aprende a renovar a sessão — e em produção, onde o 401 é 401, some com
       os dados da pessoa sem dizer nada. */
    return json(res, e.status || 400,
      { message: e.message, code: e.code, hint: e.hint, details: e.detail });
  }
});

http_.listen(8123, '127.0.0.1', () => console.log('bancada em http://127.0.0.1:8123'));
