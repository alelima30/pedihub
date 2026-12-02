/* ===========================================================================
   PediHub — a sessão que termina no meio do expediente

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/sessao-terminou-tela.test.mjs

   O dono abriu o painel e leu: "Não consegui montar o painel · permission
   denied for function painel_hoje". A sessão tinha acabado, o painel seguiu
   aberto, e cada pedido ao banco saía como de um visitante sem login. Os
   pedidos novos paravam de chegar, calados.

   Três causas, três partes:
     1. SAIR NUM APARELHO DERRUBAVA OS OUTROS. O `/logout` do Supabase, sem
        alcance, encerra todas as sessões da conta. Agora o Sair encerra só
        a deste aparelho: o computador do balcão continua.
        (E o defeito, reproduzido: um logout "global" derruba, sim.)
     2. DUAS ABAS, UMA SESSÃO. A segunda aba renovava com o refresh velho
        da memória, que a primeira já tinha trocado, e as duas caíam.
        Agora ela usa o par que a outra guardou.
     3. QUANDO ACABA DE VERDADE, A TELA DIZ: "Sua sessão terminou", com o
        botão para entrar de novo, por cima do painel. Na outra aba também,
        e lá com o motivo certo.
   =========================================================================== */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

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
const EMAIL = `sessao-${m}@teste.com`, SENHA = 'minhasenhaboa';
const balcao = aba();      // o computador do balcão: a sessão que vai para o navegador
await balcao.criarConta({ email:EMAIL, senha:SENHA, nome:'Dono do Lanche',
  telefone:'+5511' + (934000000 + (Date.now() % 900000)) });
const cr = await balcao.chamar('criar_salao', { p_nome_salao:'Lanche Sessão ' + m, p_tipo:'restaurante',
  p_telefone:'(11) 98111-3396', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id;

// Mata, na bancada, o token de acesso que vai no cabeçalho (o que em produção leva uma hora).
const expirar = token => fetch(BASE + '/_expirar', { method:'POST', headers:{ Authorization:'Bearer ' + token } });

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [];
const ctx = await nav.newContext({ viewport:{ width:390, height:780 } });
await ctx.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(!localStorage.getItem('pedihub.sessao')) localStorage.setItem('pedihub.sessao', JSON.stringify(s));
}, [BASE, balcao.sessao()]);
const abrirPainel = async (pagina) => {
  pagina.on('pageerror', e => erros.push(e.message));
  pagina.on('dialog', x => x.accept());
  await pagina.goto(BASE + '/app.html');
  await pagina.waitForFunction(() => typeof irPara === "function" && typeof bd !== "undefined" && bd && bd.saloes && bd.saloes.length,
    null, { timeout: 20000 });
  await pagina.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); });
};
// Uma chamada ao banco de dentro da página, como as telas fazem.
const chamar = pagina => pagina.evaluate(() => Dados.chamar('painel_hoje', { p_salao: salaoAtual })
  .then(() => 'ok', e => 'erro: ' + e.message));
const aviso = pagina => pagina.evaluate(() => {
  const d = document.getElementById('sessaoFim');
  if(!d) return null;
  const r = d.getBoundingClientRect();
  return { texto: d.innerText.replace(/\s+/g, ' ').trim(),
           entrar: (d.querySelector('a.btn') || {}).getAttribute ? d.querySelector('a.btn').getAttribute('href') : null,
           cobre: r.width >= innerWidth - 1 && r.height >= innerHeight - 1,
           foco: document.activeElement && document.activeElement.id };
});

const a1 = await ctx.newPage();
await abrirPainel(a1);

/* ══════════════════════════════════════════════════════════════════════════ */
secao('1. Sair no celular não derruba o computador do balcão');
const celular = aba();
await celular.entrar({ email:EMAIL, senha:SENHA });
igual('o celular entrou com a mesma conta', !!(celular.sessaoAtual() && celular.sessaoAtual().token), true);
await celular.sair();
igual('e saiu', celular.sessaoAtual(), null);

await expirar(await a1.evaluate(() => Dados.sessaoAtual().token));
igual('uma hora depois, o token do balcão vence e o painel renova sozinho', await chamar(a1), 'ok');
igual('sem aviso nenhum na tela', await aviso(a1), null);

/* ══════════════════════════════════════════════════════════════════════════ */
secao('2. Duas abas do painel no mesmo computador');
// A segunda aba não recebe o aviso do navegador de que a primeira renovou:
// é o pior caso, e o que sobra é ela conferir o guardado antes de renovar.
const a2 = await ctx.newPage();
await a2.addInitScript(() => {
  const orig = window.addEventListener;
  window.addEventListener = function(tipo, f, o){ if(tipo === 'storage') return; return orig.call(this, tipo, f, o); };
});
await abrirPainel(a2);
const tokenComum = await a1.evaluate(() => Dados.sessaoAtual().token);
igual('as duas abas usam a mesma sessão', await a2.evaluate(() => Dados.sessaoAtual().token), tokenComum);
await expirar(tokenComum);
igual('o token vence; a primeira aba renova', await chamar(a1), 'ok');
const novo = await a1.evaluate(() => Dados.sessaoAtual().refresh);
igual('a segunda aba, que tinha o refresh velho na memória, continua funcionando', await chamar(a2), 'ok');
igual('usando o par que a primeira guardou', await a2.evaluate(() => Dados.sessaoAtual().refresh), novo);
igual('e a primeira também segue', await chamar(a1), 'ok');
igual('nenhuma das duas mostrou aviso', [await aviso(a1), await aviso(a2)], [null, null]);
await a2.close();

/* ══════════════════════════════════════════════════════════════════════════ */
secao('3. Quando a sessão acaba de verdade, a tela diz');
// O defeito de antes, reproduzido de propósito: um Sair "global" (o padrão
// do Supabase) noutro aparelho encerra a sessão do balcão também.
const outro = aba();
await outro.entrar({ email:EMAIL, senha:SENHA });
const r = await fetch(BASE + '/auth/v1/logout', { method:'POST',
  headers:{ apikey:'k', Authorization:'Bearer ' + outro.sessaoAtual().token, 'Content-Type':'application/json' }, body:'{}' });
verdade('outro aparelho sai de TODOS os aparelhos (o padrão do Supabase)', r.status < 300, 'status ' + r.status);

const b2 = await ctx.newPage();
await abrirPainel(b2);       // a outra aba, para ver o aviso chegar lá também
await expirar(await a1.evaluate(() => Dados.sessaoAtual().token));
verdade('o token do balcão vence e a renovação é recusada', /^erro/.test(await chamar(a1)));
await a1.waitForTimeout(300);
const av = await aviso(a1);
console.log('      ' + JSON.stringify(av));
verdade('o painel mostra "Sua sessão terminou", por cima de tudo',
  !!av && /Sua sessão terminou/.test(av.texto) && av.cobre, JSON.stringify(av));
verdade('diz que os dados continuam guardados', !!av && /continuam guardados/.test(av.texto));
verdade('e não mostra a frase técnica do banco', !!av && !/permission denied/i.test(av.texto));
igual('com o botão para entrar de novo, já com o foco', av && [av.entrar, av.foco], ['entrar.html', 'sessaoFimEntrar']);
if(process.env.SAIDA) await a1.screenshot({ path: process.env.SAIDA + '/sessao-terminou.png' });

await b2.waitForFunction(() => !!document.getElementById('sessaoFim'), null, { timeout: 5000 }).catch(() => {});
const avB = await aviso(b2);
verdade('a outra aba também avisa', !!avB && /Sua sessão terminou/.test(avB.texto), JSON.stringify(avB));
verdade('sem dizer "você saiu em outra aba", porque ninguém saiu', !!avB && !/outra aba/.test(avB.texto),
  avB && avB.texto);

secao('4. Sair de propósito não é "a sessão terminou"');
const c1 = await nav.newContext({ viewport:{ width:390, height:780 } });
const entrouDeNovo = aba();
await entrouDeNovo.entrar({ email:EMAIL, senha:SENHA });
await c1.addInitScript(([b, s]) => {
  window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(!localStorage.getItem('pedihub.sessao') && !sessionStorage.getItem('ja')){
    sessionStorage.setItem('ja', '1'); localStorage.setItem('pedihub.sessao', JSON.stringify(s));
  }
}, [BASE, entrouDeNovo.sessao()]);
const s1 = await c1.newPage(), s2 = await c1.newPage();
await abrirPainel(s1); await abrirPainel(s2);
await s1.evaluate(() => Dados.sair());
await s2.waitForFunction(() => !!document.getElementById('sessaoFim'), null, { timeout: 5000 }).catch(() => {});
const avS1 = await aviso(s1), avS2 = await aviso(s2);
igual('a aba onde tocou em Sair não mostra aviso', avS1, null);
verdade('a outra aba avisa que saiu em outra aba', !!avS2 && /saiu do painel em outra aba/.test(avS2.texto),
  JSON.stringify(avS2));
await c1.close();

igual('nenhum erro de JavaScript', erros, []);
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
