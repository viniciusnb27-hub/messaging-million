-- MobiPedidos: os três planos do dono aprovados no catálogo (23/10/2026).
--
--   FREE      R$ 0,00/mês   todos os recursos, 50 pedidos por mês
--   COMPLETO  R$ 99,90/mês  sem limite de pedidos
--   IA        R$ 199,00/mês Completo + IA que capta pedidos pelo WhatsApp
--                           (featureFlags.whatsapp_ai_orders segue false: o módulo vem depois)
--
-- Sem fidelidade e sem multa (fidelity_months = 0). Adesão zero: a primeira
-- cobrança é a mensalidade (mesma regra da MobiMedical). Cobrança mensal.
--
-- Aprovar o plano NÃO liga a venda: o produto continua em preparação com venda,
-- cobrança e comissão desligadas em public.eva_products. Ligar é decisão do dono.
-- Só muda as três linhas criadas em rascunho por 20261023152000 e só se ainda
-- estiverem em rascunho. Rollback: forward-fix (status = 'retired').

begin;

update public.eva_product_plans plan
set status = 'approved',
    billing_interval = 'monthly',
    setup_fee_cents = 0,
    fidelity_months = 0,
    early_termination_fee_cents = null,
    price_cents = seed.price_cents,
    metadata = plan.metadata || jsonb_build_object('approvedBy', 'owner', 'approvedOn', '2026-10-23')
from public.eva_products product,
  (values ('FREE', 0::bigint), ('COMPLETO', 9990::bigint), ('IA', 19900::bigint)) as seed(code, price_cents)
where product.id = plan.product_id
  and product.code = 'MOBIPEDIDOS'
  and plan.code = seed.code
  and plan.status = 'draft';

commit;
