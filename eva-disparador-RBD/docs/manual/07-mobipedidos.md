---
titulo: MobiPedidos
resumo: Cardápio digital e pedidos para restaurantes: planos, limite do Free e o que falta para vender.
icone: utensils
---

# MobiPedidos

O MobiPedidos é o **cardápio digital, loja online e PDV** para restaurantes (no CRM antigo aparecia como "Cardápio Digital"; o código antigo `CARDAPIO_DIGITAL` é tratado como apelido de `MOBIPEDIDOS`). O site do restaurante fica no repositório `pedidosfreemobi`; pedidos, lojas e planos ficam no banco da EVA, no schema `pedidos`.

## Planos (aprovados pelo dono em 23/10/2026)

| Plano        | Preço/mês | O que inclui                                  |
| ------------ | --------- | --------------------------------------------- |
| **Free**     | R$ 0,00   | Todos os recursos, até **50 pedidos por mês** |
| **Completo** | R$ 99,90  | Sem limite de pedidos                         |
| **IA**       | R$ 199,00 | Completo + IA que capta pedidos pelo WhatsApp |

Fonte: migration `20261023152100_eva_mobipedidos_plans_approved.sql`.

- **Sem fidelidade e sem multa** (`fidelity_months = 0`).
- **Sem adesão**: a primeira cobrança é a mensalidade (mesma regra da MobiMedical).
- Cobrança mensal.
- A IA de pedidos pelo WhatsApp ainda **não existe**: a chave `whatsapp_ai_orders` segue desligada.

> [!PENDENTE]
> Confirmar as premissas assumidas no limite do Free: **adesão zero**, 50 pedidos/mês, pedidos do **PDV contam**, pedidos de teste não contam, e o mês é contado no **fuso da loja**.

## Como o limite do Free funciona

Um gatilho no banco (`pedidos_private.mobipedidos_orders_plan_limit`, migration `20261023152200`) conta os pedidos do mês antes de gravar um novo. Ao chegar no limite, o pedido é **recusado** com o código `MP-ORDER-402-PLAN_LIMIT`, e a função `pedidos-order-core` responde HTTP 402. Vale para loja online e PDV. Dois pedidos ao mesmo tempo não furam o limite (trava por loja).

```mermaid
flowchart TD
  A([Cliente faz um pedido]) --> B{Plano tem limite?}
  B -- não --> OK([Pedido gravado])
  B -- sim --> C{Pedidos do mês < limite?}
  C -- sim --> OK
  C -- não --> R[Recusado: MP-ORDER-402]
  R --> U([Loja vê o aviso de limite do plano])
```

> [!ATENCAO]
> Loja sem plano válido fica com **limite zero** (nenhum pedido), nunca ilimitada. É de propósito: na dúvida, o sistema não dá de graça.

## Quando a mudança no cardápio aparece para o cliente

O cardápio público (a página da loja) é servido com **cache de 30 segundos**: o navegador do cliente guarda a última versão por 30 s e, por mais 60 s, ainda pode mostrar essa cópia enquanto busca a nova por trás. Para o lojista, isso quer dizer que preço, foto, produto esgotado, horário ou "aberto/fechado" mudados no painel aparecem para quem já está com a loja aberta **em até cerca de 1 minuto** (no pior caso, 1,5 min). Não há risco de vender pelo preço antigo: no fechamento do pedido o servidor confere de novo preço, disponibilidade, horário e entrega, e, se o cardápio tiver mudado, o pedido é recusado e a página busca o cardápio novo na hora. O PDV sempre busca a versão nova, e depois de salvar o perfil a loja aberta no mesmo navegador também. Só a vitrine tem cache: carrinho, pedido, acompanhamento, Pix e painel continuam sempre ao vivo.

## O que falta para vender

Aprovar os planos **não liga a venda**. Venda, cobrança e comissão do produto continuam desligadas em `public.eva_products`. O caminho para ligar, na ordem:

1. DNS do site (`pedidos.yattatecnologia.com`) apontando para a VPS.
2. Publicar o site na VPS (workflow próprio `deploy-mobipedidos-web.yml`, PR #700).
3. Ajustes no Supabase da EVA: endereços permitidos, schema `pedidos` exposto e `EVA_PEDIDOS_ORDER_CORE_ENABLED=true`.
4. Cobrança paga: PR #706 (checkout PIX do produto) mesclado e publicado num release próprio.
5. Ligar a venda no banco e autorizar o checkout do produto na empresa do Asaas.

> [!PENDENTE]
> **Ligar a venda do MobiPedidos** (passos 1 a 5 acima). São efeitos externos: DNS, secrets, cobrança. Cada um espera o "sim" do dono. Roteiro completo nas notas da sessão MobiPedidos e no PR #706.

> [!PENDENTE]
> A venda abaixo está pronta no código e **desligada**. Nada cobra, lança ou cria loja até o dono ligar.

## Como a venda funciona

1. O vendedor gera o **link de venda** em **Gestão MobiPedidos → Assinaturas**. O link vale 7 dias e prende o plano e o vendedor. Com o autoatendimento ligado, `/contratar` também vende sem vendedor, e aí não há comissão.
2. O cliente abre `/contratar`, preenche os dados, aceita os termos e recebe o **Pix recorrente**. A EVA guarda a versão dos termos aceita.
3. Sem pagamento em 7 dias, a venda vence e a cobrança aberta é cancelada.
4. Depois do `PAYMENT_RECEIVED`, o worker cria o usuário e a **loja nasce sozinha**, já com o plano pago. O cliente cria a senha pela própria página.
5. Se o e-mail já tiver conta na EVA, a loja **não** é criada: a venda fica com falha e abre alerta `cobranca_travada`. Uma pessoa resolve. Dar a loja a uma conta existente só porque alguém digitou o e-mail seria entregar acesso a quem não pediu. A assinatura vai para cancelamento, a venda fica fora do MRR e do lançamento, e o alerta `venda_produto_estorno_humano` pede o estorno a uma pessoa: o sistema não estorna sozinho. Enquanto o worker não pegou o cancelamento, a Diretoria pode reprocessar com outro e-mail (`eva_mobipedidos_sale_reprocess`, sem tela por enquanto). Depois disso, o caminho é estorno e venda nova.

## Regras comerciais

| Regra                  | Como está hoje                                                           | Onde muda                               |
| ---------------------- | ------------------------------------------------------------------------ | --------------------------------------- |
| **Fidelidade e multa** | Não há (`fidelity_months = 0`), aprovado em 23/10                        | `public.eva_product_plans`              |
| **Adesão**             | Não há                                                                   | `public.eva_product_plans`              |
| **Troca de plano**     | Vale na próxima cobrança, sem pro-rata. Só com a mensalidade em dia      | Regra assumida, a confirmar             |
| **Voltar ao Free**     | É cancelar. A loja volta ao Free na hora                                 | `eva_product_checkout_cancel`           |
| **Carência no atraso** | 0 dias: o atraso volta ao Free. Quem nunca pagou não tem carência        | `graceDays` na flag, de 0 a 30          |
| **Termos**             | Sem termos publicados, a venda fica fechada                              | `termsVersion` e `termsUrl` na flag     |
| **Arrependimento**     | Não definido                                                             | Decisão do dono e texto do jurídico     |
| **Reajuste**           | Não definido                                                             | Decisão do dono e texto do jurídico     |
| **Comissão**           | Desligada: com `commission_enabled` falso, o contrato nasce sem vendedor | `public.eva_products` e regra a definir |

A flag é `pedidos_private.runtime_flags`, chave `eva_mobipedidos_commercial`.

> [!PENDENTE]
> Decisões do dono antes de ligar: dias de **carência**, **arrependimento**, **reajuste**, texto dos **termos** e regra de **comissão**. O motor de comissão não olha o produto: ligar `commission_enabled` hoje paga pela regra da MobiMedical.

## Financeiro e BI

Com a flag `eva_mobipedidos_finance_posting` ligada, cada mensalidade recebida vira contrato do produto, parcela, pagamento e recebível, com imposto e taxa do provedor. Estorno e chargeback revertem o lançamento. Mensalidades recebidas antes de ligar entram na rodada seguinte do worker.

Só entra a mensalidade paga à Yatta. **GMV do restaurante não é receita da Yatta** e não passa por aqui. Se quem recebe for outro CNPJ, nada é lançado e abre alerta.

## Ligar a venda

Cada passo é efeito externo e espera o "sim" do dono:

1. Publicar os termos e preencher `termsVersion`, `termsUrl` e `graceDays`.
2. Ligar `eva_paid_checkout` e `eva_mobipedidos_commercial`.
3. Definir `EVA_MOBIPEDIDOS_SALE_ENABLED=true` nos secrets das edges.
4. Definir `VITE_MOBIPEDIDOS_SALES_URL=https://pedidos.yattatecnologia.com/contratar` no site.
5. Ligar `eva_mobipedidos_finance_posting` quando o financeiro aprovar.

- O Supabase antigo do FreeMobi (`dxjdkzkxogwycvsicigm`) só tinha dados de teste (confirmado pelo dono em 23/10): nada a migrar. O site começa limpo no banco da EVA.
