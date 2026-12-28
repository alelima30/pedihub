/* ===========================================================================
   PediHub — o worker das mensagens da agenda
   Supabase Edge Function (Deno). Roda NO SERVIDOR, nunca no navegador.

   ── O QUE ELE MANDA, E O QUE NÃO ──────────────────────────────────────────
   Confirmação, lembrete, resumo do dia e o aviso para quem vai atender. Só
   isso. Campanha tem worker próprio (`enviar-campanha`), e a separação não é
   arrumação: são cadências, cotas e regras de consentimento diferentes.

   ── POR QUE ESTE ARQUIVO NÃO PODE VIRAR JAVASCRIPT DO PAINEL ──────────────
   Ele é um dos dois lugares do projeto que enxergam duas credenciais:

     WHATSAPP_TOKEN            manda mensagem em nome do restaurante
     SUPABASE_SERVICE_ROLE_KEY passa por cima de TODO o RLS

   Qualquer uma delas no painel é o fim do isolamento entre restaurantes — o painel
   é HTML servido do GitHub Pages, e tudo o que chega nele é público por
   construção. As duas vivem em variáveis de ambiente da função.

   ── A REGRA QUE MANDA ─────────────────────────────────────────────────────
   NADA É MARCADO COMO ENVIADO SEM TER SIDO ENVIADO.

   Este arquivo é o único caminho do sistema que escreve 'enviado', e ele só
   escreve depois de a Graph API responder OK. Sem credencial configurada ele
   não roda: devolve 503 e a fila fica intacta, com tudo pendente — que é a
   verdade e é o que o painel mostra.

   ── QUEM CHAMA ────────────────────────────────────────────────────────────
   O `pg_cron`, a cada 15 segundos, pela SQL do README ao lado. Não há laço
   infinito aqui: função de borda que roda para sempre é função que morre no
   meio e leva a fila junto.

   Cada chamada faz duas coisas: põe os resumos do dia na fila (para os
   restaurantes cuja hora chegou) e despacha o que está vencendo.
   =========================================================================== */

/* Os avisos no celular (59_push.sql). Não dependem do WhatsApp: rodam antes
   da checagem das credenciais da Meta, e nunca contam na franquia. */
import { gerarChaves, enviar as enviarPush } from './webpush.js';
/* O WhatsApp da lanchonete (101): os avisos do pedido da casa que conectou o
   próprio número saem por ele, com o token dela (lido do banco). */
import { despachar as despacharLojas } from '../_wa/loja.js';

const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const SERVICE_KEY  = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const WA_TOKEN     = Deno.env.get('WHATSAPP_TOKEN');
const WA_PHONE_ID  = Deno.env.get('WHATSAPP_PHONE_ID');
const WA_VERSAO    = Deno.env.get('WHATSAPP_API_VERSAO') ?? 'v27.0';
// O idioma dos modelos cadastrados na Meta. Errar aqui devolve 132001
// ("template does not exist"), que não diz que o problema é o idioma.
const WA_IDIOMA    = Deno.env.get('WHATSAPP_IDIOMA') ?? 'pt_BR';
const SEGREDO      = Deno.env.get('CRON_SEGREDO');

// Teto de tempo por chamada, abaixo do limite da plataforma: parar sozinho
// antes de ser derrubado deixa a fila num estado que a próxima volta entende.
// E abaixo dos 15 segundos entre uma volta e outra: duas voltas ao mesmo
// tempo mandariam o dobro por segundo, e a cadência de baixo deixaria de
// valer justamente no lote grande dos lembretes da manhã.
const TETO_MS = 12_000;
const ENTRE_MS = 900;

type Alvo = { id: string; salao_id: string; destino: string;
              corpo: string; tipo: string;
              modelo: string | null; variaveis: string[] | null };

async function rpc(nome: string, corpo: Record<string, unknown>) {
  const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${nome}`, {
    method: 'POST',
    headers: {
      apikey: SERVICE_KEY,
      Authorization: `Bearer ${SERVICE_KEY}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify(corpo),
  });
  if (!r.ok) throw new Error(`${nome}: ${r.status} ${await r.text()}`);
  const t = await r.text();
  return t ? JSON.parse(t) : null;
}

/* O número em formato internacional. O banco guarda só dígitos; a Meta quer
   com código de país. Número brasileiro sem o 55 é o erro mais comum aqui, e
   ele falha calado do outro lado — a mensagem some sem devolver erro. */
function paraMeta(digitos: string): string {
  const so = digitos.replace(/\D/g, '');
  if (so.length >= 12 && so.startsWith('55')) return so;
  if (so.length === 10 || so.length === 11) return '55' + so;
  return so;
}

/* ⚠ POR QUE MODELO, E NÃO TEXTO LIVRE.

   O WhatsApp só aceita texto livre dentro de 24 horas contadas da última
   mensagem que a PESSOA mandou para o número. Nossas quatro mensagens são
   todas fora dessa janela — a cliente marcou pelo link do site e nunca
   escreveu para o restaurante. Texto livre aqui volta com o erro 131047, sempre.

   Então o que viaja é o nome do modelo aprovado na Meta e as variáveis na
   ordem. O `corpo`, com emoji e quebra de linha, continua sendo gravado no
   banco: é o que o histórico do painel mostra, e é o registro do que foi dito.

   O texto de cada modelo está em MODELOS.md, ao lado. A ordem das variáveis
   ali e a de `variaveis_agendamento()` no banco são um contrato — modelo
   aprovado praticamente não se edita. */
async function mandar(alvo: Alvo) {
  const destino = alvo.destino;

  /* Sem modelo é linha antiga, criada antes desta mudança. Vai como texto
     livre: se estiver fora da janela a Meta recusa com 131047, o erro fica
     gravado na linha, e isso é melhor do que inventar um modelo que não
     existe — que falha igual, sem dizer por quê. */
  const pedido = alvo.modelo
    ? {
        messaging_product: 'whatsapp',
        to: paraMeta(destino),
        type: 'template',
        template: {
          name: alvo.modelo,
          language: { code: WA_IDIOMA },
          components: (alvo.variaveis ?? []).length
            ? [{ type: 'body',
                 parameters: (alvo.variaveis ?? []).map((v) => ({
                   type: 'text', text: String(v) })) }]
            : [],
        },
      }
    : {
        messaging_product: 'whatsapp',
        to: paraMeta(destino),
        type: 'text',
        text: { preview_url: false, body: alvo.corpo },
      };

  const r = await fetch(
    `https://graph.facebook.com/${WA_VERSAO}/${WA_PHONE_ID}/messages`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${WA_TOKEN}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify(pedido),
    });

  const resposta = await r.json().catch(() => ({}));
  if (r.ok) {
    return { ok: true as const, wamId: resposta?.messages?.[0]?.id ?? null };
  }
  const erro = resposta?.error ?? {};
  return {
    ok: false as const,
    codigo: String(erro.code ?? r.status),
    msg: String(erro.message ?? 'falha ao enviar').slice(0, 300),
  };
}

/* Compara sem parar na primeira letra diferente: o tempo da resposta não
   conta a quem está chutando quantas letras acertou. */
function iguais(a: string, b: string): boolean {
  const ta = new TextEncoder().encode(a);
  const tb = new TextEncoder().encode(b);
  let dif = ta.length ^ tb.length;
  for (let i = 0; i < Math.max(ta.length, tb.length); i++) {
    dif |= (ta[i] ?? 0) ^ (tb[i] ?? 0);
  }
  return dif === 0;
}

/* ── O CORREIO DOS AVISOS NO CELULAR ──────────────────────────────────────
   As chaves VAPID nascem UMA vez, aqui, na primeira volta, e moram no banco
   (push_config) — nunca no navegador, nunca em variável que alguém precisa
   configurar. O banco se recusa a sobrescrever: se duas voltas gerarem ao
   mesmo tempo, vale a primeira e a segunda lê a que ficou. */
let chavesPush: { publica: string; privadaJwk: JsonWebKey; contato: string } | null = null;
async function chavesDoCorreio() {
  if (chavesPush) return chavesPush;
  let c = await rpc('push_config_ler', {});
  if (!c) c = await rpc('push_config_gravar', { p_chaves: await gerarChaves() });
  chavesPush = c;
  return c;
}

type AvisoPush = { id: number; titulo: string; corpo: string; url: string;
                   endpoint: string; p256dh: string; auth: string };

async function despacharAvisos() {
  let enviados = 0, falhas = 0;
  const ate = Date.now() + 4_000;          // o resto da volta é do WhatsApp
  /* As chaves primeiro, mesmo com a fila vazia: o painel precisa da pública
     para o PRIMEIRO aparelho ligar o aviso — sem ela não há inscrição, e sem
     inscrição a fila nunca teria nada. Depois da primeira volta, fica na
     memória da função e não custa nada. */
  const chaves = await chavesDoCorreio();
  let lote = await rpc('push_proxima', { p_lote: 10 }) as AvisoPush[];
  while (lote && lote.length) {
    for (const a of lote) {
      const r = await enviarPush(chaves, a,
        { titulo: a.titulo, corpo: a.corpo, url: a.url, tag: 'pedihub-' + a.id });
      await rpc('push_resultado', { p_id: a.id, p_ok: r.ok, p_codigo: r.ok ? null : r.codigo });
      if (r.ok) enviados++;
      else { falhas++; console.error('enviar-notificacoes: aviso no celular falhou', r.codigo); }
    }
    if (Date.now() > ate) break;
    lote = await rpc('push_proxima', { p_lote: 10 }) as AvisoPush[];
  }
  if (enviados || falhas)
    console.log('enviar-notificacoes avisos', JSON.stringify({ enviados, falhas }));
  return { enviados, falhas };
}

Deno.serve(async (req) => {
  /* ⚠ A PORTA É O SEGREDO, E ELA FECHA SEM ELE.

     A função é publicada com --no-verify-jwt: o `pg_cron` chama sem token do
     Supabase, e o gateway barrava antes de chegar aqui (401 "Missing
     authorization header" — foi o que apareceu no net._http_response no dia
     em que o despertador foi ligado). Quem guarda a porta é este cabeçalho.

     E por isso, sem CRON_SEGREDO configurado, NÃO entra ninguém. Antes era
     "sem segredo, porta aberta" — aceitável enquanto o gateway exigia JWT,
     um botão de disparo público depois que deixou de exigir. */
  if (!SEGREDO) {
    console.error('enviar-notificacoes: falta o segredo CRON_SEGREDO. '
                + 'Ninguém entra até ele ser configurado.');
    return new Response(JSON.stringify({ erro: 'CRON_SEGREDO não configurado' }), {
      status: 503, headers: { 'Content-Type': 'application/json; charset=utf-8' } });
  }
  if (!iguais(req.headers.get('x-cron-segredo') ?? '', SEGREDO)) {
    return new Response(JSON.stringify({ erro: 'não autorizado' }), {
      status: 401, headers: { 'Content-Type': 'application/json; charset=utf-8' } });
  }

  /* ── OS AVISOS NO CELULAR, PRIMEIRO ────────────────────────────────────
     Antes do WhatsApp, e sem depender dele: o restaurante sem a Meta configurada
     continua recebendo o aviso de horário novo no celular. Erro aqui não
     derruba a volta do WhatsApp — é registrado e a vida segue. */
  let avisos = { enviados: 0, falhas: 0 };
  try { avisos = await despacharAvisos(); }
  catch (e) {
    console.error('enviar-notificacoes: avisos no celular falharam:',
      String((e as Error).message).slice(0, 300));
  }

  /* ── O WHATSAPP DAS CASAS CONECTADAS (101) ─────────────────────────────
     Também antes da checagem do número central: a casa que conectou o
     próprio WhatsApp manda pelo número dela, com o token dela, mesmo que o
     número central do PediHub não exista. Erro aqui não derruba o resto. */
  let lojas = { enviadas: 0, falhas: 0 };
  try {
    lojas = await despacharLojas({ fetch, rpc, env: { versao: WA_VERSAO, idioma: WA_IDIOMA } },
      Date.now() + 5_000, ENTRE_MS);
    if (lojas.enviadas || lojas.falhas)
      console.log('enviar-notificacoes lojas', JSON.stringify(lojas));
  } catch (e) {
    console.error('enviar-notificacoes: WhatsApp das casas falhou:',
      String((e as Error).message).slice(0, 300));
  }

  /* ⚠ SEM CREDENCIAL, NÃO SE INVENTA ENVIO.

     A tentação aqui seria "marcar como enviado para o painel ficar bonito".
     O resultado disso é o restaurante parar de ligar para a cliente confiando num
     aviso que ninguém recebeu. Devolve 503, a fila fica intacta, e o painel
     continua dizendo pendente — que é a verdade. */
  if (!WA_TOKEN || !WA_PHONE_ID) {
    /* No LOG, e não só na resposta. Quem vai olhar aqui é alguém tentando
       entender por que a fila não anda — e a resposta HTTP some: o `pg_cron`
       chama, recebe e descarta o corpo. Sem esta linha, o log da função mostra
       uma parede de 503 sem dizer o que falta. */
    console.error('enviar-notificacoes: faltam WHATSAPP_TOKEN e/ou '
                + 'WHATSAPP_PHONE_ID. A fila fica intacta, com tudo pendente.');
    return new Response(JSON.stringify({
      erro: 'WhatsApp não configurado',
      detalhe: 'Faltam WHATSAPP_TOKEN e/ou WHATSAPP_PHONE_ID. '
             + 'A fila continua intacta, com tudo pendente.',
    }), { status: 503, headers: { 'Content-Type': 'application/json; charset=utf-8' } });
  }

  const ate = Date.now() + TETO_MS;
  let enviadas = 0, falhas = 0, resumos = 0;

  try {
    // Primeiro os resumos do dia entram na fila. Idempotente por dia: chamar
    // isto de minuto em minuto cria uma linha só.
    resumos = (await rpc('gerar_resumos', {})) ?? 0;

    while (Date.now() < ate) {
      const lote = await rpc('notificacao_proxima', { p_lote: 1 }) as Alvo[];
      if (!lote || lote.length === 0) break;
      const alvo = lote[0];

      let r;
      try {
        r = await mandar(alvo);
      } catch (e) {
        r = { ok: false as const, codigo: 'rede',
              msg: String((e as Error).message).slice(0, 300) };
      }

      await rpc('notificacao_resultado', {
        p_id: alvo.id,
        p_ok: r.ok,
        p_wam_id: r.ok ? r.wamId : null,
        p_codigo: r.ok ? null : r.codigo,
        p_msg: r.ok ? null : r.msg,
      });

      if (r.ok) { enviadas++; }
      else {
        falhas++;
        /* O código do erro, nunca o destino nem o corpo: o log de função é
           lido por gente de suporte, e o corpo tem nome e horário de cliente.
           O motivo por extenso fica na linha da fila, que o painel mostra. */
        console.error('enviar-notificacoes: falhou', alvo.tipo, r.codigo);
      }

      // Cadência. Sem ela, um lote grande de lembretes sai como rajada — e
      // rajada é o padrão que a Meta lê como robô.
      await new Promise((s) => setTimeout(s, ENTRE_MS));
    }

    /* A volta que não fez nada não vira linha: são 1.440 chamadas por dia, e
       a esmagadora maioria não tem o que despachar. Log que enche sozinho é
       log que ninguém abre. */
    if (resumos || enviadas || falhas) {
      console.log('enviar-notificacoes',
        JSON.stringify({ resumos, enviadas, falhas }));
    }
    return new Response(JSON.stringify({ resumos, enviadas, falhas }), {
      headers: { 'Content-Type': 'application/json; charset=utf-8' } });
  } catch (e) {
    console.error('enviar-notificacoes falhou:',
      String((e as Error).message).slice(0, 300));
    return new Response(JSON.stringify({ erro: String((e as Error).message) }), {
      status: 500, headers: { 'Content-Type': 'application/json; charset=utf-8' } });
  }
});
