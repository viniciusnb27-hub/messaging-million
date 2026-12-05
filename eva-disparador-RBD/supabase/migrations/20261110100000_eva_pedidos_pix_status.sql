-- MobiPedidos, Pix do consumidor (1/4): status do pedido que espera o pagamento.
--
-- Arquivo próprio porque um valor novo de enum só pode ser usado depois do commit.
-- Pedido em `awaiting_payment` não está na fila, no KDS nem no despacho: só vai para `new`
-- quando o pagamento é confirmado. Nenhum pedido existente muda.
-- Rollback: forward-fix. Postgres não remove valor de enum; sem a flag o valor fica sem uso.
-- Não aplicar em produção sem o dono.
alter type pedidos.order_status add value if not exists 'awaiting_payment' before 'new';
