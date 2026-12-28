#!/usr/bin/env bash
# ===========================================================================
# PediHub — roda TUDO, de uma vez
#
#   bash tests/tudo.sh
#
# ── POR QUE ISTO EXISTE ────────────────────────────────────────────────────
# Antes eram nove comandos diferentes, um por suíte, e cinco deles pediam uma
# variável `PLAYWRIGHT=` cujo valor certo não estava escrito em lugar nenhum —
# o cabeçalho dos arquivos diz `.../node_modules/playwright`, que é reticência,
# não caminho.
#
# Com o caminho errado o Node não avisa que a suíte não rodou: ele cospe um
# rastro de pilha e sai. Rodando as suítes em sequência e batendo o olho, o que
# se vê é uma tela sem nenhum ✗ — que é exatamente a cara de tudo passando.
# Aconteceu comigo: cinco suítes não rodaram e o placar parecia limpo.
#
# Então aqui a regra é outra: quem não roda REPROVA, com o mesmo peso de quem
# falha. Suíte que não rodou não é suíte verde; é suíte sem notícia.
# ===========================================================================
set -uo pipefail

AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAIZ="$(dirname "$AQUI")"
cd "$RAIZ"

# ── Achar o Playwright sozinho ─────────────────────────────────────────────
# Pedir o caminho para quem roda o teste é transferir para a pessoa um problema
# que o script resolve em três tentativas.
if [ -z "${PLAYWRIGHT:-}" ]; then
  for tentativa in \
    "$AQUI/bancada/node_modules/playwright" \
    "$RAIZ/node_modules/playwright" \
    "$(npm root -g 2>/dev/null)/playwright"
  do
    [ -d "$tentativa" ] && { PLAYWRIGHT="$tentativa"; break; }
  done
fi
if [ -z "${PLAYWRIGHT:-}" ]; then
  echo "✗ Não achei o Playwright. Instale com 'npm i -g playwright' ou aponte:"
  echo "    PLAYWRIGHT=/caminho/para/node_modules/playwright bash tests/tudo.sh"
  exit 1
fi
export PLAYWRIGHT

# ── Onde está o Chromium ───────────────────────────────────────────────────
# Nesta máquina de desenvolvimento ele mora em /opt/pw-browsers/chromium. No
# CI, quem sabe o caminho é o próprio Playwright, e apontar para /opt lá faria
# TODAS as suítes de navegador falharem com "executable doesn't exist" — um
# erro sobre caminho, que ninguém lê como "estou na outra máquina".
if [ -z "${CHROMIUM:-}" ] && [ -x /opt/pw-browsers/chromium ]; then
  CHROMIUM=/opt/pw-browsers/chromium
fi
if [ -z "${CHROMIUM:-}" ] || [ ! -x "$CHROMIUM" ]; then
  CHROMIUM="$(node -e "console.log(require('$PLAYWRIGHT').chromium.executablePath())" 2>/dev/null || true)"
fi
if [ -z "${CHROMIUM:-}" ] || [ ! -x "$CHROMIUM" ]; then
  echo "✗ Não achei o Chromium. Instale com 'npx playwright install chromium'"
  echo "  ou aponte:  CHROMIUM=/caminho/para/chromium bash tests/tudo.sh"
  exit 1
fi
export CHROMIUM

ESTATICO="${ESTATICO:-http://127.0.0.1:8099}"
BANCADA="${BANCADA:-http://127.0.0.1:8123}"
export BASE="${BASE:-$ESTATICO/}"
export BANCADA

no_ar() { curl -s -o /dev/null --max-time 2 "$1" 2>/dev/null; }

echo "▸ Playwright: $PLAYWRIGHT"
no_ar "$ESTATICO/criar.html" \
  || { echo "✗ Nada servindo em $ESTATICO — rode:  python3 -m http.server 8099 --directory ."; exit 1; }
no_ar "$BANCADA/" \
  || { echo "✗ A bancada não está de pé em $BANCADA — rode:  bash tests/bancada/subir.sh"; exit 1; }

falhou=0
reprovadas=()
quantas=0

rodar() {
  local nome="$1"; shift
  quantas=$((quantas + 1))
  echo ""
  echo "▸ $nome"
  local saida
  saida="$("$@" 2>&1)"
  local codigo=$?
  # Só as duas últimas linhas: o placar. O detalhe fica para quem reprova.
  echo "$saida" | tail -2
  if [ $codigo -ne 0 ]; then
    # Se saiu por erro sem ter falhado teste — módulo faltando, bancada caída —
    # o rastro inteiro importa, porque ninguém adivinha isso pelo placar.
    echo "$saida" | grep -q "falharam" || { echo "   ── não chegou a rodar ──"; echo "$saida" | tail -12; }

    # ⚠ AS LINHAS QUE REPROVARAM, AQUI MESMO, E O RASTRO INTEIRO NUM ARQUIVO.
    #
    # Antes saía só o placar — "✗ 2 de 73 verificações falharam" — e o resto
    # era descartado. Para uma suíte que reprova SEMPRE, tudo bem: roda de novo
    # sozinha e o detalhe aparece.
    #
    # Para uma que reprova SÓ NO CONJUNTO, não: rodar sozinha dá verde, e a
    # única chance de saber o que houve foi jogada fora. Aconteceu comigo, e me
    # custou várias rodadas de bisseção às cegas atrás de duas linhas que o
    # corredor tinha na mão e apagou.
    #
    # Falha intermitente é justamente a que mais precisa do detalhe, e a que
    # menos chance tem de ser reproduzida sob demanda.
    echo "$saida" | grep -E '^[[:space:]]*✗' | head -12 | sed 's/^/   /'
    local arq="${TMPDIR:-/tmp}/pedihub-reprovou-$(echo "$nome" | tr -c 'a-zA-Z0-9' '-').txt"
    printf '%s\n' "$saida" > "$arq"
    echo "   ── saída inteira em $arq ──"

    falhou=1; reprovadas+=("$nome")
  fi
}

# Primeiro de todos, e de propósito: erro de sintaxe derruba a tela inteira,
# e sem esta linha ele aparecia de raspão noutra suíte, apontando outro
# arquivo. Custa menos de um segundo.
rodar "sintaxe"           node "$AQUI/sintaxe.test.js"
rodar "banco (SQL)"        bash "$AQUI/rodar.sh"
rodar "as duas partes do 00_tudo" bash "$AQUI/partes.test.sh"
# Logo depois do banco, e de propósito: o `rodar.sh` instala tudo do zero
# antes de cada arquivo, e por isso é CEGO para o que só quebra em quem
# atualiza. Este confere que os dois caminhos terminam no mesmo banco.
rodar "atualizar o banco"  bash "$AQUI/atualizar.test.sh"
rodar "acentos do SQL"     bash "$AQUI/acentos.test.sh"
rodar "backup do banco"    bash "$AQUI/backup.test.sh"
rodar "colunas"            node "$AQUI/colunas.test.js"
rodar "nuvem"              node "$AQUI/nuvem.test.mjs"
# A tela do produto passando pelo dados.js de verdade. O produtos.test.sql
# cobre o módulo, mas insere como superusuário, com os valores à mão — e
# foi na TRADUÇÃO da tela para colunas que o cadastro quebrou.
rodar "produto grava"      node "$AQUI/produto-grava.test.mjs"
rodar "funil na nuvem"     node "$AQUI/funil-nuvem.test.mjs"
rodar "teste grátis uma vez por pessoa" node "$AQUI/teste-unico.test.mjs"
rodar "senha"              node "$AQUI/senha.test.mjs"
rodar "cadastro"           node "$AQUI/cadastro.test.mjs"
rodar "abertura"           node "$AQUI/abertura.test.mjs"
rodar "celular"            node "$AQUI/celular.test.mjs"
rodar "imagens"            node "$AQUI/imagens.test.mjs"
rodar "plataforma"         node "$AQUI/plataforma.test.mjs"
rodar "modo suporte, na tela" node "$AQUI/suporte-tela.test.mjs"
rodar "aparência"          node "$AQUI/aparencia.test.mjs"
rodar "segurança"          node "$AQUI/seguranca.test.mjs"
rodar "segredos"           node "$AQUI/segredos.test.js"
rodar "instalar"           node "$AQUI/instalar.test.mjs"
rodar "auditoria"          node "$AQUI/auditoria.test.mjs"
rodar "dois restaurantes, uma casa por vez" node "$AQUI/sincronia-saloes.test.mjs"
rodar "varredura"          node "$AQUI/varredura.test.mjs"
rodar "abas do restaurante"      node "$AQUI/abas-salao.test.mjs"
rodar "convite da equipe"  node "$AQUI/convite.test.mjs"
rodar "papéis no painel"   node "$AQUI/papeis.test.mjs"
rodar "relatórios"         node "$AQUI/relatorios.test.mjs"
rodar "exportar: PDF, Excel e CSV" node "$AQUI/exportar.test.mjs"
rodar "relatórios pedido a pedido e clientes, com exportar" node "$AQUI/relatorio-exportar-tela.test.mjs"
rodar "recados do WhatsApp: lanchonete, link do cardápio e o editor" node "$AQUI/recados-tela.test.mjs"
rodar "Pedidos 2: a tela em quadro, ao lado da original" node "$AQUI/pedidos2-tela.test.mjs"
rodar "Pedidos Simples: só os pedidos, um botão por pedido" node "$AQUI/pedidos-simples-tela.test.mjs"
rodar "bairro fora da lista: a taxa a combinar" node "$AQUI/taxa-a-combinar-tela.test.mjs"
rodar "a localização do cliente em toda entrega" node "$AQUI/localizacao-tela.test.mjs"
rodar "o brinde do combo já vem marcado" node "$AQUI/brinde-combo-tela.test.mjs"
rodar "a faixa de promoções anda sozinha" node "$AQUI/promo-faixa-anda-tela.test.mjs"
rodar "a chave Pix no pedido"        node "$AQUI/pix-chave-pedido-tela.test.mjs"
rodar "passo a passo do restaurante" node "$AQUI/passo-a-passo-tela.test.mjs"
rodar "passo a passo do restaurante, na nuvem" node "$AQUI/passo-a-passo-nuvem.test.mjs"
rodar "suporte por chamado: painel, sino e admin" node "$AQUI/chamados-tela.test.mjs"
rodar "assinatura do webhook" node "$AQUI/webhook-assinatura.test.js"
rodar "status do WhatsApp"  node "$AQUI/status-whatsapp.test.js"
rodar "checkout"           node "$AQUI/cobranca.test.mjs"
rodar "borda com sessão vencida" node "$AQUI/borda-sessao.test.mjs"
rodar "sem internet"       node "$AQUI/sem-rede.test.mjs"
rodar "aniversariantes"    node "$AQUI/aniversarios-tela.test.mjs"
rodar "página dos anúncios" node "$AQUI/conheca.test.mjs"
rodar "termos e privacidade" node "$AQUI/termos-privacidade.test.mjs"
rodar "notificações"       node "$AQUI/notificacoes.test.mjs"
rodar "preço especial" node "$AQUI/preco-especial.test.mjs"
rodar "planos e módulos" node "$AQUI/planos-modulos.test.mjs"
rodar "botão de ajuda" node "$AQUI/ajuda.test.mjs"
rodar "excluir conta" node "$AQUI/excluir-conta.test.mjs"
rodar "pedidos no banco" node "$AQUI/pedidos.test.mjs"
rodar "pedidos na tela" node "$AQUI/pedidos-tela.test.mjs"
rodar "complementos no link" node "$AQUI/complementos-tela.test.mjs"
rodar "novo pedido no painel" node "$AQUI/pedido-balcao-tela.test.mjs"
rodar "pedido pela mesa" node "$AQUI/mesa-tela.test.mjs"
rodar "o garçom: praças, mesa e conta" node "$AQUI/garcom-tela.test.mjs"
rodar "os entregadores: acerto e link" node "$AQUI/entregador-tela.test.mjs"
rodar "promoção no link e no painel" node "$AQUI/promocao-tela.test.mjs"
rodar "cardápio em lista, número do item e categorias presas" node "$AQUI/cardapio-lista-tela.test.mjs"
rodar "tempo de entrega, do painel ao acompanhamento" node "$AQUI/tempo-entrega-tela.test.mjs"
rodar "o alarme para quando alguém aceita" node "$AQUI/alarme-pedido-tela.test.mjs"
rodar "manter a tela acesa" node "$AQUI/tela-acesa-tela.test.mjs"
rodar "novo pedido com a lista do cardápio" node "$AQUI/novo-pedido-lista.test.mjs"
rodar "novo pedido: cliente cadastrado, cliente novo e adicionais" node "$AQUI/novo-pedido-cliente.test.mjs"
rodar "avisar o cliente no WhatsApp, com o link do pedido" node "$AQUI/pedido-zap-tela.test.mjs"
rodar "avisar no WhatsApp que saiu para entrega (Lista, Quadro e Simples)" node "$AQUI/zap-saiu-tela.test.mjs"
rodar "avisar no WhatsApp que está pronto para retirada (Lista, Quadro e Simples)" node "$AQUI/zap-pronto-tela.test.mjs"
rodar "o WhatsApp da lanchonete, conectado pela Meta (escondido, com a Meta de mentira)" node "$AQUI/whatsapp-loja-tela.test.mjs"
rodar "tamanho (Média, Grande) com o preço cheio, sem o + R$" node "$AQUI/tamanho-preco-cheio-tela.test.mjs"
rodar "Pix recebido: a casa confere o Pix pela chave (Lista, Quadro, Simples, cliente, entregador)" node "$AQUI/pix-recebido-tela.test.mjs"
rodar "pedido atrasado pelo tempo de entrega" node "$AQUI/pedido-atrasado-tela.test.mjs"
rodar "aniversariantes na tela de pedidos" node "$AQUI/pedido-aniversario-tela.test.mjs"
rodar "nenhuma sobra de agendamento" node "$AQUI/sem-agendamento-tela.test.mjs"
rodar "itens grátis no total" node "$AQUI/gratis-total-tela.test.mjs"
rodar "2x leite em pó e grátis que cobra" node "$AQUI/gratis-quantidade-tela.test.mjs"
rodar "grátis e cobrado no pedido, na notinha e no relatório" node "$AQUI/detalhe-gratis-tela.test.mjs"
rodar "cancelar com motivo e senha do gerente" node "$AQUI/cancelamento-tela.test.mjs"
rodar "imprimir sozinho: o passo a passo do atalho" node "$AQUI/imprimir-sozinho-tela.test.mjs"
rodar "o link leva o cliente até o que falta no pedido" node "$AQUI/falta-no-pedido-tela.test.mjs"
rodar "a sessão que termina: sair num aparelho, duas abas e o aviso" node "$AQUI/sessao-terminou-tela.test.mjs"
rodar "cartão fidelidade na tela" node "$AQUI/fidelidade-tela.test.mjs"
rodar "avaliação do pedido" node "$AQUI/avaliacao-tela.test.mjs"
rodar "Pix online no link" node "$AQUI/pix-online-tela.test.mjs"
rodar "banco atrasado"     node "$AQUI/banco-atrasado.test.mjs"
rodar "caixa na tela"     node "$AQUI/caixa-tela.test.mjs"
rodar "cartões na foto"   node "$AQUI/cartoes.test.mjs"
rodar "oferta de plano"   node "$AQUI/oferta-plano.test.mjs"
rodar "carrinho da loja"  node "$AQUI/carrinho.test.mjs"
rodar "QR"                   node "$AQUI/qr.test.js"
rodar "QR na tela"           node "$AQUI/qr-tela.test.mjs"
rodar "dashboard"            node "$AQUI/dashboard.test.mjs"
rodar "aniversariantes"      node "$AQUI/aniversarios.test.mjs"
rodar "aniversário na lanchonete" node "$AQUI/aniversario-lanchonete.test.mjs"
rodar "ajustes do restaurante"     node "$AQUI/salao-ajustes.test.mjs"
rodar "identidade visual"    node "$AQUI/identidade-visual.test.mjs"
rodar "cadastro de produto" node "$AQUI/produto-cadastro.test.mjs"
rodar "visual da capa"       node "$AQUI/capa-visual.test.mjs"
rodar "os dois módulos"      node "$AQUI/modulos.test.mjs"
rodar "a fita do carrinho"   node "$AQUI/fita.test.mjs"
rodar "sua conta"            node "$AQUI/conta.test.mjs"
rodar "todas as telas"       node "$AQUI/telas.test.mjs"
rodar "preço avançado"       node "$AQUI/preco.test.mjs"
rodar "fundo da página"       node "$AQUI/fundo.test.mjs"
rodar "horários de funcionamento" node "$AQUI/funcionamento.test.mjs"
rodar "prévia igual à página"  node "$AQUI/previa-capa.test.mjs"
rodar "estilo dos atalhos"    node "$AQUI/atalhos.test.mjs"
rodar "botão de baixo do link" node "$AQUI/botao-de-baixo.test.mjs"
rodar "aparência fácil (logo e leitura)" node "$AQUI/aparencia-facil.test.mjs"
rodar "fuso do restaurante na tela" node "$AQUI/fuso-tela.test.mjs"
rodar "aviso no celular: a cifra" node "$AQUI/push-cripto.test.mjs"
rodar "aviso no celular: de ponta a ponta" node "$AQUI/push-tela.test.mjs"
rodar "textos no celular" node "$AQUI/textos-celular.test.mjs"
rodar "modelos prontos"       node "$AQUI/modelos.test.mjs"
rodar "aparência na mão de quem chega" node "$AQUI/aparencia-uso.test.mjs"
# A lanchonete: sem cor de serviço, o slide das fotos do cardápio e a leitura garantida ao salvar.
rodar "aparência da lanchonete" node "$AQUI/aparencia-lanchonete.test.mjs"
# A prévia igual ao link de pedidos, e o destaque do endereço (85).
rodar "prévia do link de pedidos e endereço" node "$AQUI/previa-pedidos.test.mjs"
rodar "abertura do link"   node "$AQUI/intro-link.test.mjs"
rodar "loja na moldura curvada" node "$AQUI/loja-curvada.test.mjs"
rodar "categoria dos produtos" node "$AQUI/produto-categoria.test.mjs"
rodar "entrar com o Google" node "$AQUI/google-tela.test.mjs"
rodar "link de senha que não serve" node "$AQUI/senha-link.test.mjs"
rodar "voltar escrito e produto aberto" node "$AQUI/voltar-produto.test.mjs"
rodar "cupom no pedido" node "$AQUI/cupom-tela.test.mjs"
rodar "sino do painel" node "$AQUI/sino-tela.test.mjs"
rodar "caça-bug, segunda varredura" node "$AQUI/caca-bug-2.test.mjs"
# O como fazer do serviço e os lembretes da cliente: só a equipe vê.
# O que a auditoria de segurança achou: o painel em quadro de outro site e o e-mail escapado.
rodar "travas da auditoria" node "$AQUI/travas.test.mjs"
# O pacote com agenda fixa (as terças já marcadas) e o pagamento do pacote.
rodar "módulos adicionais" node "$AQUI/adicionais-tela.test.mjs"
rodar "crediário" node "$AQUI/crediario-tela.test.mjs"

echo ""
if [ "$falhou" -eq 0 ]; then
  # Contado, não escrito à mão. O número escrito envelhece: ficou em "35"
  # enquanto duas suítes novas entravam, e "✓ Tudo passou — as 35 suítes"
  # continuava saindo, verdadeiro e desatualizado ao mesmo tempo. É o mesmo
  # defeito do carimbo de versão, no lugar onde ele custa mais caro: o
  # placar da suíte é o que se olha antes de publicar.
  echo "✓ Tudo passou — as $quantas suítes."
else
  echo "✗ Reprovaram: ${reprovadas[*]}"
  echo "  Nada deve ser publicado assim."
  exit 1
fi
