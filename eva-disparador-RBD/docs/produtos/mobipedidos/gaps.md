# MobiPedidos — gaps

Levantamento de 23/10/2026. Severidade: **A** impede vender ou causa prejuízo,
**M** atrapalha o uso ou a operação, **B** melhoria.

## Corrigidos nesta entrega (PRs abertos, sem merge)

| Sev. | Problema                                                                                                                                       | Correção                                                                                                                                                                                          |
| ---- | ---------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A    | Limite do Free contava pedidos cancelados: 50 pedidos falsos no checkout anônimo bloqueavam a loja até o mês virar                             | EVA #715, migration `20261023191000_eva_pedidos_plan_limit_cancelled` + pgTAP `pedidos_plan_limit_cancelled`: recusado antes de confirmar não conta; cancelado depois de confirmar segue contando |
| A    | Carrinho preso depois de publicar o cardápio (ids novos → `MP-ORDER-422-UNAVAILABLE` para sempre; no PDV virava laço)                          | pedidosfreemobi#34: `reconcileCartLines` move as linhas por id/nome e remove o que saiu do cardápio                                                                                               |
| M    | Fechar e reabrir o checkout depois de um timeout gerava chave nova e pedido duplicado                                                          | Chave da tentativa fica no carrinho                                                                                                                                                               |
| M    | Refetch que falha (429/rede) trocava a loja por "Loja indisponível" e perdia o carrinho; no acompanhamento mostrava "Pedido não encontrado"    | Mantém os dados na tela                                                                                                                                                                           |
| M    | Mínimo da zona de entrega recusado com mensagem do mínimo da loja                                                                              | Mensagem cita loja ou região; validação no navegador quando a zona traz `min_order_cents`                                                                                                         |
| B    | Edge desligada/instável (503/500/413) caía na mensagem genérica                                                                                | Mensagens próprias                                                                                                                                                                                |
| A    | Sem leitura do estado da assinatura: a tela não conseguia mostrar "aguardando pagamento", reabrir a cobrança nem cancelar depois de recarregar | EVA #716, migration `20261023190000_eva_product_checkout_status` (sobre o #706) + pgTAP                                                                                                           |
| A    | Faltava a tela de assinar/trocar/cancelar                                                                                                      | pedidosfreemobi#35: `/admin/plano`                                                                                                                                                                |

## Abertos — cobrança (#706)

| Sev. | Gap                                                                                                                                                   | Recomendação                                                                                                 |
| ---- | ----------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------ |
| A    | Migration do #706 é `20261023160000`, anterior ao que produção já tem (`20261023180000`, trem 2 aplicado). Aplicar assim cria histórico fora de ordem | Renumerar para depois do último trem antes de entrar num release (a `20261023190000` deste pacote vem junto) |
| A    | Plano IA está aprovado no catálogo e a edge aceita `plan_code: "IA"`; só a tela esconde. Quem chamar a API compra um módulo que não existe            | Decisão do dono: voltar o IA para `draft` no catálogo (o prepare exige `approved`) até o módulo existir      |
| M    | Trocar de plano com assinatura paga = cancelar (volta ao Free na hora, sem devolver dias pagos) e assinar de novo                                     | Upgrade/downgrade com troca de valor da assinatura no Asaas (PUT) e vigência até o fim do período pago       |
| M    | Atraso de um dia já volta ao Free (sem carência)                                                                                                      | Carência configurável (ex.: 5 dias) antes de `desired_plan = FREE`                                           |
| M    | Cancelamento no Asaas que falha só é repetido quando o dono clica                                                                                     | Worker repetir o DELETE pendente (`cancel_status in REQUESTED, PROVIDER_UNKNOWN`)                            |
| M    | Mensalidades não entram no razão financeiro, comissão do vendedor nem BI da EVA                                                                       | Lançamento governado por produto (mesma trilha da MobiMedical)                                               |
| B    | `eva_product_checkout_cancel` devolve ao navegador ids do Asaas e `accountRef`                                                                        | Devolver esses campos só para a edge (service_role)                                                          |

## Abertos — produto

| Sev. | Gap                                                                         | Por quê importa                                                         |
| ---- | --------------------------------------------------------------------------- | ----------------------------------------------------------------------- |
| A    | Sem pagamento online (PIX no checkout)                                      | Padrão do mercado; reduz calote e pedido falso; Goomer anunciou em 2026 |
| A    | Sem aviso ao cliente (WhatsApp/SMS) de pedido confirmado/saiu               | O cliente fica sem retorno e liga para a loja                           |
| A    | Sem alerta sonoro configurável e sem impressão automática do pedido         | Pedido parado na fila = cliente perdido                                 |
| M    | Sem QR Code/kit de divulgação no painel                                     | Primeiro passo da ativação                                              |
| M    | Sem fotos de produto                                                        | Conversão do cardápio                                                   |
| M    | Sem checklist "loja pronta" (cardápio publicado, horário, zonas, pagamento) | Lojista não sabe por que a loja aparece fechada                         |
| M    | Sem aviso de limite do Free antes de travar (ex.: 80%)                      | Loja trava no meio do mês sem saber                                     |
| M    | Carrinho do cliente some ao recarregar a página                             | Perda de venda no celular                                               |
| M    | Sem histórico, relatórios e clientes                                        | Lojista não vê resultado; base do upgrade                               |
| M    | Módulo IA (pedido pelo WhatsApp) não existe                                 | Plano de R$ 199 vendido como "em breve"                                 |
| B    | Sem cupom, fidelidade, "repetir pedido"                                     | Recorrência                                                             |
| B    | Sem nota fiscal                                                             | Exigência de parte dos lojistas                                         |
| B    | Sem integração com iFood na mesma fila                                      | Lojista com iFood fica com duas telas                                   |
| B    | Sem cadastro sozinho (self-service)                                         | Escala sem vendedor                                                     |

## Abertos — engenharia e operação

| Sev. | Gap                                                                                                                                                                          | Recomendação                                                                                                                    |
| ---- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| A    | Rate limit da edge `pedidos-order-core` usa só `cf-connecting-ip`; se a borda do Supabase não mandar esse header, todos caem no mesmo balde (20 checkouts/min por instância) | Conferir no primeiro teste em produção (log do balde) antes de divulgar; se faltar, usar o IP que o gateway do Supabase garante |
| M    | Zonas da vitrine não trazem `min_order_cents` (o servidor recusa pelo mínimo da zona, mas o navegador não sabe o valor)                                                      | Incluir o campo no JSON da vitrine (`pedidos.mobipedidos_public_storefront`)                                                    |
| M    | Teste Deno da edge `pedidos-order-core` não roda no CI (só `deno check`)                                                                                                     | Incluir `deno test` da função no CI                                                                                             |
| M    | Regra PDV → cozinha e cobrança do PDV pendentes de decisão                                                                                                                   | Decisão do dono (pendência antiga)                                                                                              |
| M    | Backup com dados pessoais do FreeMobi antigo                                                                                                                                 | Decidir retenção/descarte (projeto `dxjdkzkxogwycvsicigm` só tem dados de teste)                                                |
| B    | `pedidos_kds_dispatch.test.sql` falha no PGlite (stub de realtime)                                                                                                           | Só no harness local; no pgTAP real passa                                                                                        |
