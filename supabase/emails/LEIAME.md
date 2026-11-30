# Modelos de e-mail do PediHub

Os e-mails que o Supabase manda (pelo Resend, com o remetente
`contato@pedihubgestao.com.br`). Sem estes modelos eles saem em inglês.

Onde colar: Supabase → projeto do PediHub → **Authentication → Emails →
Templates**. Em cada modelo, troque o **Subject** e cole o arquivo inteiro no
**Message body**. Depois, **Save**.

| Modelo no Supabase | Subject | Arquivo |
|---|---|---|
| Reset password | `Redefinir sua senha do PediHub` | `redefinir-senha.html` |
| Confirm signup | `Confirme seu e-mail no PediHub` | `confirmar-cadastro.html` |

O `{{ .ConfirmationURL }}` é o link do Supabase: ele confere o pedido e manda a
pessoa para o `redirect_to` que o `dados.js` pede (a `nova-senha.html`, no caso
da senha). Por isso a lista de **Redirect URLs** (Authentication → URL
Configuration) precisa ter `https://pedihubgestao.com.br/**`.

Hoje o cadastro entra sem confirmar e-mail (confirmação automática ligada), então
na prática quem chega é o "Reset password". O de confirmação fica pronto para o
dia em que ela for ligada.
