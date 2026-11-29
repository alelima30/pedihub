/* ===========================================================================
   PediHub — a venda de plano na tela: ligada para todos, e o modo
   desligado (`?oferta=0`) sem levar embora o que não é oferta

     bash tests/bancada/subir.sh
     PLAYWRIGHT=… node tests/oferta-plano.test.mjs

   ── POR QUE ESTE ARQUIVO EXISTE ────────────────────────────────────────────
   Enquanto a comercialização é tratada direto com o comprador do sistema, o
   painel não mostra preço, não recomenda plano e não oferece Assinar. Isso é
   uma chave só no `app.html` — `OFERTA_DE_PLANO` — e chave de uma linha é
   exatamente o tipo de coisa que volta sozinha: alguém mexe na tela do Plano,
   reintroduz um preço, e ninguém percebe até o dono perguntar quanto custa.

   ── A METADE DIFÍCIL É O QUE NÃO PODE SUMIR JUNTO ─────────────────────────
   Tirar a oferta é fácil. O risco é levar embora, no mesmo movimento:

     · a COBRANÇA EM ABERTO, e aí quem tem um Pix por pagar não paga;
     · a ASSINATURA NO CARTÃO e o botão de desligar a renovação, e aí quem
       está pagando todo mês fica preso sem saída visível;
     · os MEDIDORES DE USO, e aí o dono bate no teto sem nenhuma tela que
       explique por quê.

   As três moravam dentro do bloco que saiu. Por isso metade das verificações
   daqui é sobre o que FICOU.

   ⚠ E REPARE NO QUE NÃO É OFERTA: o valor da cobrança em aberto CONTINUA na
   tela, de propósito. Não é preço de venda — é uma conta a pagar, e pedir que
   o dono pague um Pix sem dizer quanto seria pior que mostrar preço. A
   primeira versão deste teste proibia "R$" na aba inteira e reprovou por
   isso; a medida certa é por bloco.
   =========================================================================== */
import fs from 'node:fs';
import { createRequire } from 'node:module';
import { execFileSync } from 'node:child_process';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const exigir = createRequire(import.meta.url);
const { chromium } = exigir(process.env.PLAYWRIGHT || 'playwright');
const CHROMIUM = process.env.CHROMIUM || '/opt/pw-browsers/chromium';
const RAIZ = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const BASE = process.env.BANCADA || 'http://127.0.0.1:8123';
/* O banco vem do ambiente — no CI é um contêiner em localhost:5432, e o
   endereço desta máquina escrito aqui fazia a suíte nem rodar lá. */
const sql = q => execFileSync('psql', ['-d', process.env.PGBANCO || 'app', '-qtAc', q],
  { env:{ ...process.env, PGHOST: process.env.PGHOST || '/tmp',
          PGPORT: process.env.PGPORT || '5444', PGUSER: process.env.PGUSER || 'postgres' },
    encoding:'utf8' }).trim();

let ok = 0, ruim = 0;
const e = (m, c, d) => c ? (console.log('  ✓ ' + m), ok++)
                         : (console.log('  ✗ ' + m + (d ? '\n      ' + d : '')), ruim++);

function novaAba(){
  const g = {};
  const j = { PEDIHUB:{ url:BASE, chave:'k', ambiente:'bancada' },
    localStorage:{ getItem:k=>(k in g?g[k]:null), setItem:(k,v)=>{g[k]=String(v)},
                   removeItem:k=>{delete g[k]} } };
  new Function('window','console','fetch','localStorage',
    fs.readFileSync(RAIZ + '/dados.js','utf8'))(
    j, { info(){}, error(){}, log(){} }, fetch, j.localStorage);
  return j.Dados;
}

const marca = Date.now().toString(36);
const d = novaAba();
await d.criarConta({ email:`plano-${marca}@teste.com`, senha:'minhasenhaboa',
  nome:'Dona do Restaurante', telefone:'+5551' + (100000000 + (Date.now() % 89999999)) });
const cr = await d.chamar('criar_salao', { p_nome_salao:'Restaurante Plano ' + marca,
  p_tipo:'salao', p_telefone:'(51) 99887-6655', p_documento:null, p_origem:null });
const SALAO = cr[0].salao_id;

/* O caso difícil: cartão LIGADO e um Pix em aberto ao mesmo tempo. As duas
   coisas moravam dentro do cartão de oferta que acabou de sair da tela. */
sql(`update public.assinaturas set plano='time', status='ativa',
       mp_preapproval='pre-teste-${marca}', cartao_desde=now()
     where salao_id='${SALAO}'`);
sql(`insert into public.cobrancas
       (salao_id, plano, valor, metodo, status, vence_em, mp_id, pix_copia_cola)
     values ('${SALAO}','time', 147.00, 'pix', 'pendente', now() + interval '2 days',
             'mp-${marca}', '00020126580014BR.GOV.BCB.PIX-TESTE-${marca}')`);

const nav = await chromium.launch({ executablePath: CHROMIUM });
const ctx = await nav.newContext({ viewport:{ width:1360, height:900 } });
const p = await ctx.newPage();
const erros = [];
p.on('pageerror', x => erros.push(x.message));
await p.addInitScript(([base, ses]) => {
  window.PEDIHUB = { url: base, chave:'k', ambiente:'bancada' };
  localStorage.setItem('pedihub.sessao', JSON.stringify(ses));
}, [BASE, d.sessao()]);
/* A venda está ligada para todos (`VENDA_LIGADA`). A primeira metade deste
   arquivo mede a tela com ela DESLIGADA — que continua existindo e é para
   onde se volta com uma linha —, então a aba abre por `?oferta=0`, que
   desliga só nela e segue valendo nos reloads. */
await p.goto(BASE + '/app.html?oferta=0');
await p.waitForTimeout(3500);

/* Este restaurante acabou de nascer e não tem serviço nem horário, então o passo a
   passo do primeiro dia abre sozinho e cobre a tela — que é o certo para ele
   e o errado para este teste, que é sobre o plano. Dispensado como "já fiz":
   a marca fica no `cfg` do restaurante, no banco, e atravessa os reloads abaixo.
   Quem prova que ele aparece é o `funil-nuvem.test.mjs`. */
await p.evaluate(() => { if(typeof pdFechar === 'function') pdFechar(true); });
await p.waitForTimeout(1800);

await p.click('a:has-text("Plano"), button:has-text("Plano")');
await p.waitForTimeout(2500);

const tela = await p.evaluate(() => {
  const t = document.getElementById('tela-plano');
  const visivel = el => !!(el && el.offsetParent !== null);
  return {
    texto: t ? t.innerText : '',
    oferta:   visivel(document.getElementById('ofertaPlano')),
    regua:    document.querySelectorAll('#reguaPlanos button').length,
    cartao:   (document.getElementById('cartaoPlano')||{}).innerHTML || '',
    assinar:  document.querySelectorAll('#tela-plano button').length,
    medidores: document.querySelectorAll('#tela-plano .medidor, #painelPlano .medidor').length,
    temCartaoAssin: !!document.getElementById('cartaoAssinatura'),
    temCobranca:    !!document.getElementById('cobrancaPendente'),
  };
});

console.log('\n── O QUE SAIU ──────────────────────────────────────────────');
e('o bloco da oferta não está visível', tela.oferta === false);
e('a régua de "quantos somos" sumiu', tela.regua === 0, tela.regua + ' botões');
e('o cartão de plano recomendado sumiu', tela.cartao.trim() === '');
e('nenhum "PLANO RECOMENDADO" na tela', !/PLANO RECOMENDADO/i.test(tela.texto));
e('nenhum botão de assinar', !/Assinar/i.test(tela.texto), tela.texto.slice(0,200));

/* ⚠ E A MESMA COISA SEM O CARTÃO LIGADO, que é o único caso em que o botão de
   assinar apareceria.

   A linha acima, sozinha, passava pelo motivo errado: com o cartão ativo, o
   `mostrarCartao()` já troca o botão de assinar por um texto — então ela dava
   verde mesmo com a oferta LIGADA. Medido: religando a chave, seis
   verificações reprovavam e essa não.

   Uma verificação que não consegue reprovar é pior que nenhuma: ela ocupa o
   lugar da que mediria. */
sql(`update public.assinaturas set mp_preapproval = null, cartao_desde = null
     where salao_id='${SALAO}'`);
await p.reload();
await p.waitForTimeout(3000);
await p.evaluate(() => irPara('plano'));
await p.waitForTimeout(1500);
const semCartao = await p.evaluate(() =>
  document.getElementById('tela-plano').innerText);
e('e sem cartão ligado — quando o botão APARECERIA — ele também não está lá',
  !/Assinar/i.test(semCartao), semCartao.slice(0, 250));

// Volta ao estado de antes: o resto do arquivo mede o cartão ligado.
sql(`update public.assinaturas set mp_preapproval='pre-teste-${marca}',
       cartao_desde = now() where salao_id='${SALAO}'`);
await p.reload();
await p.waitForTimeout(3000);
await p.evaluate(() => irPara('plano'));
await p.waitForTimeout(1500);
const precos = await p.evaluate(() => {
  const txt = id => (document.getElementById(id)||{}).innerText || '';
  const cobr = txt('cobrancaPendente') + txt('cartaoAssinatura');
  const tudo = document.getElementById('tela-plano').innerText;
  /* O texto da aba MENOS o das duas caixas que podem legitimamente mostrar
     valor. O que sobrar com R$ é preco de oferta, e nao devia estar la. */
  const resto = tudo.split('\n').filter(l => !cobr.includes(l.trim())).join('\n');
  return { resto, naCobranca: (cobr.match(/R\$\s*[\d.,]+/g)||[]) };
});
e('nenhum preço de OFERTA no corpo da aba', !/R\$\s*\d/.test(precos.resto),
  'achei: ' + (precos.resto.match(/R\$\s*[\d.,]+/g)||[]).join(', '));
e('mas o valor da cobrança em aberto CONTINUA — '
  + (precos.naCobranca.join(', ') || 'nenhum'),
  precos.naCobranca.length > 0,
  'pedir que o dono pague um Pix sem dizer quanto é pior que mostrar preço');
// "por mês" pode estar na lista do que o plano inclui (ex.: "até 50 pedidos por mês");
// o que não pode é PREÇO por mês, que é oferta.
e('nem preço "por mês"', !/R\$\s*[\d.,]+\s*(\/\s*mês|por mês)/i.test(tela.texto));

console.log('\n── O QUE FICOU ─────────────────────────────────────────────');
e('o nome do plano continua', /Profissional|Grátis|Teste/i.test(tela.texto),
  tela.texto.slice(0, 200));
e('os medidores de uso continuam (' + tela.medidores + ')', tela.medidores > 0);
e('a caixa da assinatura no cartão existe', tela.temCartaoAssin,
  'quem está no cartão ficaria preso, sem botão de desligar a renovação');
e('a caixa da cobrança em aberto existe', tela.temCobranca,
  'quem tem um Pix por pagar não teria como pagar');

await p.waitForTimeout(1500);
const depois = await p.evaluate(() => ({
  texto: document.getElementById('tela-plano').innerText,
  desligar: !!document.querySelector('#cartaoAssinatura button'),
  pix: (document.getElementById('cobrancaPendente')||{}).innerHTML || '',
}));
e('a renovação automática aparece, com o botão de desligar', depois.desligar,
  depois.texto.slice(0, 300));
/* Medido NA LINHA, e nao na aba inteira: a caixa da cobranca ali do lado tem
   valor de propósito, e olhar a aba toda confundia uma coisa com a outra. */
const linhaCartao = depois.texto.match(/Renovação automática[^\n]*/)?.[0] || '';
e('e o plano é nomeado nela, SEM o preço — "' + linhaCartao + '"',
  /Renovação automática/.test(linhaCartao) && !/R\$\s*\d/.test(linhaCartao),
  linhaCartao || '(não achei a linha)');
e('a cobrança em aberto aparece', /pendente|Pix|pagar|copia/i.test(depois.pix)
  || /Pix|pagar/i.test(depois.texto),
  'html da cobrança: ' + depois.pix.slice(0, 200));

console.log('\n── A SAÍDA PARA QUEM BATER NO LIMITE ───────────────────────');
const beco = await p.evaluate(() => {
  const t = document.getElementById('tela-plano').innerText;
  return { assine: /assine um plano/i.test(t),
           troque: /troque de plano/i.test(t),
           fale:   /fale com quem cuida/i.test(t) };
});
e('nenhum aviso manda "assine um plano"', !beco.assine);
e('nem "troque de plano"', !beco.troque);

/* ── O LINK DE TESTE ──────────────────────────────────────────────────────
   `?oferta=1` mostra a oferta só para quem abriu por ele — é por onde o dono
   da plataforma faz o primeiro Pix de verdade. Tem de: aparecer com o link,
   CONTINUAR na mesma aba sem o link (o painel recarrega, o dono navega), e
   sumir com `?oferta=0`; numa aba nova vale a chave, que está ligada. Sem o
   cartão ligado, que é quando o
   botão de assinar apareceria. */
console.log('\n── O LINK DE TESTE (?oferta=1) ─────────────────────────────');
sql(`update public.assinaturas set mp_preapproval = null, cartao_desde = null
     where salao_id='${SALAO}'`);
const abrirPlano = async (pg, sufixo) => {
  await pg.goto(BASE + '/app.html' + sufixo);
  await pg.waitForTimeout(3000);
  await pg.evaluate(() => irPara('plano'));
  await pg.waitForTimeout(1500);
  return pg.evaluate(() => ({
    oferta: !!(document.getElementById('ofertaPlano')
               && document.getElementById('ofertaPlano').offsetParent !== null),
    texto: document.getElementById('tela-plano').innerText }));
};
let lt = await abrirPlano(p, '?oferta=1');
e('com ?oferta=1, a oferta aparece', lt.oferta, lt.texto.slice(0, 200));
e('com o botão de assinar', /Assinar/i.test(lt.texto), lt.texto.slice(0, 250));
e('nos dois jeitos: Pix e cartão',
  /Assinar com Pix/.test(lt.texto) && /Assinar no cartão/.test(lt.texto),
  lt.texto.slice(0, 300));
/* O botão do Pix abre a cobrança pela borda — com o restaurante e o plano, e
   nada de preço (o valor é lido de `planos`, no banco). A borda é simulada:
   o que está em teste aqui é a tela chamar o caminho certo. */
let pedidoPix = null;
await p.route('**/functions/v1/criar-cobranca', async rota => {
  pedidoPix = JSON.parse(rota.request().postData() || '{}');
  await rota.fulfill({ status: 200, contentType: 'application/json',
    body: JSON.stringify({ ok: true, cobranca: { id: 'c-teste', plano: pedidoPix.plano,
      valor: 97, metodo: 'pix', status: 'pendente', pixCopiaCola: '000201PIX-TESTE',
      venceEm: new Date(Date.now() + 864e5).toISOString() } }) });
});
await p.click('#botoesAssinar button:has-text("Assinar com Pix")');
await p.waitForTimeout(1500);
e('tocar em "Assinar com Pix" pede a cobrança por Pix',
  pedidoPix && pedidoPix.metodo === 'pix' && pedidoPix.salaoId === SALAO
    && !('valor' in pedidoPix), JSON.stringify(pedidoPix));
e('e mostra o copia-e-cola',
  /000201PIX-TESTE/.test(await p.inputValue('#pixCodigo').catch(() => '')));
await p.unroute('**/functions/v1/criar-cobranca');
await p.evaluate(() => fecharModal());
lt = await abrirPlano(p, '');
e('e continua na mesma aba, sem o link', lt.oferta);
lt = await abrirPlano(p, '?oferta=0');
e('?oferta=0 esconde de novo', !lt.oferta && !/Assinar/i.test(lt.texto));
await abrirPlano(p, '?oferta=1');
const outra = await ctx.newPage();
outra.on('pageerror', x => erros.push(x.message));
lt = await abrirPlano(outra, '');
e('numa aba nova, sem link nenhum, a oferta aparece — a venda está ligada para todos',
  lt.oferta && /Assinar com Pix/.test(lt.texto), lt.texto.slice(0, 250));
await outra.close();

/* ── EM DIA, E ATÉ QUANDO ─────────────────────────────────────────────────
   Pedido do dono depois do primeiro Pix: "quando fizer o pagamento e estiver
   em dia tem que mudar — informar que plano está com ele e falta tantos dias
   para pagar". Restaurante no Essencial, pago, sem cartão e sem Pix em aberto. */
console.log('\n── EM DIA, E ATÉ QUANDO ────────────────────────────────────');
sql(`update public.cobrancas set status='cancelada' where salao_id='${SALAO}' and status='pendente'`);
sql(`update public.assinaturas set plano='individual', status='ativa',
       vence_em = (now() at time zone 'America/Sao_Paulo')::date + 20, mp_preapproval = null, cartao_desde = null
     where salao_id='${SALAO}'`);
const telaPlano = async (sufixo) => {
  await abrirPlano(p, sufixo);
  return p.evaluate(() => ({
    topo: (document.getElementById('painelPlano') || {}).innerText || '',
    cartao: (document.getElementById('cartaoPlano') || {}).innerText || '',
    renovar: !!document.querySelector('#tela-plano button[onclick*="assinar("]')
      && [...document.querySelectorAll('#tela-plano button')].some(b => /Renovar com Pix/.test(b.textContent)),
    assinarPix: [...document.querySelectorAll('#tela-plano button')].some(b => /Assinar com Pix/.test(b.textContent)),
  }));
};
let ed = await telaPlano('?oferta=1');
e('o topo diz até quando está paga', /Assinatura ativa — paga até/.test(ed.topo), ed.topo.slice(0, 200));
e('"Você está em dia", com os dias que faltam', /Você está em dia/.test(ed.topo) && /faltam 20 dias/.test(ed.topo),
  ed.topo.slice(0, 300));
e('o cartão do plano diz "SEU PLANO ATUAL"', /SEU PLANO ATUAL/.test(ed.cartao), ed.cartao.slice(0, 200));
e('e não oferece "Assinar com Pix" de novo o mesmo plano', !ed.assinarPix);
e('nem "Renovar" com 20 dias pela frente', !ed.renovar);

sql(`update public.assinaturas set vence_em = (now() at time zone 'America/Sao_Paulo')::date + 3 where salao_id='${SALAO}'`);
ed = await telaPlano('');
e('a 3 dias: avisa que vence em 3 dias', /vence em 3 dias/.test(ed.topo), ed.topo.slice(0, 300));
e('e aparece "Renovar com Pix"', ed.renovar);

/* Com a venda desligada na tela, o prazo continua (é a conta dele, não
   oferta) — mas sem botão de pagar. */
ed = await telaPlano('?oferta=0');
e('venda desligada: o prazo continua aparecendo', /vence em 3 dias/.test(ed.topo), ed.topo.slice(0, 300));
e('mas sem botão de pagar, e dizendo com quem falar',
  !ed.renovar && /fale com quem cuida/.test(ed.topo), ed.topo.slice(0, 300));

/* No cartão a renovação é sozinha: nada de "renove pelo Pix". */
sql(`update public.assinaturas set mp_preapproval='pre-teste2-${marca}', cartao_desde=now()
     where salao_id='${SALAO}'`);
ed = await telaPlano('?oferta=1');
await p.waitForTimeout(1500);
const comCartao = await p.evaluate(() => ({
  aviso: !!document.getElementById('avisoRenovacao'),
  texto: (document.getElementById('tela-plano') || {}).innerText || '' }));
e('no cartão: some o aviso de renovar pelo Pix', !comCartao.aviso && !/Renovar com Pix/.test(comCartao.texto),
  comCartao.texto.slice(0, 300));

/* ── O PREÇO ESPECIAL DO RESTAURANTE (13_cobranca, 1b) ──────────────────────────
   O restaurante de teste do dono vê R$ 1 no Essencial; o preço do plano continua
   o mesmo para os outros — e outro plano, no mesmo restaurante, também. */
console.log('\n── PREÇO ESPECIAL DO RESTAURANTE ─────────────────────────────────');
sql(`update public.assinaturas set mp_preapproval = null, cartao_desde = null,
       vence_em = (now() at time zone 'America/Sao_Paulo')::date + 20, precos_especiais = '{"individual": 1.00}'
     where salao_id='${SALAO}'`);
await abrirPlano(p, '?oferta=1');
let pe = await p.evaluate(() => (document.getElementById('tela-plano') || {}).innerText || '');
e('o Essencial aparece a R$ 1,00 para este restaurante', /R\$\s*1,00/.test(pe), pe.slice(0, 300));
await p.click('#reguaPlanos button:has-text("Avançado")');
await p.waitForTimeout(600);
const precoDupla = Number(sql(`select preco_mes from public.planos where codigo='duo'`));
pe = await p.evaluate(() => (document.getElementById('cartaoPlano') || {}).innerText || '');
e('e outro plano, no mesmo restaurante, pelo preço normal',
  pe.includes(precoDupla.toFixed(2).replace('.', ',')) && !/R\$\s*1,00/.test(pe), pe.slice(0, 200));
sql(`update public.assinaturas set precos_especiais = '{}' where salao_id='${SALAO}'`);

/* ── OS PLANOS À VENDA, PELO PORTE (88) ──────────────────────────────────
   "E se for uma lanchonete de 1.000 pedidos por dia?" Os planos pagos são
   pela faixa de pedidos por mês, todos com tudo: a régua tem os quatro
   portes, cada botão leva ao seu plano, e o WhatsApp automático é pacote à
   parte, "em breve". */
console.log('\n── OS PLANOS À VENDA, PELO PORTE ───────────────────────────');
sql(`update public.assinaturas set plano='individual', status='ativa',
       vence_em = (now() at time zone 'America/Sao_Paulo')::date + 20 where salao_id='${SALAO}'`);
await abrirPlano(p, '?oferta=1');
await p.waitForTimeout(800);
const noBanco = sql(`select string_agg(nome, '|' order by preco_mes)
  from public.planos where codigo not in ('trial','gratuito') and ativo`).split('|');
e('no banco: Essencial, Avançado, Grande e Rede', JSON.stringify(noBanco) === JSON.stringify(['Essencial', 'Avançado', 'Grande', 'Rede']),
  JSON.stringify(noBanco));
const rotulos = await p.evaluate(() =>
  [...document.querySelectorAll('#reguaPlanos button')].map(b => b.childNodes[0].textContent.trim()));
const vistos = [];
for(let i = 0; i < rotulos.length; i++){
  await p.locator('#reguaPlanos button').nth(i).click();
  await p.waitForTimeout(300);
  vistos.push(await p.evaluate(() =>
    ((document.querySelector('#cartaoPlano h3') || {}).textContent || '').trim()));
}
e('um botão por porte, cada um levando ao seu plano: ' + vistos.join(', '),
  JSON.stringify(rotulos) === JSON.stringify(noBanco) && JSON.stringify(vistos) === JSON.stringify(noBanco),
  JSON.stringify([rotulos, vistos]));
const zap = await p.evaluate(() => ({ txt: ((document.getElementById('whatsEmBreve') || {}).innerText || ''),
  botao: !!document.querySelector('#whatsEmBreve button') }));
e('o WhatsApp automático em pacotes, "em breve", sem botão', /EM BREVE/.test(zap.txt) && /15\.000 mensagens/.test(zap.txt) && !zap.botao,
  JSON.stringify(zap));

console.log('\n── ERROS ───────────────────────────────────────────────────');
e('sem erro de JavaScript', erros.length === 0, erros.slice(0,3).join(' | '));

await nav.close();
console.log(`\n${ok} passaram, ${ruim} falharam`);
process.exit(ruim ? 1 : 0);
