#!/usr/bin/env bash
# Junta 01 a 08 no 00_tudo.sql, que é o arquivo para colar de uma vez
# no SQL Editor do Supabase. Rode isto sempre que mexer em algum deles.
set -euo pipefail
AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SAIDA="$AQUI/00_tudo.sql"

cat > "$SAIDA" <<'CAB'
-- ===========================================================================
-- PediHub — INSTALAÇÃO COMPLETA
--
-- Cole ESTE arquivo inteiro no SQL Editor do Supabase e clique em Run.
--
-- É a junção, nesta ordem, de:
--   01_schema.sql      as tabelas
--   02_rls.sql         quem enxerga o quê
--   03_onboarding.sql  criar_salao(), o cadastro em uma transação
--   04_imagens.sql     as pastas de foto, uma por restaurante
--   05_agenda.sql      horarios_livres() e agendar(), o lado da cliente
--   06_vitrine.sql     vitrine(), e o catálogo fechado para quem não tem o link
--   07_plataforma.sql  o painel de quem é dono do PediHub
--   08_conta.sql       o perfil que nasce junto com a conta
--   09_cliente.sql     a cliente vê, cancela e entra na fila com um segredo
--   10_campanhas.sql   campanhas de WhatsApp: tabelas, RLS e a fila
--   11_equipe.sql      convite: dar login para recepção e profissional
--   12_relatorios.sql  faturamento, comissão e faltas por período
--   13_cobranca.sql    Pix e boleto pelo Mercado Pago, e a renovação
--   14_motor.sql       o motor da disponibilidade: uma regra, um lugar
--   15_comanda.sql     as travas do dinheiro: comanda, desconto e pagamento
--   16_comissao.sql    a comissão sai do navegador e passa a ser do banco
--   17_caixa.sql       o caixa do dia, a sangria, o suprimento e o estorno
--   18_painel.sql      o painel do dia: agenda, dinheiro, gaveta e quem vem
--   19_teto_online.sql o teto do link público, para telefone descartável
--                      não fechar o dia do restaurante
--   20_corrida.sql     bloqueio e atendimento param de passar juntos
--                      quando as duas transações abrem ao mesmo tempo
--   21_notificacoes.sql confirmação, lembrete e resumo do dia
--   22_cotas.sql       as cotas do plano e o consumo de mensagem
--   23_assinatura_cartao.sql  a assinatura no cartão, que renova sozinha
--   24_produtos.sql           os produtos que o restaurante vende
--   25_loja.sql               a loja na página da cliente
--   26_estoque.sql            a comanda dá baixa no estoque
--   27_pacotes.sql            pacotes de serviço, vinculados à cliente
--   28_sem_comanda.sql        o restaurante que trabalha sem comanda e sem caixa
--   29_confirmacao.sql        o restaurante confirma à mão, ou o link confirma só
--   30_painel.sql            os números que o dashboard desenha
--   31_dias_servico.sql      o serviço que só é feito em certos dias
--   32_produto_cadastro.sql  preço escondido, comissão por pessoa, histórico
--   33_preco_regras.sql      preço por vigência, dia da semana e horário
--   34_cupons.sql            cupons de desconto no agendamento e na loja
--   35_acesso.sql            quem lê o quê: catálogo só da equipe, ficha só pelo agendar()
--   36_excluir_conta.sql     o botão Excluir conta: a dona apaga o restaurante inteiro, na hora
--   37_pedidos.sql           o modo Pedidos: restaurante, cardápio, entrega e o andamento
--   38_suporte.sql           o modo suporte: a plataforma olha o painel do restaurante, e só edita liberando
--   39_teste_unico.sql       o teste grátis é um por pessoa: excluir e voltar não ganha mais 7 dias
--   40_saude.sql             o check-up do sistema: a fila do WhatsApp anda? (admin e UptimeRobot)
--   41_ficha_equipe.sql      só da equipe: o como fazer, os procedimentos e os lembretes sobre a cliente
--   42_travas.sql            o que a auditoria de segurança achou: status do restaurante e a linha do restaurante
--   43_pacote_agenda.sql     o pacote com agenda fixa (as semanas já marcadas) e o pagamento do pacote
--   44_pacote_comissao.sql   a comissão da sessão de pacote: proporcional, de quem atendeu, ao atender
--   45_pacote_mensagens.sql  as mensagens do pacote: aviso de renovação e lembrete do pagamento
--   46_adicionais.sql        os módulos adicionais (o Crediário): a mensalidade é plano + adicionais
--   47_crediario.sql         o Crediário: vender parcelado no fiado, as parcelas, o a receber
--   48_cadastro_link.sql     a cliente se cadastra pelo link, sem agendar, e ganha a ficha
--   49_remarcar.sql          o restaurante remarca um horário (move, mantendo pacote e serviços)
--   50_pacote_excluir.sql    excluir pacote: só sem cliente nele; com histórico, arquiva
--   51_google.sql            entrar com o Google: completar o cadastro (WhatsApp e aniversário)
--   52_mensagens_novas.sql   as mensagens do Crediário (franquia própria) e a de horário remarcado
--   53_pedidos_loja.sql      o pedido da loja gravado (cadastro antes) e a venda no painel, com crediário
--   54_sino.sql              o sino do painel: o que pede ação e os avisos do PediHub
--   55_relatorio_vendas.sql  a loja pelo link e os pacotes no Relatórios
--   56_conta_excluida.sql    a cliente excluiu a conta: a marca na ficha e o aviso no sino
--   57_plano_fechado.sql     a consulta do plano e do uso deixa de responder a quem é de fora
--   58_fuso.sql              o fuso do restaurante: escolher, e trocar sem mexer em nenhum horário marcado
--   64_so_restaurante.sql    no PediHub toda casa é restaurante (o tipo é travado no banco)
--   65_pedido_vira_venda.sql o pedido entregue vira venda: caixa, faturamento e relatórios
--   66_planos_pedihub.sql    os planos do PediHub: Grátis, Essencial e Profissional
--   67_complementos.sql      complementos e variações do cardápio: tamanho, borda, adicionais, meio a meio
--   68_cupom_no_pedido.sql   o cupom de desconto no pedido do restaurante, sobre o subtotal
--   69_esgotado.sql          marcar esgotado com um toque, por qualquer um da equipe
--   70_pedido_balcao.sql     o pedido lançado pela equipe (telefone e balcão), com o mesmo núcleo do link
--   71_mesas_entregadores_fidelidade.sql mesas com QR, entregadores e acerto, e fidelidade
--   72_debito_credito.sql     cartão de débito ou de crédito, separados
--   73_conta_da_mesa_garcom.sql conta da mesa (comanda aberta), garçom por item, fechar a conta
--   74_tempo_de_preparo.sql     tempo de preparo por prato, item pronto, aviso de atrasado
--   75_entregadores.sql         acerto do dinheiro, quanto o motoboy ganha, link do entregador
--   76_plano_a_venda.sql        plano desativado não se vende (Pix e cartão), só renova
--   77_garcom_sem_ficha.sql     garçom convidado sem ficha; aviso no celular só do pedido de fora
--   78_fidelidade_pelo_celular.sql  o mesmo celular, com ou sem +55, é a mesma cliente (fidelidade)
--   79_promocao.sql             preço de promoção no item: selo no link e o pedido cobra a promoção
--   80_avaliacoes.sql           avaliação do pedido: estrelas e comentário depois de entregue
--   81_pix_online.sql           Pix online no link, na conta do Mercado Pago do restaurante
--   82_cardapio_lista.sql       cardápio do link só em lista (sem fotos) e o número de cada item
--   83_segmento.sql             o tipo do estabelecimento no link (Lanchonete, Pizzaria…)
--   84_cliente_whatsapp.sql     o cliente é o WhatsApp (pedido da equipe) e o aniversário no pedido
--   85_endereco_estilo.sql      o destaque do endereço na capa (brilho, faixa, nenhum)
--   86_link_do_pedido.sql       o link do pedido, para a lanchonete mandar no WhatsApp
--   87_cliente_no_pedido.sql    o cliente já cadastrado no Novo pedido (pedidos e último endereço)
--   88_planos_por_porte.sql     os planos pelo porte: faixa de pedidos por mês, sem travar
--   89_dashboard_pedidos.sql    o Dashboard conta pedidos, e não agendamentos
--   90_gratis_no_total.sql      "4 itens grátis no total", somando os grupos de adicionais
--   91_gratis_e_quantidade.sql  "2x leite em pó" e os grátis que, passado o limite, cobram
--   92_detalhe_dos_gratis.sql   o que saiu grátis e o que foi cobrado, no pedido e no relatório
--   93_cancelamento.sql         cancelar com motivo, senha do gerente e registro de quem cancelou
--   94_detalhe_para_o_cliente.sql  o cliente vê o grátis e o cobrado no acompanhamento
--   95_relatorio_pedido_a_pedido.sql  o relatório pedido a pedido (filtrar e exportar) e o resumo de cada cliente
--   96_chamados.sql          o suporte por chamado: o restaurante abre no painel, a plataforma responde no admin
--   97_taxa_a_combinar.sql   bairro fora da lista: o cliente pede com a taxa a combinar e manda a localização
--   100_pix_recebido.sql     o Pix pela chave: a casa confere no banco e marca "Pix recebido"
--   101_whatsapp_loja.sql    o WhatsApp da lanchonete, conectado pela Meta: os avisos saem do número dela
--   102_whatsapp_completo.sql o aviso do WhatsApp da lanchonete com o pedido completo, e sem esperar a fila
--   59_push.sql              os avisos no celular (push): aparelhos, fila e gatilhos
--   60_dashboard.sql         o Ranking: clientes, profissionais, novas e recorrentes, visitas do link
--   61_teste_30_dias.sql     o teste grátis de 30 dias, com 2 profissionais
--   62_ficha_servico.sql     a ficha do serviço para a cliente: o que é, o que está incluso, dúvidas
--   63_duvidas_casa.sql      as dúvidas frequentes da casa, no botão Dúvidas do link
--
-- A ORDEM IMPORTA, e não é só arrumação: o 02 fecha o balcão que o Supabase
-- abre sozinho em toda tabela e vista nova, e só consegue fechar o que o 01
-- já criou. Rodar os arquivos avulsos e fora de ordem monta um banco
-- diferente deste. Na dúvida, cole este aqui inteiro.
--
-- Pode rodar mais de uma vez sem medo: tudo aqui é 'create if not exists',
-- 'create or replace' ou 'drop policy if exists' antes de criar.
--
-- Gerado por supabase/montar.sh — não edite à mão; edite os arquivos de origem.
--
-- Depois de rodar, cole tests/conferir_instalacao.sql para checar.
-- ===========================================================================

-- A TRAVA DOS ACENTOS. Aberto com a codificacao errada, este arquivo chega
-- ao banco com acento trocado em nome de plano, em mensagem de erro e em
-- texto que vai para a cliente. A letra entre aspas abaixo chega aqui como
-- dois caracteres, e esta checagem para TUDO antes de gravar qualquer coisa.
-- O aviso e escrito sem acento de proposito: ele precisa sair legivel
-- justamente quando os acentos chegaram trocados.
do $$
begin
  if encode(convert_to('ã', 'UTF8'), 'hex') <> 'c3a3' then
    raise exception 'PAREI SEM GRAVAR NADA: os acentos deste arquivo chegaram trocados (arquivo aberto com a codificacao errada). Abra o 00_tudo.sql pelo link do GitHub (raw), copie tudo e cole de novo.';
  end if;
end $$;

CAB

for f in 01_schema.sql 02_rls.sql 03_onboarding.sql 04_imagens.sql 05_agenda.sql 06_vitrine.sql 07_plataforma.sql 08_conta.sql 09_cliente.sql 10_campanhas.sql 11_equipe.sql 12_relatorios.sql 13_cobranca.sql 14_motor.sql 15_comanda.sql 16_comissao.sql 17_caixa.sql 18_painel.sql 19_teto_online.sql 20_corrida.sql 21_notificacoes.sql 22_cotas.sql 23_assinatura_cartao.sql 24_produtos.sql 25_loja.sql 26_estoque.sql 27_pacotes.sql 28_sem_comanda.sql 29_confirmacao.sql 30_painel.sql 31_dias_servico.sql 32_produto_cadastro.sql 33_preco_regras.sql 34_cupons.sql 35_acesso.sql 36_excluir_conta.sql 37_pedidos.sql 38_suporte.sql 39_teste_unico.sql 40_saude.sql 41_ficha_equipe.sql 42_travas.sql 43_pacote_agenda.sql 44_pacote_comissao.sql 45_pacote_mensagens.sql 46_adicionais.sql 47_crediario.sql 48_cadastro_link.sql 49_remarcar.sql 50_pacote_excluir.sql 51_google.sql 52_mensagens_novas.sql 53_pedidos_loja.sql 54_sino.sql 55_relatorio_vendas.sql 56_conta_excluida.sql 57_plano_fechado.sql 58_fuso.sql 59_push.sql 60_dashboard.sql 61_teste_30_dias.sql 62_ficha_servico.sql 63_duvidas_casa.sql 64_so_restaurante.sql 65_pedido_vira_venda.sql 66_planos_pedihub.sql 67_complementos.sql 68_cupom_no_pedido.sql 69_esgotado.sql 70_pedido_balcao.sql 71_mesas_entregadores_fidelidade.sql 72_debito_credito.sql 73_conta_da_mesa_garcom.sql 74_tempo_de_preparo.sql 75_entregadores.sql 76_plano_a_venda.sql 77_garcom_sem_ficha.sql 78_fidelidade_pelo_celular.sql 79_promocao.sql 80_avaliacoes.sql 81_pix_online.sql 82_cardapio_lista.sql 83_segmento.sql 84_cliente_whatsapp.sql 85_endereco_estilo.sql 86_link_do_pedido.sql 87_cliente_no_pedido.sql 88_planos_por_porte.sql 89_dashboard_pedidos.sql 90_gratis_no_total.sql 91_gratis_e_quantidade.sql 92_detalhe_dos_gratis.sql 93_cancelamento.sql 94_detalhe_para_o_cliente.sql 95_relatorio_pedido_a_pedido.sql 96_chamados.sql 97_taxa_a_combinar.sql 100_pix_recebido.sql 101_whatsapp_loja.sql 102_whatsapp_completo.sql; do
  {
    echo ''
    echo '-- ###########################################################################'
    echo "-- ## $f"
    echo '-- ###########################################################################'
    echo ''
    cat "$AQUI/$f"
  } >> "$SAIDA"
done
echo "00_tudo.sql: $(wc -l < "$SAIDA") linhas"
# E as duas metades, para o SQL Editor do Supabase (que recusa arquivo de mais
# de 1 MB). Ver montar-partes.sh.
bash "$AQUI/montar-partes.sh"
