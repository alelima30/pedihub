/* ===========================================================================
   PediHub — conectar o WhatsApp da lanchonete pela Meta (101)

   Supabase Edge Function (Deno). Chamada pelo painel, COM a sessão de quem
   está nele: a função confere a sessão no /auth/v1/user e pergunta ao banco,
   como essa pessoa, se ela é dona ou administra a casa.

     POST { acao: 'conectar', salaoId, code, wabaId, phoneId, coexistencia }
          o código de uso único que a janela da Meta devolveu ao painel
     POST { acao: 'conferir', salaoId }       os modelos, e religa a casa parada
     POST { acao: 'teste', salaoId, telefone } manda o "pedido aceito" de exemplo
     POST { acao: 'desconectar', salaoId }

   A lógica mora em ../_wa/loja.js (o mesmo arquivo que a bancada testa e
   que o worker enviar-notificacoes usa para mandar pelo número da casa).

   Segredo (Edge Functions → Secrets): META_APP_SECRET. Ele NUNCA vai para o
   painel. O App ID é público: está no config.js e aqui embaixo.
   O token de cada casa mora no banco, numa tabela que só o servidor lê.
   =========================================================================== */
import { acao } from '../_wa/loja.js';

const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const SERVICE_KEY  = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const ANON_KEY     = Deno.env.get('SUPABASE_ANON_KEY')!;

const CORS = {
  'Access-Control-Allow-Origin': Deno.env.get('PAINEL_ORIGEM') ?? '*',
  'Access-Control-Allow-Headers': 'authorization, content-type, apikey, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const responder = (corpo: unknown, status = 200) =>
  new Response(JSON.stringify(corpo), { status, headers: { ...CORS, 'Content-Type': 'application/json; charset=utf-8' } });

const chamar = async (chave: string, auth: string, nome: string, args: unknown) => {
  const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${nome}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', apikey: chave, Authorization: auth },
    body: JSON.stringify(args),
  });
  if (!r.ok) throw new Error(`${nome}: ${r.status} ${(await r.text()).slice(0, 200)}`);
  const t = await r.text();
  return t ? JSON.parse(t) : null;
};

const ctx = {
  fetch,
  rpc: (nome: string, args: unknown) => chamar(SERVICE_KEY, `Bearer ${SERVICE_KEY}`, nome, args),
  env: {
    // O ID do app PediHub na Meta. Público (é o mesmo do config.js); o segredo é o META_APP_SECRET.
    appId: Deno.env.get('META_APP_ID') ?? '30677137678555790',
    appSecret: Deno.env.get('META_APP_SECRET') ?? '',
    versao: Deno.env.get('WHATSAPP_API_VERSAO') ?? 'v27.0',
    idioma: Deno.env.get('WHATSAPP_IDIOMA') ?? 'pt_BR',
  },
};

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return responder({ erro: 'method' }, 405);
  try {
    const auth = req.headers.get('Authorization') ?? '';
    const quem = auth.startsWith('Bearer ')
      ? await fetch(`${SUPABASE_URL}/auth/v1/user`, { headers: { apikey: ANON_KEY, Authorization: auth } })
          .then(r => r.ok ? r.json() : null).catch(() => null)
      : null;
    if (!quem?.id) return responder({ erro: 'Faça login de novo.' }, 401);

    const corpo = await req.json().catch(() => ({}));
    const r = await acao(ctx, corpo,
      (nome: string, args: unknown) => chamar(ANON_KEY, auth, nome, args));
    return responder(r.corpo, r.status);
  } catch (e) {
    console.error('whatsapp-conectar', String(e).slice(0, 300));
    return responder({ erro: 'Não consegui falar com a Meta agora.' }, 500);
  }
});
