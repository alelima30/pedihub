/* ===========================================================================
   PediHub — nenhuma sobra de agendamento no que a lanchonete vê

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/sem-agendamento-tela.test.mjs

   "O Dashboard tem algo de agendamento: faça uma varredura em todo o sistema,
   tire agendamento e coloque pedidos." O PediHub nasceu do AgendaPro, e as
   telas de salão (agenda, serviços, pacotes) ficam escondidas da lanchonete —
   mas sobravam frases de salão nas telas que ela VÊ. Esta suíte faz a
   varredura de verdade, como dono de uma lanchonete com pedidos:
     1. cada aba do painel (e cada parte de Meu negócio);
     2. as janelas: cliente novo e com ficha, cupom, item do cardápio, convite,
        entrega e pagamento, novo pedido, excluir conta, avisos no celular,
        configurar o dashboard;
     3. o link do cliente (capa, cardápio, criar conta, entrar);
     4. as páginas de fora: cadastro, login, convite, nova senha, início e a
        página de venda.
   Em todas, nenhuma frase de salão: agendamento, agenda, horário marcado,
   atendimento, profissional, serviço, salão, "a cliente".
   =========================================================================== */
import fs from 'node:fs';
import { createRequire } from 'node:module';
const exigir = createRequire(import.meta.url);
const { chromium } = exigir(process.env.PLAYWRIGHT || 'playwright');
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const RAIZ = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
import pg from './pg.mjs';
const BASE = process.env.BANCADA || 'http://127.0.0.1:8123';
function aba(){ const g = {}; const j = { PEDIHUB:{ url:BASE, chave:'k', ambiente:'bancada' },
  localStorage:{ getItem:k=>(k in g?g[k]:null), setItem:(k,v)=>{g[k]=String(v)}, removeItem:k=>{delete g[k]} } };
  new Function('window','console','fetch','localStorage', fs.readFileSync(path.join(RAIZ, 'dados.js'),'utf8'))(j, { info(){}, error(){}, log(){} }, fetch, j.localStorage);
  return j.Dados; }
const m = Date.now().toString(36);
const d = aba();
await d.criarConta({ email:`varre-${m}@teste.com`, senha:'minhasenhaboa', nome:'Dono Varre', telefone:'+5511' + (950000000 + (Date.now() % 9000000)) });
const cr = await d.chamar('criar_salao', { p_nome_salao:'Lanchonete Varre ' + m, p_tipo:'restaurante', p_telefone:'(11) 98111-3398', p_documento:null, p_origem:null });
const salao = cr[0].salao_id;
await d.inserir('produtos', { salaoId: salao, nome:'X-Bacon', preco:30, custo:0, estoque:0, ativo:true, vendaOnline:true });
await d.inserir('clientes', { salaoId: salao, nome:'Ana Cliente', telefone:'11977001234', nascimento:'1990-01-01' });
await d.atualizar('saloes', salao, { whatsapp:'(11) 98111-3398', cfg:{ segmento:'lanchonete', dashboard:['pendentes','hoje','fatAno','fatSemana','topServicos','topClientes','sumidas','aniversarios'], pedidos:{ tempo:'40 min', mesas:4 } } });
const xId = (await d.lista('produtos', { salaoId: salao }))[0].id;
for(let i = 0; i < 3; i++){
  const r = await d.chamar('lancar_pedido', { p_salao: salao, p_pedido: { origem:'telefone', nome:'Cliente ' + i,
    telefone:'1197700' + (4000 + i), entrega: i ? 'entrega' : 'retirada', pagamento:'dinheiro',
    endereco: i ? { rua:'Rua A', numero:'1', bairro:'Centro' } : null, itens:[{ produto: xId, quantidade: 2 }] } });
}
const b0 = new pg.Client({ host: process.env.PGHOST || '/tmp', port: Number(process.env.PGPORT || 5444), user: process.env.PGUSER || 'postgres', database: process.env.PGBANCO || 'app' }); await b0.connect();
const ids = (await b0.query(`select id from public.pedidos where salao_id=$1 order by numero`, [salao])).rows.map(r => r.id);
await b0.end();
await d.chamar('mudar_status_pedido', { p_pedido: ids[0], p_status: 'pronto' });
await d.chamar('mudar_status_pedido', { p_pedido: ids[0], p_status: 'entregue' });
const b = new pg.Client({ host: process.env.PGHOST || '/tmp', port: Number(process.env.PGPORT || 5444), user: process.env.PGUSER || 'postgres', database: process.env.PGBANCO || 'app' }); await b.connect();
await b.query(`update public.assinaturas set plano='individual', status='ativa', vence_em=current_date+20 where salao_id=$1`, [salao]);
await b.end();
const nav = await chromium.launch({ executablePath: process.env.CHROMIUM || '/opt/pw-browsers/chromium' });
const p = await (await nav.newContext({ viewport:{ width:1280, height:900 } })).newPage();
const erros = []; p.on('pageerror', e => erros.push(e.message));
await p.addInitScript(([b, s]) => { window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
  if(location.pathname.endsWith('app.html')) localStorage.setItem('pedihub.sessao', JSON.stringify(s)); }, [BASE, d.sessao()]);
await p.goto(BASE + '/app.html');
await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.planos) && bd.planos.length, null, { timeout:20000 });
await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); window.tocarSomDePedido = () => {}; });
const RUIM = /agend|\bagenda\b|hor[aá]rio marcad|marcar hor|marca(r|ção) (de )?hor|atendiment|profission|servi[çc]o|sal[aã]o|escova|manicure|\ba cliente\b|\bda cliente\b|\bas clientes\b|\bdas clientes\b|\bà cliente\b|cabelo|unha/i;
const telas = await p.evaluate(() => minhasTelas().map(t => t[0]));
const achados = {};
async function colher(nome){
  const txt = await p.evaluate(() => { const t = document.getElementById('tela-' + telaAtual); const fora = [...document.querySelectorAll('#fundo .modal, .topo, header')].map(x => x.innerText).join('\n'); return ((t && t.innerText) || '') + '\n' + fora; });
  const linhas = txt.split('\n').map(x => x.trim()).filter(x => x && RUIM.test(x));
  if(linhas.length) achados[nome] = [...new Set(linhas)];
}
for(const t of telas){
  await p.evaluate(k => irPara(k), t);
  await p.waitForTimeout(1800);
  if(t === 'salao'){
    for(const sub of await p.evaluate(() => [...document.querySelectorAll('#subAbasSalao button')].map(b => b.dataset.sub))){
      await p.evaluate(s => trocarAbaSalao(s), sub);
      await p.waitForTimeout(800);
      await colher('salao/' + sub);
    }
  } else await colher(t);
}
async function janela(nome, fn){
  await p.evaluate(fn);
  await p.waitForTimeout(900);
  const txt = await p.evaluate(() => { const m = document.querySelector('#fundo .modal') || document.querySelector('.np-folha, #npFolha');
    return m ? m.innerText : ''; });
  const linhas = txt.split('\n').map(x => x.trim()).filter(x => x && RUIM.test(x));
  if(linhas.length) achados['janela/' + nome] = [...new Set(linhas)];
  await p.evaluate(() => { if(typeof fecharModal === 'function') fecharModal(); });
  await p.waitForTimeout(300);
}
await p.evaluate(() => irPara('clientes'));
await janela('cliente novo', () => abrirCliente());
await janela('cliente com ficha', () => abrirCliente(bd.clientes[0].id));
await janela('cupom novo', () => abrirCupom());
await janela('item novo', () => abrirProduto());
await janela('convite', () => abrirConvite());
await janela('entrega e pagamento', () => abrirConfigPedidos());
await janela('novo pedido', () => abrirNovoPedido());
await janela('excluir conta', () => abrirExcluirConta());
await janela('avisos no celular', () => abrirAvisosCelular());
await janela('ajuda primeiro dia', () => abrirPrimeiroDia && abrirPrimeiroDia());
await janela('config dashboard', () => { irPara('dashboard'); abrirConfigDash(); });
// o link do cliente
const slug = await p.evaluate(() => (acharSalao(salaoAtual) || {}).slug);
const c = await (await nav.newContext({ viewport:{ width:412, height:900 }, isMobile:true, hasTouch:true })).newPage();
c.on('pageerror', e => erros.push('link: ' + e.message));
await c.addInitScript(b => { window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' }; }, BASE);
await c.goto(BASE + '/cardapio.html?salao=' + slug);
await c.waitForTimeout(2500);
async function doLink(nome, fn){
  if(fn) { await c.evaluate(fn).catch(e => erros.push(nome + ': ' + e.message)); await c.waitForTimeout(1200); }
  const txt = await c.evaluate(() => document.body.innerText);
  const linhas = txt.split('\n').map(x => x.trim()).filter(x => x && RUIM.test(x));
  if(linhas.length) achados['link/' + nome] = [...new Set(linhas)];
}
await doLink('capa');
await doLink('cardapio', () => irPara('cardapio'));
await doLink('conta', () => abrirConta('criar'));
await doLink('entrar', () => abrirConta('entrar'));
for(const pag of ['criar.html', 'entrar.html', 'convite.html', 'nova-senha.html', 'index.html', 'conheca.html']){
  const q = await (await nav.newContext({ viewport:{ width:412, height:900 } })).newPage();
  await q.addInitScript(b => { window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' }; }, BASE);
  await q.goto(BASE + '/' + pag); await q.waitForTimeout(1200);
  const txt = await q.evaluate(() => document.body.innerText);
  const linhas = txt.split('\n').map(x => x.trim()).filter(x => x && RUIM.test(x));
  if(linhas.length) achados['pagina/' + pag] = [...new Set(linhas)];
}
let passou = 0, falhou = 0;
const areas = ['telas', 'janelas', 'link', 'paginas'];
const prefixo = { telas: k => !k.includes('/') || k.startsWith('salao/'), janelas: k => k.startsWith('janela/'),
  link: k => k.startsWith('link/'), paginas: k => k.startsWith('pagina/') };
const nomes = { telas: 'as abas do painel', janelas: 'as janelas', link: 'o link do cliente', paginas: 'as páginas de fora' };
for(const a of areas){
  const ruins = Object.entries(achados).filter(([k]) => prefixo[a](k));
  if(!ruins.length){ console.log('  ✓ ' + nomes[a] + ': nenhuma frase de salão'); passou++; }
  else { console.log('  ✗ ' + nomes[a] + ': sobrou frase de salão');
         for(const [k, v] of ruins) v.forEach(x => console.log('      ' + k + ': ' + x.slice(0, 160))); falhou++; }
}
console.log(`  ${telas.length} abas varridas: ${telas.join(', ')}`);
if(erros.length){ console.log('  ✗ erro de JavaScript: ' + erros.join(' | ')); falhou++; } else { console.log('  ✓ nenhum erro de JavaScript'); passou++; }
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
