/* ===========================================================================
   PediHub — o passo a passo do restaurante

     python3 -m http.server 8099 --directory .     (noutro terminal)
     PLAYWRIGHT=/caminho/node_modules/playwright node tests/passo-a-passo-tela.test.mjs

   "Vê se o passo a passo do PediHub está com tudo." O assistente do primeiro
   dia era do salão e não abria para restaurante; sobrava o cartão de quatro
   passos da tela de Pedidos. Agora há o passo a passo inteiro, numa janela.

   O que esta suíte guarda:
     1. a faixa do alto conta os passos que faltam para receber pedido, só
        para quem administra, e "Ocultar" fica gravado no restaurante;
     2. a janela tem TODOS os recursos: o básico, o aparelho, a equipe e o
        que é para vender mais (Pix online, mesas, entregadores, cupons…);
     3. o ✓ é automático, pelo que está gravado: tirar o cardápio do link
        desmarca, pôr a chave Pix marca;
     4. a marca à mão do restaurante vai para cfg.passos, e a do aparelho
        fica no aparelho (localStorage), sem passar para o restaurante;
     5. cada botão leva à tela certa e fecha a janela;
     6. Meu negócio → Dados tem o botão, e o assistente do salão não aparece;
     7. a tela original de Pedidos continua sem nada disto dentro dela.
   =========================================================================== */
import { createRequire } from 'node:module';

const exigir = createRequire(import.meta.url);
const { chromium } = exigir(process.env.PLAYWRIGHT || 'playwright');
const CHROMIUM = process.env.CHROMIUM || '/opt/pw-browsers/chromium';
const BASE = process.env.BASE || 'http://127.0.0.1:8099/';

let passou = 0, falhou = 0;
const ok  = m => { console.log('  ✓ ' + m); passou++; };
const nao = (m, d) => { console.log('  ✗ ' + m + (d ? '\n      ' + d : '')); falhou++; };
const verdade = (m, c, d) => c ? ok(m) : nao(m, d);
const igual = (m, a, b) => JSON.stringify(a) === JSON.stringify(b) ? ok(m)
  : nao(m, `esperava ${JSON.stringify(b)}, veio ${JSON.stringify(a)}`);
const secao = t => console.log('\n' + t);

const nav = await chromium.launch({ executablePath: CHROMIUM });
const ctx = await nav.newContext({ viewport:{ width:1300, height:900 } });
const pg = await ctx.newPage();
const erros = [];
pg.on('pageerror', e => erros.push(e.message));
await pg.goto(BASE + 'app.html?demo=1');
await pg.waitForTimeout(2600);

const faixa = () => pg.evaluate(() => {
  pintarFaixaPrimeiroDia();
  const f = document.getElementById('faixaPrimeiroDia');
  return { vis: f.style.display !== 'none' && !!f.textContent.trim(), txt: f.textContent.replace(/\s+/g, ' ').trim() };
});
const situacao = () => pg.evaluate(() => Object.fromEntries(
  [...document.querySelectorAll('#ppCorpo .pp-item')].map(li =>
    [li.dataset.passo, ['feito', 'nao', 'falta'].find(c => li.classList.contains(c))])));
const abrir = async () => { await pg.evaluate(() => abrirPassoAPasso()); await pg.waitForTimeout(250); };

/* ── 1. A faixa ───────────────────────────────────────────────────────── */
secao('1. A faixa do alto');
{
  const f = await faixa();
  verdade('aparece para quem administra, com a conta dos passos', f.vis && /\d de 7 passos prontos/.test(f.txt), f.txt);
  verdade('tem o botão "Ver o passo a passo"', /Ver o passo a passo/.test(f.txt));
  const papel = await pg.evaluate(() => {
    const antes = window.meuPapel;
    window.meuPapel = () => 'profissional';
    pintarFaixaPrimeiroDia();
    const v = document.getElementById('faixaPrimeiroDia').style.display;
    window.meuPapel = antes;
    return v;
  });
  igual('quem só atende não vê a faixa', papel, 'none');
}

/* ── 2. Tudo na janela ────────────────────────────────────────────────── */
secao('2. A janela tem todos os recursos');
await abrir();
{
  const titulo = await pg.evaluate(() => document.getElementById('modalTitulo').textContent);
  igual('o título é "Passo a passo do PediHub"', titulo, 'Passo a passo do PediHub');
  const grupos = await pg.evaluate(() => [...document.querySelectorAll('#ppCorpo .pp-grupo-tit')]
    .map(h => h.childNodes[0].textContent.trim()));
  igual('quatro grupos e o dia a dia', grupos,
    ['Para receber o primeiro pedido', 'No aparelho que recebe os pedidos', 'Equipe e segurança',
     'Para vender mais', 'No dia a dia']);
  const st = await situacao();
  igual('os 22 passos, na ordem', Object.keys(st),
    ['dados', 'horario', 'cardapio', 'entrega', 'pagamento', 'aparencia', 'link',
     'som', 'tela', 'avisos', 'impressora', 'equipe', 'senha',
     'localizacao', 'pixOnline', 'promocao', 'brinde', 'cupons', 'fidelidade', 'mesas', 'entregadores', 'aniversario']);
  const txt = await pg.evaluate(() => document.getElementById('ppCorpo').textContent.replace(/\s+/g, ' '));
  /* E o que veio depois: a taxa a combinar, a localização que preenche o
     endereço, a chave Pix com o Copiar no pedido, a faixa de promoções que
     anda, o combo com brinde, o grupo de uma opção já marcado, a tela
     Simples e o aviso no WhatsApp. */
  for(const p of ['complementos', 'adicionais', 'esgotado', 'tempo de preparo', 'chave', 'QR Code', 'Mercado Pago',
                  'Imprimir sozinho', 'Senha do gerente', '+ Novo pedido', 'Recebendo pedidos', 'chamado',
                  'taxa a combinar', 'já preenche a rua', 'Maps ou no Waze', 'botão Copiar', 'manda o comprovante',
                  'passam sozinhos, um a um', '+ Brinde', 'selo + BRINDE', 'já vem marcado', 'Simples',
                  'uma cor por etapa', 'Avise o cliente no WhatsApp', 'Conectar Mercado Pago',
                  'Avise que saiu para entrega', 'Avise que está pronto para retirada', 'grupo chamado Tamanho', 'Pix recebido']){
    const dito = p === 'complementos' ? /tamanhos, os sabores/.test(txt) : txt.includes(p);
    verdade('fala de ' + p, dito);
  }
  verdade('nada de salão (serviço, agenda, horário marcado)',
    !/servi[çc]o|agenda|agendamento|marcar hor|sal[ãa]o/i.test(txt), txt.match(/servi[çc]o|agenda|agendamento|marcar hor|sal[ãa]o/i));
  verdade('sem travessão nos textos', !/ — /.test(txt));
}

/* ── 3. O ✓ é automático ──────────────────────────────────────────────── */
secao('3. O ✓ vem do que está gravado');
{
  let st = await situacao();
  igual('com itens no link, o cardápio está feito', st.cardapio, 'feito');
  const conta1 = (await faixa()).txt.match(/(\d) de 7/)[1];
  // Tira tudo do link: o cardápio passa a faltar, e a faixa conta um a menos.
  const guardado = await pg.evaluate(() => {
    const g = doSalao(bd.produtos).map(p => [p.id, p.vendaOnline]);
    doSalao(bd.produtos).forEach(p => { p.vendaOnline = false; });
    ppRedesenhar();
    return g;
  });
  st = await situacao();
  igual('sem item no link, o cardápio falta', st.cardapio, 'falta');
  const conta2 = (await faixa()).txt.match(/(\d) de 7/)[1];
  igual('a faixa conta um passo a menos', Number(conta2), Number(conta1) - 1);
  await pg.evaluate(g => { for(const [id, v] of g){ const p = bd.produtos.find(x => x.id === id); if(p) p.vendaOnline = v; } ppRedesenhar(); }, guardado);

  // Pix aceito e sem chave: falta. Com a chave em Meu negócio: feito.
  await pg.evaluate(() => {
    const sl = acharSalao(salaoAtual);
    sl.cfg = Object.assign({}, sl.cfg, { pagamentos: { formas: ['dinheiro'] } });
    ppRedesenhar();
  });
  st = await situacao();
  igual('aceita Pix no pedido e não tem chave: pagamento falta', st.pagamento, 'falta');
  await pg.evaluate(() => {
    const sl = acharSalao(salaoAtual);
    sl.cfg = Object.assign({}, sl.cfg, { pagamentos: { formas: ['dinheiro', 'pix'], pix: 'pix@pizzaria.com.br' } });
    ppRedesenhar();
  });
  st = await situacao();
  igual('com a chave Pix, pagamento feito', st.pagamento, 'feito');

  // Mesas: liga em Entrega e pagamento e aparece o ✓.
  await pg.evaluate(() => {
    const sl = acharSalao(salaoAtual);
    sl.cfg = Object.assign({}, sl.cfg, { pedidos: Object.assign({}, sl.cfg.pedidos, { mesas: 6 }) });
    ppRedesenhar();
  });
  igual('com mesas, o passo das mesas fica feito', (await situacao()).mesas, 'feito');

  // A localização: escolhida em Meu negócio, feito; quem não entrega nem precisa.
  const comLocal = async (entrega, localizacao) => {
    await pg.evaluate(([e, l]) => {
      const sl = acharSalao(salaoAtual);
      const ped = Object.assign({}, sl.cfg.pedidos, { entrega: e });
      if(l) ped.localizacao = l; else delete ped.localizacao;
      sl.cfg = Object.assign({}, sl.cfg, { pedidos: ped });
      ppRedesenhar();
    }, [entrega, localizacao]);
    return (await situacao()).localizacao;
  };
  igual('entrega sem escolher a localização: falta', await comLocal(true, null), 'falta');
  igual('escolheu "obrigatória" em Meu negócio: feito', await comLocal(true, 'exigir'), 'feito');
  igual('não faz entrega: nem precisa', await comLocal(false, null), 'feito');
  await comLocal(true, null);

  // O combo com brinde: o painel pergunta ao banco as opções do link.
  igual('sem brinde em nenhum item: falta', (await situacao()).brinde, 'falta');
  await pg.evaluate(() => { ppEstado.brinde = true; ppRedesenhar(); });
  igual('com um item com Brinde no link: feito', (await situacao()).brinde, 'feito');
  await pg.evaluate(() => { ppEstado.brinde = null; ppRedesenhar(); });
  igual('a regra do brinde é a do link: obrigatório, uma opção, de graça', await pg.evaluate(() => [
    grupoEhBrinde({ nome:'Brinde', min:1, opcoes:[{ nome:'Fanta 2L', preco:0 }] }),
    grupoEhBrinde({ nome:'brinde da casa', min:1, opcoes:[{ nome:'Pudim', preco:'0' }] }),
    grupoEhBrinde({ nome:'Brinde', min:0, opcoes:[{ nome:'Fanta 2L', preco:0 }] }),
    grupoEhBrinde({ nome:'Brinde', min:1, opcoes:[{ nome:'Fanta 2L', preco:5 }] }),
    grupoEhBrinde({ nome:'Brinde', min:1, opcoes:[{ nome:'Fanta', preco:0 }, { nome:'Coca', preco:0 }] }),
    grupoEhBrinde({ nome:'Bebida', min:1, opcoes:[{ nome:'Fanta 2L', preco:0 }] })]),
    [true, true, false, false, false, false]);
}

/* ── 4. As marcas à mão ───────────────────────────────────────────────── */
secao('4. A marca à mão');
{
  await pg.click('#ppCorpo [data-passo="equipe"] .pp-marca:has-text("Trabalho sozinho")');
  await pg.waitForTimeout(150);
  igual('"Trabalho sozinho" resolve a equipe', (await situacao()).equipe, 'nao');
  igual('e fica no restaurante (cfg.passos)', await pg.evaluate(() => acharSalao(salaoAtual).cfg.passos.equipe), 'nao');
  await pg.click('#ppCorpo [data-passo="equipe"] .pp-marca:has-text("Desfazer")');
  await pg.waitForTimeout(150);
  igual('"Desfazer" volta para o que falta', (await situacao()).equipe, 'falta');

  await pg.click('#ppCorpo [data-passo="impressora"] .pp-marca:has-text("Não uso impressora")');
  await pg.waitForTimeout(150);
  igual('"Não uso impressora" resolve a impressão', (await situacao()).impressora, 'nao');
  const onde = await pg.evaluate(() => ({
    aparelho: JSON.parse(localStorage.getItem('pedihub.passos.aparelho') || '{}').impressora,
    restaurante: (acharSalao(salaoAtual).cfg.passos || {}).impressora,
  }));
  igual('a marca da impressora fica no aparelho, não no restaurante', onde, { aparelho: 'nao' });

  // Ligar a tela acesa daqui: vira ✓ (quando o navegador sabe segurar a tela).
  const pode = await pg.evaluate(() => telaAcesaPossivel());
  if(pode){
    await pg.click('#ppCorpo [data-passo="tela"] .btn:has-text("Ligar neste aparelho")');
    await pg.waitForTimeout(200);
    igual('"Ligar neste aparelho" liga a tela acesa e marca ✓', (await situacao()).tela, 'feito');
  } else ok('(navegador sem Wake Lock: o passo da tela acesa explica o caminho pelas configurações)');
}

/* ── 5. Os botões levam à tela certa ──────────────────────────────────── */
secao('5. Cada botão leva ao lugar');
{
  await pg.click('#ppCorpo [data-passo="cardapio"] .btn:has-text("Abrir o Cardápio")');
  await pg.waitForTimeout(300);
  const r1 = await pg.evaluate(() => ({ tela: telaAtual, janela: document.getElementById('fundo').classList.contains('on') }));
  igual('"Abrir o Cardápio" abre o Cardápio e fecha a janela', r1, { tela: 'produtos', janela: false });

  await abrir();
  await pg.click('#ppCorpo [data-passo="pagamento"] .btn:has-text("Chave Pix")');
  await pg.waitForTimeout(500);
  const r2 = await pg.evaluate(() => ({ tela: telaAtual, sub: subAbaSalao }));
  igual('"Chave Pix" abre Meu negócio → Dados', r2, { tela: 'salao', sub: 'dados' });

  await abrir();
  await pg.click('#ppCorpo [data-passo="entrega"] .btn:has-text("Entrega e pagamento")');
  await pg.waitForTimeout(300);
  igual('"Entrega e pagamento" abre a janela de entrega',
    await pg.evaluate(() => document.getElementById('modalTitulo').textContent), 'Entrega e pagamento');
  await pg.evaluate(() => fecharModal());

  await abrir();
  await pg.click('#ppCorpo [data-passo="localizacao"] .btn:has-text("Escolher em Meu negócio")');
  await pg.waitForTimeout(1500);   // a rolagem suave até a régua
  igual('"Escolher em Meu negócio" abre Dados, na régua da localização', await pg.evaluate(() => {
    const r = document.getElementById('reguaLocalizacao');
    const b = r && r.getBoundingClientRect();
    return { tela: telaAtual, sub: subAbaSalao, regua: !!r, naTela: !!b && b.top >= 0 && b.bottom <= innerHeight,
      opcoes: r ? r.querySelectorAll('button').length : 0 };
  }), { tela: 'salao', sub: 'dados', regua: true, naTela: true, opcoes: 3 });

  await abrir();
  await pg.click('#ppCorpo [data-passo="senha"] .btn:has-text("Criar a senha")');
  await pg.waitForTimeout(300);
  igual('"Criar a senha" abre a Equipe', await pg.evaluate(() => telaAtual), 'equipe');
}

/* ── 6. Meu negócio ───────────────────────────────────────────────────── */
secao('6. Em Meu negócio');
{
  await pg.evaluate(() => { irPara('salao'); trocarAbaSalao('dados'); });
  await pg.waitForTimeout(400);
  const b = await pg.evaluate(() => ({
    novo: !!document.getElementById('btPassoAPasso'),
    velho: !!document.getElementById('btPrimeiroDia'),
  }));
  igual('tem "Passo a passo do PediHub" e não o assistente do salão', b, { novo: true, velho: false });
  await pg.click('#btPassoAPasso');
  await pg.waitForTimeout(250);
  verdade('o botão abre a janela', await pg.evaluate(() => !!document.getElementById('ppCorpo')));
  await pg.evaluate(() => fecharModal());
}

/* ── 7. Ocultar a faixa ───────────────────────────────────────────────── */
secao('7. Ocultar a faixa');
{
  await pg.evaluate(() => { const sl = acharSalao(salaoAtual); sl.cfg.passos = Object.assign({}, sl.cfg.passos); delete sl.cfg.passos.ocultarFaixa; });
  // Com os sete prontos (a chave Pix entrou no item 3), a faixa sai sozinha.
  const tudo = await faixa();
  verdade('com os 7 passos prontos, a faixa some sozinha', !tudo.vis, tudo.txt);
  // Tira a chave Pix: volta a faltar um, e a faixa volta.
  await pg.evaluate(() => { const sl = acharSalao(salaoAtual);
    sl.cfg = Object.assign({}, sl.cfg, { pagamentos: { formas: ['dinheiro', 'pix'] } }); });
  const f6 = await faixa();
  verdade('faltando um, a faixa volta com "6 de 7"', f6.vis && /6 de 7/.test(f6.txt), f6.txt);
  await pg.click('#faixaPrimeiroDia .btn:has-text("Ocultar")');
  await pg.waitForTimeout(150);
  verdade('"Ocultar" tira a faixa', !(await faixa()).vis);
  igual('e grava no restaurante', await pg.evaluate(() => acharSalao(salaoAtual).cfg.passos.ocultarFaixa), true);
}

/* ── 8. A tela original de Pedidos ────────────────────────────────────── */
secao('8. A tela original de Pedidos fica como estava');
{
  await pg.evaluate(() => irPara('pedidos'));
  await pg.waitForTimeout(400);
  const dentro = await pg.evaluate(() => document.getElementById('tela-pedidos').querySelectorAll('[class*="pp-"]').length);
  igual('nada do passo a passo dentro da tela de Pedidos', dentro, 0);
}

secao('Erros de JavaScript');
igual('nenhum', erros, []);

await nav.close();
console.log(`\n${passou} passaram, ${falhou} falharam`);
process.exit(falhou ? 1 : 0);
