# MobiPedidos — roadmap priorizado

Critério de ordem: primeiro o que impede vender com segurança, depois o que
faz a loja receber e não perder pedidos, depois o que faz o Free virar pago.
Cada item é um PR pequeno com teste; flags começam desligadas.

## Onda 0 — ligar a venda (dias)

Objetivo: primeiras lojas reais no Free e o Completo cobrando.

1. Revisar e mesclar a pilha da cobrança: #706 → status da assinatura → tela
   de plano; correção do limite do Free; correções da loja.
2. Renumerar a migration do #706 para depois do último trem.
3. Decidir o plano IA: voltar para `draft` até o módulo existir (recomendado).
4. Seguir o [go-live.md](go-live.md) até a etapa 7 (site no ar, pedidos
   online ligados) com uma loja piloto em modo de teste e depois real.
5. Conferir o rate limit da edge com tráfego real (gap de `cf-connecting-ip`).

Pronto quando: loja piloto recebe pedido real pelo link, confirma na fila e
na cozinha, e o dono assina o Completo com PIX de verdade e vê o plano ligar.

## Onda 1 — não perder pedido (2–4 semanas)

1. Alerta sonoro contínuo para pedido novo + notificação do navegador.
2. Impressão do pedido (cozinha/entrega) pelo navegador, automática ao
   confirmar, com layout para impressora térmica 58/80 mm.
3. Checklist "loja pronta" no painel (cardápio publicado, horário, zona,
   pagamento) e aviso de "por que a loja está fechada".
4. QR Code e link prontos para divulgar (PNG/PDF para mesa e embalagem).
5. Aviso de limite do Free aos 80% e 100% (painel + e-mail pela EVA).
6. Carrinho do cliente salvo no navegador por loja.
7. `min_order_cents` nas zonas da vitrine.

Pronto quando: um pedido novo não fica mais de 2 minutos sem ação em loja
aberta (medir tempo novo → confirmado).

## Onda 2 — cliente volta (1–2 meses)

1. **PIX no checkout** pelo Asaas da loja (subconta) ou link de pagamento;
   pedido só vai para a cozinha depois do pagamento confirmado (opção da loja).
2. **Avisos ao cliente pelo WhatsApp** usando a infraestrutura da EVA
   (pedido recebido, confirmado, saiu para entrega), atrás de flag e com
   opt-in do cliente no checkout.
3. Fotos de produto (Storage da EVA, com limite de tamanho).
4. Histórico e relatório simples (pedidos, ticket médio, horários de pico,
   produtos mais vendidos).
5. Cupom de desconto e "repetir último pedido" pelo telefone.

Pronto quando: lojas pagantes usam o PIX online em mais da metade dos pedidos.

## Onda 3 — plano IA e escala (2–3 meses)

1. **Módulo IA de pedidos pelo WhatsApp:** o agente da EVA lê o cardápio
   publicado da loja, monta o carrinho por conversa, confirma o resumo com o
   cliente e cria o pedido pela mesma RPC do checkout (mesmas regras de preço,
   zona, mínimo e limite). Humano assume com um clique. Só então reabrir a
   venda do plano IA.
2. Cobrança: upgrade/downgrade com troca de valor no Asaas, carência no
   atraso, worker que repete o cancelamento pendente, lançamento no razão,
   comissão do vendedor e BI da EVA.
3. Cadastro self-service pelo site (cria a empresa e a loja na EVA no Free).
4. Integração com iFood na mesma fila (receber pedidos e status).
5. Nota fiscal (NFC-e) por integração.
6. Comanda de mesa (salão) no PDV.

## O que não fazer agora

- Marketplace próprio (competir com o iFood em descoberta).
- App nativo: o site responsivo cobre cliente e lojista.
- Reaproveitar o projeto Supabase antigo ou a Vercel: tudo roda na EVA e na VPS.
