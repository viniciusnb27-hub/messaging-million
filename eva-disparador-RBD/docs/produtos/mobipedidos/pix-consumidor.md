# MobiPedidos: Pix do consumidor

Código pronto com tudo desligado. Nada disto roda em produção sem o sim do dono na janela J3.

## O que está assumido

"Quem recebe" foi lido como conta do gateway no CNPJ da loja: a Yatta não recebe nem repassa dinheiro de comida. **O dono ainda não confirmou.** Se a intenção for a EVA receber e repassar, mudam: conta única da plataforma em vez de `store_payment_accounts`, tabela de saldo e repasse por loja, split ou transferência, conciliação de repasse e, antes de tudo, análise fiscal e regulatória. A cobrança, o webhook, a expiração e o estorno continuam servindo.

## Fluxo

1. `create_order` com `payment_method = online` faz o commit do pedido em `awaiting_payment`, sem ticket, sem evento e sem realtime.
2. `POST /pix` na edge `pedidos-order-core`, depois do commit: decide a rota com `resolveChargeRoute`, grava a cobrança e chama o gateway. O valor sai do banco. Falha aqui não derruba o pedido.
3. O webhook em `pedidos-payments` confere o token por conta, confirma status e valor na API do gateway e aplica uma vez. O pedido vai a `new`, com ticket e evento.
4. Sem pagamento, o worker cancela o pedido com `payment_status = failed` dois minutos depois do prazo e cancela a cobrança no gateway.
5. Pagamento depois do prazo não vai à fila: abre estorno automático.
6. Cancelar pedido pago online abre o estorno na mesma transação; o worker chama o gateway. `MP-ORDER-409-PAID` segue valendo para o que foi pago por outro caminho.
7. Contestação registra na cobrança e emite evento; o pedido não muda sozinho.

O CPF vai da tela ao gateway e não é gravado. O Asaas exige CPF ou CNPJ no cliente da cobrança.

## Como ligar, nesta ordem

1. Aplicar `20261110100000` a `20261110100030`.
2. Implantar `pedidos-order-core` e `pedidos-payments`.
3. Definir `EVA_MOBIPEDIDOS_PIX_WORKER_SECRET` e agendar `POST /functions/v1/pedidos-payments/worker` a cada minuto, com `x-eva-internal-secret`. **Sem esse agendamento nada expira nem estorna.** Com o segredo no Vault (`mobipedidos_pix_worker_secret`), use `select pedidos_private.mobipedidos_schedule_worker('https://<project-ref>.supabase.co', 'pix');`. Os workers `logistics` e `channels` usam a mesma função.
4. Em Gestão MobiPedidos, na loja: criar a conta, salvar chave e token, ativar, escolher o gateway e ligar o Pix.
5. Cadastrar no gateway o webhook mostrado na tela, com o mesmo token.
6. Ligar `eva.mobipedidos_consumer_pix` e `EVA_MOBIPEDIDOS_PIX_ENABLED=true`.

`EVA_MOBIPEDIDOS_PIX_ENABLED` bloqueia só a criação (`/checkout` online e `/pix`). Webhook, worker e `/pix-status` seguem ativos, para a cobrança aberta terminar.

Conta `sandbox` só atende loja com `test_mode` ligado, que gera pedido `is_test`. Pedido real exige `production`.

Desligar é o caminho inverso do passo 6: `online` volta a ser recusado e a loja segue só com pagamento na entrega. Cobrança aberta termina pelo worker, que precisa continuar ligado; com a env desligada a edge responde 404, então desligue primeiro a flag do banco.

## Paglog

Contrato e fake provados. `PaglogProvider` real segue bloqueado até a documentação e o sandbox. Dependem do #1067 e do Jean: habilitar `paglog` em `private.eva_billing_providers`, o adapter real, o nome do cabeçalho do webhook (hoje `x-eva-paglog-token`), a assinatura real e o mapeamento dos eventos e status.

## Rollback

Forward-fix: flag e env desligadas. Postgres não remove valor de enum; `awaiting_payment` fica sem uso.
