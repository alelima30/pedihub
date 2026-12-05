/* ===========================================================================
   PediHub — o passo a passo do restaurante, NA NUVEM (bancada)

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     PLAYWRIGHT=/caminho/node_modules/playwright node tests/passo-a-passo-nuvem.test.mjs

   O passo-a-passo-tela.test.mjs roda na demonstração, onde o `cfg` vive no
   navegador e não há servidor para perguntar nada. Aqui o restaurante é de
   verdade, no Postgres com RLS:
     1. restaurante recém-criado: a faixa conta o que falta, o cardápio falta;
     2. a senha do gerente é perguntada ao servidor: sem senha, falta; com a
        senha criada, ✓ ao reabrir;
     3. a marca à mão ("Trabalho sozinho") e o "Ocultar" da faixa chegam ao
        banco em saloes.cfg.passos, sem apagar o resto do cfg (pedidos, tempo);
     4. quem é da recepção não vê a faixa.
   =========================================================================== */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';
import pg from './pg.mjs';

const exigir = createRequire(import.meta.url);
const { chromium } = exigir(process.env.PLAYWRIGHT || 'playwright');
const CHROMIUM = process.env.CHROMIUM || '/opt/pw-browsers/chromium';
const RAIZ = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const BASE = process.env.BANCADA || 'http://127.0.0.1:8123';

let passou = 0, falhou = 0;
const ok  = m => { console.log('  ✓ ' + m); passou++; };
const nao = (m, d) => { console.log('  ✗ ' + m + (d ? '\n      ' + d : '')); falhou++; };
const igual = (m, a, b) => JSON.stringify(a) === JSON.stringify(b) ? ok(m)
  : nao(m, `esperava ${JSON.stringify(b)}, veio ${JSON.stringify(a)}`);
const verdade = (m, c, d) => c ? ok(m) : nao(m, d || 'esperava verdadeiro');
const secao = t => console.log('\n' + t);

function aba(){
  const g = {};
  const j = { PEDIHUB:{ url:BASE, chave:'k', ambiente:'bancada' },
    localStorage:{ getItem:k=>(k in g?g[k]:null), setItem:(k,v)=>{g[k]=String(v)},
                   removeItem:k=>{delete g[k]} } };
  new Function('window','console','fetch','localStorage',
    fs.readFileSync(path.join(RAIZ,'dados.js'),'utf8'))(
    j, { info(){}, error(){}, log(){} }, fetch, j.localStorage);
  return j.Dados;
}

const m = Date.now().toString(36) + Math.floor(Math.random()*1000);
const dono = aba();
await dono.criarConta({ email:`passos-dono-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono dos Passos',
  telefone:'+5511' + (932000000 + (Date.now() % 9000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Lanche Passos ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3394', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id;
await dono.atualizar('saloes', salaoId, { cfg:{ pedidos:{ tempo:'30 min' } } });

const ana = aba();
await ana.criarConta({ email:`passos-ana-${m}@teste.com`, senha:'minhasenhaboa', nome:'Ana do Balcão',
  telefone:'+5511' + (933000000 + (Date.now() % 9000000)) });
const banco = new pg.Client({ host: process.env.PGHOST || '/tmp', port: Number(process.env.PGPORT || 5444),
  user: process.env.PGUSER || 'postgres', database: process.env.PGBANCO || 'app' });
await banco.connect();
await banco.query(`insert into public.vinculos (perfil_id, salao_id, papel, status) values ($1, $2, 'recepcao', 'ativo')`,
  [ana.sessao().usuarioId, salaoId]);
const cfgNoBanco = async () => (await banco.query('select cfg from public.saloes where id = $1', [salaoId])).rows[0].cfg || {};

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
async function painel(sessao){
  const ctx = await nav.newContext({ viewport:{ width:1300, height:900 } });
  await ctx.addInitScript(([b, s]) => {
    window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
    if(location.pathname.endsWith('app.html')) localStorage.setItem('pedihub.sessao', JSON.stringify(s));
  }, [BASE, sessao]);
  const p = await ctx.newPage();
  p.on('pageerror', e => erros.push(e.message));
  p.on('dialog', d => d.accept());
  await p.goto(BASE + '/app.html');
  await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.saloes) && Array.isArray(bd.vinculos),
    null, { timeout: 20000 });
  await p.evaluate(sid => { if(salaoAtual !== sid && typeof trocarSalao === 'function') trocarSalao(sid); irPara('pedidos'); }, salaoId);
  await p.waitForTimeout(900);
  return p;
}
const situacao = p => p.evaluate(() => Object.fromEntries(
  [...document.querySelectorAll('#ppCorpo .pp-item')].map(li =>
    [li.dataset.passo, ['feito', 'nao', 'falta'].find(c => li.classList.contains(c))])));
const faixa = p => p.evaluate(() => {
  pintarFaixaPrimeiroDia();
  const f = document.getElementById('faixaPrimeiroDia');
  return { vis: f.style.display !== 'none' && !!f.textContent.trim(), txt: f.textContent.replace(/\s+/g, ' ').trim() };
});
const abrirEsperando = async p => {
  await p.evaluate(() => abrirPassoAPasso());
  // A pergunta ao servidor (senha do gerente) volta e redesenha.
  await p.waitForTimeout(1200);
};

/* ── 1. Recém-criado ───────────────────────────────────────────────────── */
secao('1. Restaurante recém-criado');
const p = await painel(dono.sessao());
{
  const f = await faixa(p);
  verdade('a faixa aparece e conta os passos', f.vis && /\d de 7 passos prontos/.test(f.txt), f.txt);
  await abrirEsperando(p);
  const st = await situacao(p);
  igual('sem item no link, o cardápio falta', st.cardapio, 'falta');
  igual('sem horário, o horário falta', st.horario, 'falta');
  igual('sem senha do gerente (perguntado ao servidor), falta', st.senha, 'falta');
}

/* ── 2. A senha do gerente ─────────────────────────────────────────────── */
secao('2. A senha do gerente, pelo servidor');
{
  await p.evaluate(() => fecharModal());
  await dono.chamar('definir_senha_gerente', { p_salao: salaoId, p_senha: '4821' });
  await abrirEsperando(p);
  igual('com a senha criada, ✓ ao reabrir', (await situacao(p)).senha, 'feito');
}

/* ── 3. As marcas chegam ao banco ──────────────────────────────────────── */
secao('3. A marca à mão e o "Ocultar" vão para o banco');
{
  await p.click('#ppCorpo [data-passo="equipe"] .pp-marca:has-text("Trabalho sozinho")');
  await p.waitForTimeout(1500);
  let cfg = await cfgNoBanco();
  igual('saloes.cfg.passos.equipe = "nao"', (cfg.passos || {}).equipe, 'nao');
  igual('e o resto do cfg continua (tempo de entrega)', (cfg.pedidos || {}).tempo, '30 min');
  await p.evaluate(() => fecharModal());
  await p.click('#faixaPrimeiroDia .btn:has-text("Ocultar")');
  await p.waitForTimeout(1500);
  cfg = await cfgNoBanco();
  igual('"Ocultar" grava cfg.passos.ocultarFaixa', (cfg.passos || {}).ocultarFaixa, true);
  igual('sem perder a marca da equipe', (cfg.passos || {}).equipe, 'nao');
  // Recarrega: a faixa continua oculta (veio do banco, não da memória da aba).
  await p.reload();
  await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.saloes), null, { timeout: 20000 });
  await p.waitForTimeout(900);
  verdade('depois de recarregar, a faixa continua oculta', !(await faixa(p)).vis);
}

/* ── 4. Quem é da recepção ─────────────────────────────────────────────── */
secao('4. A recepção não vê a faixa');
{
  await banco.query(`update public.saloes set cfg = cfg - 'passos' where id = $1`, [salaoId]);
  const q = await painel(ana.sessao());
  const papel = await q.evaluate(() => meuPapel());
  igual('a Ana entra como recepção', papel, 'recepcao');
  verdade('e não vê a faixa do passo a passo', !(await faixa(q)).vis);
}

secao('Erros de JavaScript');
igual('nenhum', erros, []);

await banco.end();
await nav.close();
console.log(`\n${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
