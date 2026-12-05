---
titulo: Jornada do cliente
resumo: Do primeiro contato ao pagamento e à consulta, passo a passo, com quem faz cada coisa.
icone: route
---

# Jornada do cliente

Esta é a vida de um cliente da MobiMedical, do lead ao pagamento. Ela mostra **quem age em cada passo** (a IA, o cliente, o vendedor, um robô do sistema ou um fornecedor) e onde as coisas costumam travar.

## Linha do tempo: pessoa física

```jornada
Lead chega | Campanha, formulário ou indicação | O contato entra no CRM. Se veio de campanha, a mensagem sempre traz "responda SAIR" para quem não quer mais receber.
IA conversa | EVA (IA) no WhatsApp | O agente receptivo (hoje o SPIN, no chip01) explica o produto, tira dúvidas e oferece a consulta grátis. Os preços vêm do catálogo, nunca do texto do agente.
Consulta grátis | Cliente + LSX | O cliente experimenta uma consulta de teste (1 por CPF). A LSX marca o usuário como `usuario_teste`.
Entra no portal | Cliente | Vai a `app.mobimedical.com.br`, entra com o **CPF** e um código que chega pelo WhatsApp (OTP), e cria um PIN.
Aceita os termos | Cliente | Aceita os Termos de Uso v3 e a Política de Privacidade. Sem aceite, nada é cobrado.
Escolhe e paga | Cliente + Asaas | Escolhe o plano na aba **Financeiro** e paga o PIX, dentro do portal ou pelo link de cobrança que o vendedor manda pelo WhatsApp (a cobrança padrão, com o valor do sistema).
Pagamento confirmado | Robô (asaas-webhook + inbox worker) | O Asaas avisa a EVA; o robô concilia o pagamento com a parcela. Contrato ativo, fidelidade de 12 meses começa.
Ativação na clínica | Robô + LSX | A EVA marca **PAGANTE** e ativa o paciente na LSX (`usuario_pagante`). O PA por vídeo fica disponível.
Dependentes | Cliente | O titular inclui os dependentes pelo CPF, até o número de vidas do plano.
Todo mês | Asaas + robô | Nova cobrança PIX. Pagou: segue. Não pagou: fica **INADIMPLENTE** por 10 dias de carência (com acesso). No 11º dia vira **SUSPENSO**, e o acesso é cortado até pagar; a fidelidade continua contando.
```

```mermaid
flowchart TD
  A([Lead chega]) --> B[IA conversa no WhatsApp]
  B --> C{IA consegue fechar?}
  C -- "sim: PF ou 1 a 4 vidas" --> D[Cliente entra no portal com CPF]
  C -- "não: 5+ vidas ou pede pessoa" --> H[Franquia em rodízio]
  D --> E[Aceita Termos e Política]
  E --> F[Paga o PIX na aba Financeiro]
  F --> G[Asaas confirma por webhook]
  G --> I[PAGANTE e fidelidade começa]
  I --> J[Ativa o paciente na LSX]
  J --> K([Consulta por vídeo])
```

> [!ATENCAO]
> **O cliente só vê o plano ou a proposta se entrar com o mesmo CPF** que foi cadastrado. CPF já usado em outra conta é a causa mais comum de "não consigo entrar". Nada é ativado na LSX antes do pagamento confirmado.

## Linha do tempo: empresa com 5 vidas ou mais

```jornada
IA transfere | EVA (IA) | A IA percebe 5+ vidas, um pedido de pessoa ou um impasse e transfere (`TRANSFER_LEAD`). A partir daí ela **para de responder** essa conversa.
Rodízio | Sistema | Primeiro escolhe uma franquia **liberada para vender**, depois um vendedor ativo e disponível dela.
Vendedor assume | Vendedor da franquia | Vê o lead em **Meu Dia**, lê a conversa da IA e responde pelo **Inbox**. Coleta CNPJ, razão social e CPF do responsável.
Proposta | Vendedor | Monta a proposta na aba Venda do lead. O sistema calcula o preço; o vendedor não digita valor. Ao enviar, a proposta é liberada no portal e vale **7 dias**.
Aceite de faturamento | Responsável da empresa | Entra no portal com o CPF, aceita os Termos e dá o aceite de faturamento (uma única vez).
1ª fatura | Robô (eva_finance_postpaid_invoices_issue) | Contrato ativo; 1ª fatura proporcional aos dias, vence no 5º dia útil do mês seguinte.
Vidas | Responsável | Cadastra as vidas no portal, CPF por CPF, até o número contratado. Cada vida ativa na LSX ao entrar.
Comissão | Sistema | A comissão do vendedor começa a contar quando a **1ª fatura é paga**.
```

```mermaid
flowchart TD
  A([IA não fecha]) --> B[Rodízio: franquia liberada]
  B --> C[Vendedor ativo e disponível]
  C --> D[Vendedor responde pelo Inbox]
  D --> E[Proposta calculada pelo sistema]
  E --> F[Liberada no portal por 7 dias]
  F --> G{Quantas vidas?}
  G -- "1 a 4" --> H[Aceita e paga PIX]
  G -- "5 ou mais" --> I[Aceite de faturamento]
  I --> J[1ª fatura no 5º dia útil]
  H --> K([Contrato ativo])
  J --> K
```

Estados da proposta em **Minhas vendas**: Rascunho → Enviada → Aceita (aguardando PIX ou aceite) → Paga/ativa. Também podem ficar **Vencida** (7 dias) ou **Cancelada**. Cada lead tem uma proposta aberta por vez.

## O caminho do dinheiro (Asaas → EVA → LSX)

```mermaid
flowchart LR
  P([Portal]) -- "pede o PIX" --> E[EVA]
  E -- cria cobrança --> A[Asaas]
  A -- "QR Code" --> P
  A -- webhook pago --> W[asaas-webhook]
  W --> R[inbox worker concilia]
  R --> T[Contrato ativo e PAGANTE]
  T --> L([LSX ativa o paciente])
```

- Se a LSX recusar uma suspensão ou inativação (erro 403), a conciliação fica **UNKNOWN** e vira pendência para uma pessoa revisar (`eva_data_quality_issues`).
- Pagamento que chega **depois** de um cancelamento não libera acesso e vira pendência de reembolso da diretoria.

## Cancelamento, do lado do cliente

```mermaid
flowchart TD
  A([Cliente quer cancelar]) --> B{Dentro de 7 dias e PF?}
  B -- sim --> C[Desistência sem multa]
  C --> D[Acesso termina na hora]
  D --> E([Financeiro devolve no Asaas])
  B -- não --> F{Fidelidade acabou?}
  F -- sim --> G[Cancela sem multa]
  F -- não --> H[Multa: 30% dos meses que faltam]
  H --> I[PIX da multa em 5 dias úteis]
  G --> J([Acesso segue até o fim do ciclo pago, depois CANCELADO])
  I --> J
```

Regras completas: [MobiMedical](mobimedical.md). Visão do WhatsApp: [WhatsApp e chips](whatsapp-e-chips.md).
