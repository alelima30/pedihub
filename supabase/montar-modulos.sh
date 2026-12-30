#!/usr/bin/env bash
# ===========================================================================
# Gera supabase/98_modulos.sql — campanhas e convite de equipe,
# SEM UM COMENTÁRIO
#
# ── POR QUE NÃO MANDAR O 00_tudo.sql ───────────────────────────────────────
# Ele tem 170 KB. Copiado no celular, ou por seleção de mouse, as quebras de
# linha às vezes se perdem — e aí cada `--` engole o resto da linha. Quase
# nada é executado, e o editor do Supabase responde "Success. No rows
# returned", que é verdade: um arquivo inteiramente comentado de fato não faz
# nada. Já aconteceu neste projeto, com o conferidor acusando função FALTA
# depois de um "Success".
#
# Este arquivo é imune: nenhum comentário, nem `--` nem `/* */`. Colado numa
# linha só, roda igual — e o tests/rodar.sh cola das duas formas.
#
# É gerado dos MESMOS arquivos-fonte, nunca escrito à mão.
# ===========================================================================
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
python3 - <<'PY'
import re

def limpar(sql):
    sql = re.sub(r'/\*.*?\*/', '', sql, flags=re.S)
    fora = []
    for linha in sql.split('\n'):
        c = linha.find('--')
        if c >= 0: linha = linha[:c]
        if linha.strip(): fora.append(linha.rstrip())
    return '\n'.join(fora)

def recortar(fonte, cabeca):
    i = fonte.index(cabeca)
    return fonte[i:fonte.index('$$;', i) + 3]

rls = open('supabase/02_rls.sql', encoding='utf-8').read()

# Os quatro auxiliares de permissão, com o `coalesce` que impede o NULL.
#
# `papel_no_salao()` é NULL para quem não tem vínculo, e `NULL in (...)` é
# NULL. Dentro de uma policy isso barra igual — policy só deixa passar TRUE.
# Dentro de `if not e_gestor(x) then raise`, NÃO: `not NULL` é NULL, o `if`
# não dispara, e a função segue como se a permissão existisse.
#
# As funções do 10_campanhas.sql conferem permissão exatamente assim. Sem
# estes quatro aqui, o módulo instala com um buraco de autorização.
auxiliares = [
    recortar(rls, 'create or replace function public.tem_acesso('),
    recortar(rls, 'create or replace function public.e_equipe('),
    recortar(rls, 'create or replace function public.e_gestor('),
    recortar(rls, 'create or replace function public.ve_agenda_toda('),
]

partes = [limpar(a) for a in auxiliares]

# ⚠ O GATILHO QUE NUMERA A COMANDA, E O REVOKE QUE SÓ É SEGURO COM ELE.
#
# `comanda_numera` era o ÚNICO gatilho do projeto sem `security definer`, e por
# isso rodava como QUEM FEZ a operação — exigindo que a própria dona do restaurante
# tivesse permissão de executar `proximo_numero`.
#
# Isso importa porque `proximo_numero` ESCREVE e não confere nada: aberta ao
# `anon`, deixava qualquer um inflar a numeração de comanda de qualquer restaurante.
# Medido: três chamadas anônimas levaram o contador de 1 para 3.
#
# Os dois têm que viajar JUNTOS e NESTA ORDEM. Revogar sem o definer quebra
# abrir comanda na hora — foi o que aconteceu, em produção, quando mandei o
# revoke sozinho.
#
# E entram aqui, e não só no 01_schema.sql, porque o `atualizar.test.sh`
# mostrou que o conserto chegava apenas a quem instala do zero: quem atualiza
# cola o 98_modulos.sql, e ficaria com o gatilho velho e a função aberta.
schema = open('supabase/01_schema.sql', encoding='utf-8').read()
partes.append(limpar(recortar(
    schema, 'create or replace function public.comanda_numera()')))
partes.append('revoke all on function public.proximo_numero(uuid, text)\n'
              '  from public, anon, authenticated;')

# ⚠ O 06_vitrine.sql pega carona aqui, e ele NÃO é um módulo.
#
# É a função que a página da cliente chama para saber tudo sobre o restaurante, e
# ela mora nos arquivos de base — que só chegam ao banco de produção pelo
# 00_tudo.sql, de 170 KB, que ninguém cola por vontade própria.
#
# O efeito de deixá-la de fora é silencioso e desanimador: o dono escolhe um
# ajuste novo em Aparência, o painel grava, a prévia obedece, e a página da
# cliente continua igual. Aconteceu com `cartoes`, e vai acontecer com o
# próximo ajuste que nascer.
#
# `create or replace function` — colar por cima é seguro, e colar duas vezes
# dá no mesmo.
partes.append(limpar(open('supabase/06_vitrine.sql', encoding='utf-8').read()))

# ⚠ E A `horarios_livres` NÃO PRECISA DE LINHA PRÓPRIA AQUI.
#
# Cheguei a escrever uma, recortando-a do 05_agenda.sql, e era errado duas
# vezes: o 14_motor.sql reescreve essa função por cima — a do 05 é MORTA numa
# instalação completa — e o 14 inteiro já viaja neste arquivo, algumas linhas
# abaixo. O recorte era redundante e levava a versão velha.
#
# Fica registrado porque o engano custou caro: escrevi a antecedência mínima
# no 05, instalei, e a agenda ignorou. As duas funções compilavam, as duas
# existiam, e a de número maior era a que valia. Nada avisa.
#
# Regra que ficou: antes de mexer numa função, confira em QUANTOS módulos ela
# é definida. `grep -c "create or replace function public.NOME"` no 00_tudo.sql
# responde em um segundo.

partes.append(limpar(open('supabase/10_campanhas.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/11_equipe.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/12_relatorios.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/13_cobranca.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/14_motor.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/15_comanda.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/16_comissao.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/17_caixa.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/18_painel.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/19_teto_online.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/20_corrida.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/21_notificacoes.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/22_cotas.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/23_assinatura_cartao.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/24_produtos.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/25_loja.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/26_estoque.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/27_pacotes.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/28_sem_comanda.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/29_confirmacao.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/30_painel.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/31_dias_servico.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/32_produto_cadastro.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/33_preco_regras.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/34_cupons.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/35_acesso.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/36_excluir_conta.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/37_pedidos.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/38_suporte.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/39_teste_unico.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/40_saude.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/41_ficha_equipe.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/42_travas.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/43_pacote_agenda.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/44_pacote_comissao.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/45_pacote_mensagens.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/46_adicionais.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/47_crediario.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/48_cadastro_link.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/49_remarcar.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/50_pacote_excluir.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/51_google.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/52_mensagens_novas.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/53_pedidos_loja.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/54_sino.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/55_relatorio_vendas.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/56_conta_excluida.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/57_plano_fechado.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/58_fuso.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/59_push.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/60_dashboard.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/61_teste_30_dias.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/62_ficha_servico.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/63_duvidas_casa.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/64_so_restaurante.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/65_pedido_vira_venda.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/66_planos_pedihub.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/67_complementos.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/68_cupom_no_pedido.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/69_esgotado.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/70_pedido_balcao.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/71_mesas_entregadores_fidelidade.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/72_debito_credito.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/73_conta_da_mesa_garcom.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/74_tempo_de_preparo.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/75_entregadores.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/76_plano_a_venda.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/77_garcom_sem_ficha.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/78_fidelidade_pelo_celular.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/79_promocao.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/80_avaliacoes.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/81_pix_online.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/82_cardapio_lista.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/83_segmento.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/84_cliente_whatsapp.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/85_endereco_estilo.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/86_link_do_pedido.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/87_cliente_no_pedido.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/88_planos_por_porte.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/89_dashboard_pedidos.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/90_gratis_no_total.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/91_gratis_e_quantidade.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/92_detalhe_dos_gratis.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/93_cancelamento.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/94_detalhe_para_o_cliente.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/95_relatorio_pedido_a_pedido.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/96_chamados.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/97_taxa_a_combinar.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/100_pix_recebido.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/101_whatsapp_loja.sql', encoding='utf-8').read()))
partes.append(limpar(open('supabase/102_whatsapp_completo.sql', encoding='utf-8').read()))

# ⚠ E O 09_cliente.sql POR ÚLTIMO, porque é dele o `agendar()` que vale.
#
# Ele não é módulo numerado como os de cima, e estava DE FORA deste arquivo.
# Enquanto o `agendar()` não mudava, a ausência não custava nada. Passou a
# custar no dia em que o desconto do pacote entrou nele: quem atualizasse
# colando o 98 ganharia as tabelas de pacote, a tela, o vínculo da cliente —
# e o atendimento continuaria saindo pelo preço cheio.
#
# Por último de propósito: o 05_agenda.sql também define um `agendar()`, e
# quem vale é o que chega depois. Aqui o 05 nem entra, mas a ordem fica certa
# por construção em vez de por sorte.
partes.append(limpar(open('supabase/09_cliente.sql', encoding='utf-8').read()))

saida = '\n\n'.join(partes) + '\n'
assert '--' not in saida, 'sobrou comentário: o arquivo perde a imunidade'
open('supabase/98_modulos.sql', 'w', encoding='utf-8').write(saida)
print('supabase/98_modulos.sql —', saida.count('\n'), 'linhas')
PY
