# MobiPedidos: runbook da loja piloto

Roteiro para a primeira loja receber um pedido real. Vale depois das etapas 1 a 6 de
[go-live.md](go-live.md). Tudo aqui é efeito em produção: só o dono executa ou autoriza, passo a
passo. Produção é só forward-fix.

Fica desligado neste roteiro: Pix do consumidor, Open Delivery, canais externos e venda paga. A
loja piloto recebe pedido com pagamento na entrega ou no balcão.

## 1. Antes de começar

- [ ] Termos e Privacidade publicados.
- [ ] Canal de suporte definido, com uma pessoa responsável no dia do teste.
- [ ] Loja piloto escolhida, com dono cadastrado como usuário ativo da EVA.
- [ ] Migrations `20261110170000` a `20261110170500` aplicadas pelo release, nesta ordem. A primeira
      grava as capabilities antes de a segunda ligar o gate.
- [ ] Bucket `store-media` existe no Storage e é público.
- [ ] O segredo `mobipedidos_tracking_token_hmac` existe no Vault:

```sql
select count(*) from vault.secrets where name = 'mobipedidos_tracking_token_hmac'; -- 1
```

- [ ] Todas as lojas têm as quatro capabilities:

```sql
select count(*) from pedidos.entitlement_cache
where product_code = 'MOBIPEDIDOS'
  and not capabilities @> '{"mobipedidos.pdv": true, "mobipedidos.cashier": true, "mobipedidos.kds": true, "mobipedidos.dispatch": true}'::jsonb; -- 0
```

## 2. Criar a loja

1. Provisionar com `pedidos.mobipedidos_apply_eva_provision` (service_role), como faz
   `scripts/homolog/sql/50_mobipedidos.sql`. O comando é idempotente pelo `request_id`.
2. Guardar `restaurant_id` e `slug` do recibo.
3. Conferir que a loja nasceu no Free, com limite de 50 pedidos e as quatro capabilities.

## 3. Configurar a loja, como lojista

Entrar em `https://pedidos.yattatecnologia.com` com o usuário do dono.

- [ ] Perfil: logo, capa, descrição e WhatsApp. A foto sobe e aparece na vitrine.
- [ ] Cardápio publicado, com pelo menos dois produtos e um adicional.
- [ ] Horário de funcionamento cobrindo o momento do teste.
- [ ] Zona de entrega com os CEPs da região e taxa.
- [ ] Formas de pagamento: dinheiro e cartão na entrega. Sem `online`.
- [ ] Equipe: um operador e um usuário de cozinha.
- [ ] `test_mode` ligado em `store_settings.config`.

## 4. Ligar pedidos

- [ ] `EVA_PEDIDOS_ORDER_CORE_ENABLED=true` na edge `pedidos-order-core`.
- [ ] A vitrine da loja abre e mostra `accepting_orders = true`.

## 5. Pedido de teste

Com `test_mode` ligado, fazer um pedido de entrega e um de retirada.

| Passo              | Conferir                                                |
| ------------------ | ------------------------------------------------------- |
| Vitrine e carrinho | preço e taxa iguais aos cadastrados                     |
| Checkout           | recibo com número do pedido e link de rastreio          |
| Repetir o envio    | mesmo pedido e mesmo token, sem duplicar                |
| Fila               | pedido aparece sem recarregar a tela                    |
| Cozinha (KDS)      | abre e avança o ticket, sem "Recurso fora do seu plano" |
| Entrega            | atribuir entregador e concluir                          |
| PDV e caixa        | abrir caixa, vender, fechar caixa                       |
| Rastreio           | status acompanha e o botão de WhatsApp aparece          |
| Relatórios         | pedido de teste fica fora dos números                   |

Conferir que o recibo não guarda o token:

```sql
select count(*) from pedidos_private.command_idempotency where response_body ? 'tracking_token'; -- 0
```

## 6. Pedido real

- [ ] Desligar `test_mode`.
- [ ] Fazer um pedido real pelo celular, em rede móvel, e levar até entregue.
- [ ] Relatórios: pedido entra em resumo, série, mais vendidos e histórico.
- [ ] Backoffice `/mobipedidos`: loja e pedido aparecem em Lojas e Visão geral.
- [ ] `mobipedidos_plan_usage`: `orders_used` subiu 1.
- [ ] Recusar um pedido antes de confirmar: `orders_used` volta.

## 7. Conferir a edge

- [ ] Log de `pedidos-order-core`: o rate limit separa clientes por IP. Se tudo cair em
      `checkout:unknown`, o `cf-connecting-ip` não está chegando e o limite vira um balde único.
- [ ] Sem erro 5xx no período do teste.

## 8. Encerrar

- [ ] Gravar o receipt: data, loja, `order_number` dos pedidos, quem executou e o resultado de cada
      item. Registrar no ÉDEN.
- [ ] Só depois do receipt abrir venda para outras lojas.

## Se der errado

| Sintoma                                          | Ação                                                                       |
| ------------------------------------------------ | -------------------------------------------------------------------------- |
| Pedidos com erro                                 | `EVA_PEDIDOS_ORDER_CORE_ENABLED=false`. A vitrine responde 503             |
| Tela de cozinha, PDV, caixa ou entrega bloqueada | conferir as capabilities da loja (seção 1)                                 |
| Checkout responde `MP-ORDER-503-UNAVAILABLE`     | conferir o segredo no Vault (seção 1)                                      |
| Foto não sobe                                    | conferir bucket `store-media` e papel do usuário: só dono, admin e gerente |
| `MP-ORDER-402-PLAN_LIMIT` antes do esperado      | ler `mobipedidos_plan_usage` e os pedidos do mês                           |
| Site com defeito                                 | publicar novo SHA corrigido pelo mesmo workflow, sem voltar SHA            |

## Antes de ligar Pix, Open Delivery ou canais

Esses roteiros ficam nas janelas J3 e J4 do plano. O Pix depende do worker de expiração:
sem ele, a cobrança vencida para de contar no limite, mas o pedido não é cancelado.
