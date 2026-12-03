/* ===========================================================================
   PediHub — o suporte por chamado, na tela (96_chamados)

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     PLAYWRIGHT=/caminho/node_modules/playwright node tests/chamados-tela.test.mjs

   "No suporte, em vez de WhatsApp, pode ser outra coisa?" O que se cobra:

     1. o botão Suporte (topo e menu) é um botão do painel, sem WhatsApp, e
        abre o chamado novo, que já leva o restaurante, a tela e o aparelho;
     2. o admin vê o chamado esperando, abre, lê e responde;
     3. a resposta acende o sino da dona; tocar abre a conversa e o sino apaga;
     4. a dona responde (volta a esperar o suporte) e dá por resolvido;
     5. o aviso do celular abre o painel em #suporte, com a janela aberta;
     6. no modo suporte, a plataforma não abre chamado em nome do restaurante;
     7. banco sem o 96: a janela oferece o WhatsApp, para ninguém ficar sem suporte;
     8. na demonstração, explica que o chamado não é enviado;
     9. celular sem nada saindo da tela, e nenhum erro no console.

   Com SAIDA=/pasta, grava as telas.
   =========================================================================== */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';
import pgLib from './pg.mjs';

const exigir = createRequire(import.meta.url);
const { chromium } = exigir(process.env.PLAYWRIGHT || 'playwright');
const CHROMIUM = process.env.CHROMIUM || '/opt/pw-browsers/chromium';
const RAIZ = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const BASE = process.env.BANCADA || 'http://127.0.0.1:8123';
const ESTATICO = process.env.BASE || 'http://127.0.0.1:8099/';
const SAIDA = process.env.SAIDA || '';

let passou = 0, falhou = 0;
const ok  = m => { console.log('  ✓ ' + m); passou++; };
const nao = (m, d) => { console.log('  ✗ ' + m + (d ? '\n      ' + d : '')); falhou++; };
const verdade = (m, c, d) => c ? ok(m) : nao(m, d || 'esperava verdadeiro');
const igual = (m, a, b) => JSON.stringify(a) === JSON.stringify(b) ? ok(m)
  : nao(m, `esperava ${JSON.stringify(b)}, veio ${JSON.stringify(a)}`);
const secao = t => console.log('\n' + t);
const limpo = t => String(t || '').replace(/\s+/g, ' ').trim();

function novaAba(){
  const g = {};
  const j = { PEDIHUB:{ url:BASE, chave:'k', ambiente:'bancada' },
    localStorage:{ getItem:k=>(k in g?g[k]:null), setItem:(k,v)=>{g[k]=String(v)},
                   removeItem:k=>{delete g[k]} } };
  new Function('window','console','fetch','localStorage',
    fs.readFileSync(path.join(RAIZ,'dados.js'),'utf8'))(
    j, { info(){}, error(){}, log(){} }, fetch, j.localStorage);
  return j.Dados;
}

const banco = new pgLib.Client({ host: process.env.PGHOST || '/tmp',
  port: +(process.env.PGPORT || 5444), user: process.env.PGUSER || 'postgres',
  database: process.env.PGBANCO || 'app' });
await banco.connect();
const linha = async (q, v) => (await banco.query(q, v)).rows[0];

const m = Date.now().toString(36) + Math.floor(Math.random() * 1000);
const tel = () => String(900000000 + Math.floor(Math.random() * 89999999));
const dona = novaAba();
await dona.criarConta({ email:`ch-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dona Chamado', telefone:'+5511' + tel() });
const NOME = 'Lanchonete do Chamado ' + m;
const cr = await dona.chamar('criar_salao', { p_nome_salao: NOME,
  p_tipo:'restaurante', p_telefone:'(11) 3333-4444', p_documento:null, p_origem:null });
const SALAO = cr[0].salao_id;
const plat = novaAba();
await plat.criarConta({ email:`chplat-${m}@teste.com`, senha:'minhasenhaboa', nome:'Plataforma', telefone:'+5511' + tel() });
await banco.query(`update public.perfis set super_admin = true where email = $1`, [`chplat-${m}@teste.com`]);
// Só os chamados deste teste na lista do admin (a bancada guarda os de outras voltas).
await banco.query(`update public.chamados set status = 'fechado', fechado_em = now() - interval '40 days'
                    where salao_id <> $1`, [SALAO]);

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
const texto = (p, sel) => p.evaluate(s => (document.querySelector(s) || {}).innerText || '', sel).then(limpo);
const foto = async (p, nome) => { if(SAIDA) await p.screenshot({ path: path.join(SAIDA, nome + '.png') }); };

async function abrir(sessao, url, largura = 390, rotas){
  const ctx = await nav.newContext(largura < 700
    ? { viewport:{ width:largura, height:820 }, isMobile:true, hasTouch:true, deviceScaleFactor: SAIDA ? 2 : 1 }
    : { viewport:{ width:largura, height:860 } });
  if(rotas) await rotas(ctx);
  const p = await ctx.newPage();
  p.on('pageerror', e => erros.push(url + ': ' + e.message));
  p.on('console', msg => { if(msg.type() === 'error' && !/Failed to load resource|favicon|ERR_|net::/i.test(msg.text())) erros.push(url + ' console: ' + msg.text()); });
  p.on('dialog', d => d.accept());
  await p.addInitScript(([b, s]) => { window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
    localStorage.setItem('pedihub.sessao', JSON.stringify(s)); }, [BASE, sessao]);
  await p.goto(BASE + '/' + url);
  return { ctx, p };
}
async function abrirPainel(largura, rotas, url = 'app.html'){
  const r = await abrir(dona.sessao(), url, largura, rotas);
  await r.p.waitForFunction(() => typeof bd !== 'undefined' && bd && Array.isArray(bd.saloes) && bd.planos && bd.planos.length,
    null, { timeout: 20000 });
  await r.p.waitForTimeout(1200);
  if(!/#suporte/.test(url)) await r.p.evaluate(() => { try{ fecharModal(); }catch(e){} });
  return r;
}
const modal = p => p.evaluate(() => ({
  aberta: document.getElementById('fundo').classList.contains('on'),
  titulo: (document.getElementById('modalTitulo').textContent || '').trim(),
  corpo: (document.getElementById('modalCorpo').innerText || '').replace(/\s+/g, ' ').trim(),
  botoes: [...document.querySelectorAll('#modalPe button')].map(b => b.textContent.replace(/\s+/g, ' ').trim()),
}));
const botao = (p, rotulo) => p.evaluate(r => {
  const b = [...document.querySelectorAll('#modalPe button')].find(x => x.textContent.replace(/\s+/g, ' ').trim() === r);
  if(b) b.click(); return !!b; }, rotulo);
const esperarTitulo = (p, re) => p.waitForFunction(r => new RegExp(r).test(document.getElementById('modalTitulo').textContent || '')
  && document.getElementById('fundo').classList.contains('on'), re.source, { timeout: 10000 }).catch(() => {});
const numeroDoSino = p => p.evaluate(() => { const n = document.getElementById('sinoNum'); return n && !n.hidden ? n.textContent : ''; });

/* ══════════════════════════════════════════════════════════════════════════ */
secao('1. O botão Suporte abre o chamado novo');
const { ctx: ctxC, p: pc } = await abrirPainel(390);
const bts = await pc.evaluate(() => ['btAjuda', 'latAjuda'].map(id => { const e = document.getElementById(id);
  return e ? { tag: e.tagName, txt: e.textContent.replace(/\s+/g, ' ').trim(), href: e.getAttribute('href'),
    fone: !!e.querySelector('svg rect'), visivel: !!(e.offsetWidth || e.offsetHeight) } : null; }));
igual('topo e menu: um botão "Suporte" com o fone, sem link para fora',
  bts.map(b => b && [b.tag, b.txt, b.href, b.fone]), [['BUTTON', 'Suporte', null, true], ['BUTTON', 'Suporte', null, true]]);
verdade('no celular o do topo está à vista', bts[0] && bts[0].visivel);
verdade('nenhum link do painel leva ao WhatsApp do suporte', await pc.evaluate(() =>
  ![...document.querySelectorAll('header.topo a, aside a')].some(a => /wa\.me\/5511963659620/.test(a.href || ''))));
await pc.click('#btAjuda');
await esperarTitulo(pc, /Novo chamado/);
let j = await modal(pc);
igual('sem chamado ainda, abre direto o chamado novo', j.titulo, 'Novo chamado');
verdade('com os assuntos prontos para tocar', /Pedidos.*Cardápio.*Impressora.*Link do cliente.*Pagamento e plano.*Outro/.test(j.corpo), j.corpo);
verdade('e diz o que vai junto: o restaurante e a tela de onde veio', j.corpo.includes('Vai junto: ' + NOME + ' · tela Pedidos'), j.corpo);
igual('botões: Cancelar e Enviar', j.botoes, ['Cancelar', 'Enviar']);
await foto(pc, 'chamado-novo-celular');
await pc.evaluate(() => [...document.querySelectorAll('.sup-tema')].find(b => b.textContent === 'Impressora').click());
igual('tocar no assunto preenche o campo', await pc.inputValue('#supAssunto'), 'Impressora');
await botao(pc, 'Enviar');
await pc.waitForTimeout(300);
igual('sem contar o que aconteceu, não envia e diz o que falta',
  await pc.evaluate(() => { const e = document.getElementById('supErro'); return e && !e.hidden ? e.textContent : ''; }),
  'Conte o que aconteceu.');
await pc.fill('#supTexto', 'Liguei a impressora e o pedido não sai.\nJá desliguei e liguei de novo.');
await botao(pc, 'Enviar');
await esperarTitulo(pc, /Chamado #\d+/);
j = await modal(pc);
verdade('enviado: abre a conversa do chamado, esperando o suporte',
  /^Chamado #\d+$/.test(j.titulo) && j.corpo.includes('Chamado enviado') && j.corpo.includes('Esperando o suporte'), JSON.stringify(j));
verdade('com a mensagem, do jeito que foi escrita', await pc.evaluate(() =>
  [...document.querySelectorAll('.sup-msg.nosso .sup-msg-txt')].map(x => x.textContent).join('|'))
  .then(t => t === 'Liguei a impressora e o pedido não sai.\nJá desliguei e liguei de novo.'));
igual('botões: Voltar, Resolvido e Enviar', j.botoes, ['Voltar', 'Resolvido', 'Enviar']);
const ch = await linha(`select id, numero, assunto, tela, aparelho, status from public.chamados where salao_id = $1`, [SALAO]);
igual('no banco: o assunto, a tela e a situação', [ch.assunto, ch.tela, ch.status], ['Impressora', 'Pedidos', 'aberto']);
verdade('e o aparelho de onde veio', /·/.test(ch.aparelho || ''), ch.aparelho);
await foto(pc, 'chamado-enviado-celular');

/* ══════════════════════════════════════════════════════════════════════════ */
secao('2. O admin vê, abre e responde');
{
  const { ctx, p } = await abrir(plat.sessao(), 'admin.html', 1100);
  await p.waitForSelector('#chamados table', { timeout: 15000 }).catch(() => {});
  igual('o título conta quem espera', await p.evaluate(() => document.getElementById('chTitulo').textContent.replace(/\s+/g, ' ').trim()), 'Chamados de suporte · 1 esperando você');
  igual('e a aba do navegador também', await p.title(), '(1) Plataforma | PediHub');
  const tr = await p.evaluate(n => { const t = [...document.querySelectorAll('#chamados tbody tr')].find(x => x.innerText.includes(n));
    return t ? t.innerText.replace(/\s+/g, ' ').trim() : ''; }, NOME);
  verdade('a linha: o número, o assunto, o restaurante, esperando você e a mensagem',
    tr.includes('#' + ch.numero + ' · Impressora') && tr.includes('esperando você') && tr.includes('Liguei a impressora'), tr);
  await p.evaluate(id => document.querySelector(`#chamados button[data-id="${id}"]`).click(), ch.id);
  await p.waitForSelector('#chAberto', { timeout: 10000 }).catch(() => {});
  const ab = await texto(p, '#chAberto');
  verdade('aberto: a conversa, a tela e o aparelho', ab.includes('Liguei a impressora') && ab.includes('Tela: Pedidos')
    && ab.includes('Aparelho:'), ab);
  verdade('e o link para abrir o painel do restaurante no modo suporte', await p.evaluate(s =>
    !!document.querySelector(`#chAberto a[href="app.html?suporte=${s}"]`), SALAO));
  await p.fill('#chResposta', 'Confira se a impressora está como padrão no Windows.');
  await p.click('#chBtResponder');
  await p.waitForFunction(() => /respondido/.test((document.getElementById('chAberto') || {}).innerText || ''), null, { timeout: 10000 }).catch(() => {});
  verdade('respondido: a resposta aparece na conversa', (await texto(p, '#chAberto')).includes('Suporte PediHub')
    && (await texto(p, '#chAberto')).includes('padrão no Windows'));
  igual('e o título não conta mais esse', await p.evaluate(() => document.getElementById('chTitulo').textContent.replace(/\s+/g, ' ').trim()), 'Chamados de suporte');
  igual('no banco: respondido, com a mensagem do suporte',
    await linha(`select c.status, (select count(*)::int from public.chamado_mensagens m where m.chamado_id = c.id and m.de = 'suporte') as n
                   from public.chamados c where c.id = $1`, [ch.id]), { status: 'respondido', n: 1 });
  if(SAIDA) await p.screenshot({ path: path.join(SAIDA, 'chamado-admin.png'), fullPage: false });
  await p.evaluate(() => voltarAosChamados());
  await p.waitForTimeout(800);
  verdade('de volta à lista, o chamado aparece respondido', (await texto(p, '#chamados')).includes('respondido'));
  await ctx.close();
}

/* ══════════════════════════════════════════════════════════════════════════ */
secao('3. A resposta no sino da dona');
await pc.evaluate(() => { fecharModal(); pedirSino(true); });
await pc.waitForFunction(() => { const n = document.getElementById('sinoNum'); return n && !n.hidden; }, null, { timeout: 15000 }).catch(() => {});
igual('o sino acende com 1', await numeroDoSino(pc), '1');
await pc.click('#btSino');
await pc.waitForTimeout(400);
const itemSino = await texto(pc, '#sinoPainel');
verdade('a linha diz que o suporte respondeu', itemSino.includes('O suporte respondeu seu chamado'), itemSino);
await pc.evaluate(() => [...document.querySelectorAll('#sinoPainel .sino-item')].find(b => /suporte respondeu/.test(b.textContent)).click());
await esperarTitulo(pc, /Chamado #/);
j = await modal(pc);
verdade('tocar abre o chamado, com a resposta do suporte', j.corpo.includes('Suporte PediHub') && j.corpo.includes('padrão no Windows')
  && j.corpo.includes('Respondido'), j.corpo);
await pc.waitForFunction(() => { const n = document.getElementById('sinoNum'); return n && n.hidden; }, null, { timeout: 15000 }).catch(() => {});
igual('lido: o sino apaga', await numeroDoSino(pc), '');
await foto(pc, 'chamado-respondido-celular');

/* ══════════════════════════════════════════════════════════════════════════ */
secao('4. A dona responde e dá por resolvido');
await pc.fill('#supResposta', 'Ainda não saiu.');
await botao(pc, 'Enviar');
await pc.waitForFunction(() => /Mensagem enviada/.test(document.getElementById('modalCorpo').innerText), null, { timeout: 10000 }).catch(() => {});
j = await modal(pc);
verdade('enviada: volta a esperar o suporte', j.corpo.includes('Mensagem enviada') && j.corpo.includes('Esperando o suporte'), j.corpo);
await botao(pc, 'Resolvido');
await pc.waitForFunction(() => /marcado como resolvido/.test(document.getElementById('modalCorpo').innerText), null, { timeout: 10000 }).catch(() => {});
j = await modal(pc);
verdade('resolvido: diz que escrever de novo reabre', j.corpo.includes('Resolvido') && /escreva abaixo que ele reabre/.test(j.corpo), j.corpo);
igual('e o botão Resolvido sai', j.botoes, ['Voltar', 'Enviar']);
igual('no banco: fechado, com 3 mensagens', await linha(`select status, (select count(*)::int from public.chamado_mensagens
  where chamado_id = $1) as n from public.chamados where id = $1`, [ch.id]), { status: 'fechado', n: 3 });
await botao(pc, 'Voltar');
await pc.waitForSelector('#modalCorpo .sup-lista', { timeout: 10000 }).catch(() => {});
j = await modal(pc);
verdade('Voltar: a lista dos chamados, com este resolvido', j.titulo === 'Suporte' && j.corpo.includes('#' + ch.numero + ' · Impressora')
  && j.corpo.includes('Resolvido'), JSON.stringify(j));
igual('e os botões Fechar e Novo chamado', j.botoes, ['Fechar', 'Novo chamado']);
await botao(pc, 'Novo chamado');
await esperarTitulo(pc, /Novo chamado/);
igual('com chamado na lista, o chamado novo volta para ela', (await modal(pc)).botoes, ['Voltar', 'Enviar']);
const largo = await pc.evaluate(() => ({ sw: document.documentElement.scrollWidth, w: innerWidth,
  fora: [...document.querySelectorAll('#modalCorpo *')].filter(e => e.getBoundingClientRect().right > innerWidth + 1).length }));
verdade('celular: nada da janela sai da tela', largo.sw <= largo.w && largo.fora === 0, JSON.stringify(largo));
await ctxC.close();

/* ══════════════════════════════════════════════════════════════════════════ */
secao('5. O aviso do celular abre o painel em #suporte');
{
  const { ctx, p } = await abrirPainel(1100, null, 'app.html#suporte');
  await p.waitForSelector('#modalCorpo .sup-lista', { timeout: 10000 }).catch(() => {});
  j = await modal(p);
  verdade('a janela dos chamados abre sozinha', j.aberta && j.titulo === 'Suporte' && j.corpo.includes('Impressora'), JSON.stringify(j));
  igual('e o endereço perde o #suporte (recarregar não reabre)', await p.evaluate(() => location.hash), '');
  // Com o painel já aberto, o service worker só troca o endereço.
  await p.evaluate(() => { fecharModal(); location.hash = 'suporte'; });
  await p.waitForSelector('#modalCorpo .sup-lista', { timeout: 10000 }).catch(() => {});
  verdade('com o painel já aberto, o #suporte abre a janela', (await modal(p)).aberta);
  await ctx.close();
}

/* ══════════════════════════════════════════════════════════════════════════ */
secao('6. No modo suporte, a plataforma não abre chamado pelo restaurante');
{
  const { ctx, p } = await abrir(plat.sessao(), 'app.html?suporte=' + SALAO, 1100);
  await p.waitForFunction(() => typeof emSuporte === 'function' && emSuporte(), null, { timeout: 20000 }).catch(() => {});
  await p.waitForTimeout(800);
  await p.evaluate(() => { try{ fecharModal(); }catch(e){} document.getElementById('btAjuda').click(); });
  await p.waitForTimeout(500);
  j = await modal(p);
  verdade('a janela diz que os chamados ficam no painel da plataforma', /modo suporte/.test(j.corpo)
    && /painel da plataforma/.test(j.corpo), JSON.stringify(j));
  await ctx.close();
}

/* ══════════════════════════════════════════════════════════════════════════ */
secao('7. Banco sem o 96: a janela oferece o WhatsApp');
{
  const { ctx, p } = await abrirPainel(390, async c => c.route('**/rpc/chamados_do_restaurante', r => r.fulfill({ status: 404,
    headers: { 'Access-Control-Allow-Origin': '*', 'Content-Type': 'application/json' },
    body: JSON.stringify({ code: 'PGRST202', message: 'Could not find the function public.chamados_do_restaurante(p_salao) in the schema cache' }) })));
  await p.click('#btAjuda');
  await p.waitForTimeout(800);
  j = await modal(p);
  verdade('diz que está sendo ligado e oferece o WhatsApp', /sendo ligado/.test(j.corpo) && j.botoes.includes('Abrir o WhatsApp'), JSON.stringify(j));
  // Sem internet na bancada: o endereço que a janela nova abriria é o que conta.
  await p.evaluate(() => { window.__aberto = ''; window.open = u => { window.__aberto = u; return null; }; });
  await botao(p, 'Abrir o WhatsApp');
  const aberta = await p.evaluate(() => window.__aberto);
  verdade('e abre o WhatsApp do suporte com o restaurante na mensagem', /wa\.me\/5511963659620/.test(aberta)
    && decodeURIComponent(aberta).includes(NOME), aberta);
  await ctx.close();
}

/* ══════════════════════════════════════════════════════════════════════════ */
secao('8. Na demonstração');
{
  const ctx = await nav.newContext({ viewport:{ width:1100, height:800 } });
  const p = await ctx.newPage();
  p.on('pageerror', e => erros.push('demo: ' + e.message));
  await p.goto(ESTATICO + 'app.html?demo=1');
  await p.waitForTimeout(2600);
  await p.evaluate(() => { try{ fecharModal(); }catch(e){} document.getElementById('btAjuda').click(); });
  await p.waitForTimeout(400);
  j = await modal(p);
  verdade('explica que o chamado não é enviado na demonstração', /Na demonstração, o chamado não é enviado/.test(j.corpo), JSON.stringify(j));
  await ctx.close();
}

/* ══════════════════════════════════════════════════════════════════════════ */
secao('9. Sem erro no console');
igual('nenhum erro de página ou de console', erros, []);

await nav.close();
await banco.end();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
