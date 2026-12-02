/* ===========================================================================
   PediHub — cancelar pedido com regra, na tela (93)

     bash tests/bancada/subir.sh          (deixe rodando noutro terminal)
     node tests/cancelamento-tela.test.mjs

   "Normalmente os estabelecimentos não têm o botão cancelar? A lanchonete
   perde com isso?" e depois "pode fazer, com senha do gerente". O dono e uma
   atendente do caixa, cada um no seu aparelho:
     1. pedido JÁ ACEITO e nenhuma senha criada: a atendente não cancela, e a
        janela diz para chamar o dono;
     2. o dono cria a senha do gerente em Equipe (1234 é recusada);
     3. pedido NÃO aceito: a atendente cancela só com o motivo (obrigatório);
     4. pedido aceito: a janela pede a senha; errada, avisa quantas faltam;
        certa, cancela, e o cartão diz quem cancelou e com a senha de quem;
     5. o Esc fecha a janela e o botão Cancelar continua funcionando;
     6. o dono cancela pedido aceito sem senha;
     7. o relatório dos cancelamentos.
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
const limpo = t => String(t || '').replace(/[\s ]+/g, ' ').trim();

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
await dono.criarConta({ email:`canc-dono-${m}@teste.com`, senha:'minhasenhaboa', nome:'Paiva Dono',
  telefone:'+5511' + (930000000 + (Date.now() % 9000000)) });
const cr = await dono.chamar('criar_salao', { p_nome_salao: 'Lanche Cancela ' + m, p_tipo: 'restaurante',
  p_telefone:'(11) 98111-3393', p_documento:null, p_origem:null });
const salaoId = cr[0].salao_id, SLUG = cr[0].slug;
await dono.inserir('produtos', { salaoId, nome:'X-Burger', preco:30, custo:0, estoque:0, ativo:true, vendaOnline:true, categoria:'Lanches' });
await dono.atualizar('saloes', salaoId, { whatsapp:'(11) 98111-3393', cfg:{ pedidos:{ tempo:'30 min' } } });
const burger = (await dono.lista('produtos', { salaoId }))[0].id;

// A atendente do caixa: conta própria, ligada ao restaurante como "Caixa e balcão".
const ana = aba();
await ana.criarConta({ email:`canc-ana-${m}@teste.com`, senha:'minhasenhaboa', nome:'Ana do Caixa',
  telefone:'+5511' + (931000000 + (Date.now() % 9000000)) });
const banco = new pg.Client({ host: process.env.PGHOST || '/tmp', port: Number(process.env.PGPORT || 5444),
  user: process.env.PGUSER || 'postgres', database: process.env.PGBANCO || 'app' });
await banco.connect();
await banco.query(`insert into public.vinculos (perfil_id, salao_id, papel, status) values ($1, $2, 'recepcao', 'ativo')`,
  [ana.sessao().usuarioId, salaoId]);

const cliente = aba();
const pedir = async nome => {
  const r = await cliente.chamar('fazer_pedido', { p_slug: SLUG, p_pedido: {
    nome, telefone: '1197' + String((Date.now() + nome.length * 7) % 10000000).padStart(7, '0'),
    entrega: 'retirada', pagamento: 'dinheiro', itens: [{ produto: burger, quantidade: 1 }] } });
  const x = Array.isArray(r) ? r[0] : r;
  return (await banco.query('select id from public.pedidos where salao_id = $1 and numero = $2', [salaoId, x.numero])).rows[0].id;
};
const statusDe = async id => (await banco.query('select status from public.pedidos where id = $1', [id])).rows[0].status;

const nav = await chromium.launch({ executablePath: CHROMIUM });
const erros = [], dialogos = [];
async function painel(sessao){
  const ctx = await nav.newContext({ viewport:{ width:412, height:900 }, isMobile:true, hasTouch:true });
  await ctx.addInitScript(([b, s]) => {
    window.PEDIHUB = { url:b, chave:'k', ambiente:'bancada' };
    if(location.pathname.endsWith('app.html')) localStorage.setItem('pedihub.sessao', JSON.stringify(s));
  }, [BASE, sessao]);
  const p = await ctx.newPage();
  p.on('pageerror', e => erros.push(e.message));
  p.on('dialog', d => { dialogos.push(d.message()); d.accept(); });
  await p.goto(BASE + '/app.html');
  await p.waitForFunction(() => typeof irPara === 'function' && bd && Array.isArray(bd.saloes) && Array.isArray(bd.vinculos),
    null, { timeout: 20000 });
  await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); irPara('pedidos'); });
  await p.waitForTimeout(800);
  return p;
}
const cartao = (p, id) => p.locator(`.pedido-cartao[data-pedido="${id}"]`);
async function abrirCancelar(p, id){
  await p.evaluate(() => carregarPedidos());
  await cartao(p, id).waitFor({ timeout: 10000 });
  await cartao(p, id).locator('.card-acoes button', { hasText: 'Cancelar' }).click();
  await p.waitForSelector('#fundo.on .cn-motivos', { timeout: 5000 });
}
const janela = p => p.evaluate(() => ({
  titulo: document.getElementById('modalTitulo').textContent,
  senha: !!document.getElementById('cnSenha'),
  semSenha: limpar(document.querySelector('.cn-sem-senha')),
  erro: limpar(document.querySelector('.cn-erro')),
  botoes: [...document.querySelectorAll('#modalPe button')].map(b => b.textContent.trim()),
}));
const motivo = (p, m) => p.locator('.cn-motivo', { hasText: m }).click();
const confirmar = p => p.locator('#modalPe button', { hasText: 'Cancelar o pedido' }).click();

const pDono = await painel(dono.sessao());
const pAna = await painel(ana.sessao());
await pAna.evaluate(() => { window.limpar = e => e ? e.textContent.replace(/\s+/g, ' ').trim() : null; });
await pDono.evaluate(() => { window.limpar = e => e ? e.textContent.replace(/\s+/g, ' ').trim() : null; });

secao('1. Pedido aceito e nenhuma senha criada');
const p1 = await pedir('Bruno');
await dono.chamar('mudar_status_pedido', { p_pedido: p1, p_status: 'em_preparo' });
await abrirCancelar(pAna, p1);
const j1 = await janela(pAna);
verdade('a janela diz para chamar o dono, e não tem o botão de cancelar',
  /chame o dono ou quem administra/.test(j1.semSenha || '') && !j1.botoes.includes('Cancelar o pedido'), JSON.stringify(j1));
await pAna.locator('#modalPe button', { hasText: 'Voltar' }).click();
igual('o pedido continua na cozinha', await statusDe(p1), 'em_preparo');

secao('2. O dono cria a senha do gerente em Equipe');
await pDono.evaluate(() => irPara('equipe'));
await pDono.waitForSelector('#cartaoSenhaGerente #sgSenha', { timeout: 10000 });
verdade('o cartão explica para que serve',
  /só é cancelado por/.test(await pDono.textContent('#cartaoSenhaGerente')));
await pDono.fill('#sgSenha', '1234');
await pDono.locator('#cartaoSenhaGerente button', { hasText: 'Criar a senha' }).click();
await pDono.waitForTimeout(600);
verdade('1234 é recusada (óbvia demais)', dialogos.some(d => /menos óbvia/.test(d)), JSON.stringify(dialogos));
await pDono.fill('#sgSenha', '4826');
await pDono.locator('#cartaoSenhaGerente button', { hasText: 'Criar a senha' }).click();
await pDono.waitForFunction(() => /Você já tem a sua senha/.test(document.getElementById('cartaoSenhaGerente').textContent),
  null, { timeout: 5000 }).catch(() => {});
verdade('e 4826 fica guardada', /Você já tem a sua senha/.test(await pDono.textContent('#cartaoSenhaGerente')));
const pAnaEquipe = await pAna.evaluate(() => getComputedStyle(document.getElementById('cartaoSenhaGerente')).display);
igual('a atendente não vê o cartão da senha', pAnaEquipe, 'none');

secao('3. Pedido ainda não aceito: a atendente cancela com o motivo');
const p2 = await pedir('Carla');
await abrirCancelar(pAna, p2);
igual('sem campo de senha', (await janela(pAna)).senha, false);
const antes = dialogos.length;
await confirmar(pAna);
await pAna.waitForTimeout(300);
verdade('sem motivo escolhido, pede o motivo', dialogos.slice(antes).some(d => /Escolha o motivo/.test(d)));
await motivo(pAna, 'Cliente desistiu');
await confirmar(pAna);
await pAna.waitForTimeout(1500);
igual('cancelado', await statusDe(p2), 'cancelado');
igual('o cartão diz quem cancelou e o motivo',
  limpo(await cartao(pAna, p2).locator('.pedido-obs').last().textContent()),
  'Cancelado por Ana do Caixa. Motivo: Cliente desistiu');

secao('4. Pedido aceito: a senha do gerente');
await abrirCancelar(pAna, p1);
igual('agora a janela pede a senha', (await janela(pAna)).senha, true);
await motivo(pAna, 'Acabou um item');
await pAna.fill('#cnDetalhe', 'pão');
await pAna.fill('#cnSenha', '9999');
await confirmar(pAna);
await pAna.waitForSelector('#fundo.on .cn-erro', { timeout: 8000 });
const j4 = await janela(pAna);
igual('senha errada: a janela volta, com o aviso de quantas faltam',
  j4.erro, 'Senha do gerente errada. Mais 4 erros e ela trava por 15 minutos.');
igual('e guarda o motivo escolhido',
  [await pAna.evaluate(() => (document.querySelector('.cn-motivo.on') || {}).textContent), await pAna.inputValue('#cnDetalhe')],
  ['Acabou um item', 'pão']);
igual('o pedido continua na cozinha', await statusDe(p1), 'em_preparo');
await pAna.fill('#cnSenha', '4826');
await confirmar(pAna);
await pAna.waitForTimeout(1500);
igual('senha certa: cancelado', await statusDe(p1), 'cancelado');
igual('o cartão diz quem cancelou, com a senha de quem, e em que etapa',
  limpo(await cartao(pAna, p1).locator('.pedido-obs').last().textContent()),
  'Cancelado por Ana do Caixa com a senha de Paiva Dono (na cozinha). Motivo: Acabou um item: pão');
if(process.env.SAIDA){
  const p9 = await pedir('Foto');
  await dono.chamar('mudar_status_pedido', { p_pedido: p9, p_status: 'em_preparo' });
  await abrirCancelar(pAna, p9);
  await motivo(pAna, 'Trote');
  await pAna.screenshot({ path: process.env.SAIDA + '/cancelar-janela.png' });
  await pAna.locator('#modalPe button', { hasText: 'Voltar' }).click();
}

secao('5. O Esc fecha a janela, e o botão continua funcionando');
const p3 = await pedir('Davi');
await abrirCancelar(pAna, p3);
await pAna.keyboard.press('Escape');
await pAna.waitForTimeout(300);
igual('a janela fechou', await pAna.evaluate(() => document.getElementById('fundo').classList.contains('on')), false);
await abrirCancelar(pAna, p3);
verdade('e abre de novo no mesmo pedido', (await janela(pAna)).titulo.startsWith('Cancelar o pedido'));
await pAna.locator('#modalPe button', { hasText: 'Voltar' }).click();

secao('6. O dono cancela pedido aceito sem senha');
await pDono.evaluate(() => { irPara('pedidos'); });
const p4 = await pedir('Eva');
await dono.chamar('mudar_status_pedido', { p_pedido: p4, p_status: 'em_preparo' });
await abrirCancelar(pDono, p4);
igual('a janela do dono não pede senha', (await janela(pDono)).senha, false);
await motivo(pDono, 'Outro');
await confirmar(pDono);
await pDono.waitForTimeout(300);
verdade('"Outro" pede o motivo escrito', dialogos.some(d => /Escreva o motivo/.test(d)));
await pDono.fill('#cnDetalhe', 'Cliente pediu para trocar o pedido');
await confirmar(pDono);
await pDono.waitForTimeout(1500);
igual('cancelado', await statusDe(p4), 'cancelado');
igual('com o motivo escrito', (await banco.query('select motivo from public.pedidos where id = $1', [p4])).rows[0].motivo,
  'Cliente pediu para trocar o pedido');

secao('7. O relatório dos cancelamentos');
await pDono.evaluate(() => irPara('relatorios'));
await pDono.waitForSelector('#relCancelamentos', { timeout: 15000 });
const rel = await pDono.evaluate(() => {
  const h = document.getElementById('relCancelamentos');
  const t = e => e.textContent.replace(/[\s ]+/g, ' ').trim();
  const kpis = h.nextElementSibling;
  return {
    kpis: [...kpis.querySelectorAll('.kpi')].map(k => t(k.querySelector('.v')) + ' ' + t(k.querySelector('.r'))),
    pessoas: [...document.querySelectorAll('.rel-canc-pessoa tbody tr')].map(tr => [...tr.cells].map(t)),
    lista: [...document.querySelectorAll('.canc-lista li')].map(t),
  };
});
igual('os números: 3 cancelados, R$ 90, 2 depois de aceitos', rel.kpis,
  ['3 pedidos cancelados', 'R$ 90,00 deixaram de entrar', '2 depois de aceitos (R$ 60,00)', '0 pelo cliente, no link']);
igual('quem cancelou: a atendente 2 (1 depois do aceite), o dono 1', rel.pessoas,
  [['Ana do Caixa', '2', '1', 'R$ 60,00'], ['Paiva Dono', '1', '1', 'R$ 30,00']]);
verdade('e a lista diz a senha de quem', rel.lista.some(l => /Acabou um item: pão · Ana do Caixa com a senha de Paiva Dono/.test(l)),
  JSON.stringify(rel.lista));
if(process.env.SAIDA){
  await pDono.evaluate(() => document.getElementById('relCancelamentos').scrollIntoView({ block: 'start' }));
  await pDono.screenshot({ path: process.env.SAIDA + '/cancelar-relatorio.png' });
}

igual('nenhum erro de JavaScript', erros, []);
await banco.end();
await nav.close();
console.log(`\n${falhou ? '✗' : '✓'} ${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
