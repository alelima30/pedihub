/* ===========================================================================
   Os recados do WhatsApp (Clientes, Aniversariantes, Meu negócio)

   Relato do dono, com print: tocar no WhatsApp de um cliente abria "Qual
   recado?" com os textos da agenda de salão: "sobre seu horário", "Confirmar
   o horário", "Seu horário de está confirmado" (com um buraco no meio), "o
   horário de não está mais disponível". E a ajuda mandava escrever os textos
   em Meu negócio, onde o campo estava escondido junto das regras da agenda.

   Agora são recados de lanchonete (falar, promoção, chamar de volta,
   parabéns), com o link do cardápio, e o editor aparece em Meu negócio.

   Na demonstração (sem banco). Precisa do servidor estático:
       python3 -m http.server 8099 --directory .
       PLAYWRIGHT=.../node_modules/playwright node tests/recados-tela.test.mjs
   =========================================================================== */
import { createRequire } from 'node:module';
const exigir = createRequire(import.meta.url);
const { chromium } = exigir(process.env.PLAYWRIGHT || 'playwright');
const BASE = process.env.BASE || 'http://127.0.0.1:8099/';

let ok = 0, falhas = 0;
const diz = (bom, msg, extra) => {
  if(bom){ ok++; console.log('  ✓ ' + msg); }
  else { falhas++; console.log('  ✗ ' + msg + (extra ? '\n      ' + extra : '')); }
};
const igual = (msg, a, b) => diz(JSON.stringify(a) === JSON.stringify(b), msg,
  'veio ' + JSON.stringify(a) + '\n      esperado ' + JSON.stringify(b));

const nav = await chromium.launch({ executablePath: process.env.CHROMIUM || '/opt/pw-browsers/chromium' });
const ctx = await nav.newContext({ viewport:{ width:390, height:844 }, isMobile:true, hasTouch:true });
const p = await ctx.newPage();
const erros = [];
p.on('pageerror', e => erros.push(e.message));
p.on('dialog', d => d.accept());
await p.goto(BASE + 'app.html?demo=1');
await p.waitForTimeout(1200);

/* O WhatsApp não abre de verdade: guarda o endereço. Uma ficha de teste com
   telefone, para não depender das da demonstração. */
const casa = await p.evaluate(() => {
  if(typeof pdFechar === 'function') try{ pdFechar(true); }catch(e){}
  window.__abertos = [];
  window.open = u => { window.__abertos.push(String(u)); return null; };
  const base = clientesDo()[0];
  bd.clientes.push(Object.assign({}, base, { id:'rc-david', nome:'David Paiva', telefone:'11987654321', nascimento:null }));
  const sl = acharSalao(salaoAtual);
  sl.cfg = Object.assign({}, sl.cfg, { mensagens: {} });
  irPara('clientes');
  return { nome: sl.nome, slug: sl.slug };
});

const abrirRecados = async () => {
  await p.evaluate(() => { document.getElementById('buscaCliente').value = 'David'; pintarClientes(); });
  await p.locator('#clTabela tbody tr:has-text("David") .btn-zap').click();
  await p.waitForSelector('.opcao-recado');
  return p.evaluate(() => ({
    titulo: (document.getElementById('modalTitulo') || document.querySelector('.modal h2, .modal h3') || {}).textContent,
    opcoes: [...document.querySelectorAll('.opcao-recado')].map(b => ({
      t: b.querySelector('b').textContent.trim(), txt: b.querySelector('span').textContent.trim() })),
  }));
};

console.log('\nEm Clientes, o WhatsApp de um cliente');
let r = await abrirRecados();
igual('quatro recados de lanchonete', r.opcoes.map(o => o.t),
  ['Falar com o cliente', 'Avisar da promoção', 'Chamar de volta', 'Dar os parabéns']);
const todos = r.opcoes.map(o => o.txt).join(' | ');
diz(!/hor[aá]rio|agenda|atendimento|marca/i.test(todos), 'nenhum fala de horário, agenda ou atendimento', todos);
diz(!/\s(de|do|no)\s+[.!?,]|\$\{|\s{2}/.test(todos), 'nenhum buraco no texto ("de está", chave crua, espaço duplo)', todos);
diz(r.opcoes.every(o => /^Oi David\b/.test(o.txt) && !/Paiva\b/.test(o.txt.split(/[.!]/)[0])),
  'todos começam pelo primeiro nome ("Oi David"), sem o sobrenome', todos);
diz(r.opcoes.every(o => o.txt.includes(casa.nome)), 'todos dizem o nome da casa', casa.nome);
const comLink = r.opcoes.filter(o => o.txt.includes('cardapio.html?salao=' + casa.slug)).map(o => o.t);
igual('a promoção e o chamar de volta levam o link do cardápio', comLink, ['Avisar da promoção', 'Chamar de volta']);
diz(/Meu negócio/.test(await p.locator('#modalCorpo').textContent()), 'a ajuda diz que os textos se escrevem em Meu negócio');

await p.locator('.opcao-recado:has-text("Chamar de volta")').click();
await p.waitForTimeout(200);
let abertos = await p.evaluate(() => window.__abertos.splice(0));
const texto = abertos[0] ? decodeURIComponent(abertos[0].split('?text=')[1] || '') : '';
diz(abertos.length === 1 && abertos[0].startsWith('https://wa.me/5511987654321?text='), 'abre o WhatsApp do cliente', abertos[0]);
diz(/Faz tempo que você não pede/.test(texto) && texto.includes('cardapio.html?salao=' + casa.slug),
  'com o recado escolhido e o link do cardápio', texto);

console.log('\nEm Meu negócio, onde os textos se escrevem');
await p.evaluate(() => irPara('salao'));
await p.waitForTimeout(300);
const ed = await p.evaluate(() => {
  const el = document.getElementById('listaRecados');
  let visivel = !!el;
  for(let n = el; n; n = n.parentElement){
    const cs = getComputedStyle(n);
    if(n.hidden || cs.display === 'none'){ visivel = false; break; }
  }
  return {
    visivel,
    campos: el ? [...el.querySelectorAll('.campo')].map(c => c.querySelector('label').textContent.trim()) : [],
    params: el ? [...new Set([...el.querySelectorAll('.fita-param')].map(b => b.textContent.trim()))] : [],
    titulo: (document.getElementById('secaoRecados') || {}).textContent || '',
    sub: el ? el.previousElementSibling.textContent.replace(/\s+/g, ' ') : '',
  };
});
diz(ed.visivel, 'o editor dos recados aparece (antes ficava escondido com as regras da agenda)');
igual('um campo por recado', ed.campos, ['Falar com o cliente', 'Avisar da promoção', 'Chamar de volta', 'Dar os parabéns']);
igual('os botões de parâmetro: cliente, empresa e link (e voltar ao padrão)', ed.params, ['cliente', 'empresa', 'link', 'voltar ao padrão']);
diz(!/hor[aá]rio|agenda/i.test(ed.titulo + ed.sub), 'o texto da seção não fala de horário', ed.sub);

// O dono escreve o dele, com o botão de parâmetro no lugar do cursor.
await p.locator('#msg-promocao').scrollIntoViewIfNeeded();
await p.locator('#msg-promocao').fill('E aí ');
await p.evaluate(() => { const c = document.getElementById('msg-promocao'); c.selectionStart = c.selectionEnd = c.value.length; });
await p.locator('#msg-promocao ~ .fitas .fita-param:text-is("cliente")').click();
await p.locator('#msg-promocao').press('End');
await p.locator('#msg-promocao').type(', hoje o X-Burger sai por R$ 19,90! Pede aqui: ');
await p.locator('#msg-promocao ~ .fitas .fita-param:text-is("link")').click();
// E um texto antigo, de salão, com ${horario}: o horário sai limpo.
await p.locator('#msg-contato').fill('Oi ${cliente}! Aqui é do ${empresa}, sobre seu horário de ${horario}.');
await p.locator('button:has-text("Salvar dados")').click();
await p.waitForTimeout(400);
const guardado = await p.evaluate(() => ((acharSalao(salaoAtual) || {}).cfg || {}).mensagens || {});
igual('o Salvar dados grava o recado escrito', guardado.promocao,
  'E aí ${cliente}, hoje o X-Burger sai por R$ 19,90! Pede aqui: ${link}');
diz(!('saudade' in guardado), 'e não grava os que ficaram em branco (usam o texto de exemplo)', JSON.stringify(guardado));

await p.evaluate(() => irPara('clientes'));
r = await abrirRecados();
const promo = (r.opcoes.find(o => o.t === 'Avisar da promoção') || {}).txt || '';
diz(/^E aí David, hoje o X-Burger sai por R\$ 19,90! Pede aqui: \S*cardapio\.html\?salao=/.test(promo),
  'a prévia usa o texto do dono, com o nome e o link no lugar', promo);
const contato = (r.opcoes.find(o => o.t === 'Falar com o cliente') || {}).txt || '';
igual('o texto antigo com horário não deixa buraco', contato, 'Oi David! Aqui é do ' + casa.nome + ', sobre seu horário.');
await p.evaluate(() => fecharModal());

console.log('\nEm Aniversariantes');
await p.evaluate(() => { darParabens('rc-david'); });
await p.waitForTimeout(200);
abertos = await p.evaluate(() => window.__abertos.splice(0));
const parabens = abertos[0] ? decodeURIComponent(abertos[0].split('?text=')[1] || '') : '';
diz(/^Oi David, hoje é um dia especial! Nós do .+ queremos te desejar um feliz aniversário\.$/.test(parabens),
  'o "Dar os parabéns" manda o recado de aniversário direto', parabens);

const larg = await p.evaluate(() => ({ pagina: document.documentElement.scrollWidth, tela: innerWidth }));
diz(larg.pagina <= larg.tela, 'nada passa da largura do celular', JSON.stringify(larg));
diz(!erros.length, 'nenhum erro na página', erros.join(' | '));

await nav.close();
console.log(`\n${falhas ? '✗' : '✓'} ${ok} passaram, ${falhas} falharam`);
process.exit(falhas ? 1 : 0);
