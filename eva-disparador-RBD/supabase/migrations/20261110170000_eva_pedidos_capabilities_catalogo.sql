-- MobiPedidos: capabilities de plano no catálogo e nas lojas que já existem.
--
-- O gate de PDV, caixa, KDS e despacho (20261110170100) é estrito: com capabilities preenchido,
-- só `true` libera. Toda loja da EVA tem pelo menos plan_code, então sem isto o gate negaria tudo.
-- Roda antes do gate para não existir janela com as telas bloqueadas.
--
-- * Catálogo: os planos do MobiPedidos ganham as 4 chaves em metadata.featureFlags. O Free tem
--   todos os recursos (20261023152100), então as 4 valem nos três planos.
--   pedidos_private.mobipedidos_plan_entitlement já copia featureFlags para capabilities.
-- * Backfill: entitlement_cache das lojas recebe as 4 chaves, com linha em audit_log.
--
-- Não muda status de plano nem liga venda. Nada de dinheiro. Não aplicar em produção sem o dono.
-- Rollback: forward-fix (tirar as 4 chaves das duas fontes volta a negar as telas se o gate estiver
-- aplicado; desfazer antes o gate de 20261110170100).
begin;

update public.eva_product_plans plan
set metadata = jsonb_set(
      plan.metadata, '{featureFlags}',
      coalesce(plan.metadata -> 'featureFlags', '{}'::jsonb) || jsonb_build_object(
        'mobipedidos.pdv', true,
        'mobipedidos.cashier', true,
        'mobipedidos.kds', true,
        'mobipedidos.dispatch', true),
      true)
from public.eva_products product
where product.id = plan.product_id
  and product.code = 'MOBIPEDIDOS';

with changed as (
  update pedidos.entitlement_cache e
  set capabilities = e.capabilities || jsonb_build_object(
        'mobipedidos.pdv', true,
        'mobipedidos.cashier', true,
        'mobipedidos.kds', true,
        'mobipedidos.dispatch', true),
      source_version = e.source_version + 1,
      updated_at = now()
  where e.product_code = 'MOBIPEDIDOS'
    and not e.capabilities @> '{"mobipedidos.pdv": true, "mobipedidos.cashier": true, "mobipedidos.kds": true, "mobipedidos.dispatch": true}'::jsonb
  returning e.tenant_id, e.restaurant_id, e.capabilities ->> 'plan_code' as plan_code
)
insert into pedidos_private.audit_log (tenant_id, restaurant_id, action, entity_type, entity_id, before_data, after_data)
select c.tenant_id, c.restaurant_id, 'eva.plan', 'restaurant', c.restaurant_id,
  jsonb_build_object('plan_code', c.plan_code),
  jsonb_build_object('plan_code', c.plan_code, 'capabilities_backfill', '20261110170000')
from changed c;

commit;
