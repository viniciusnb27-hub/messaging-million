-- Expose the existing EVA Finance lifecycle as a Live Map read-only topology.
-- This registry only describes dependencies. It does not create a customer,
-- contract, charge, payment, receivable, provider call, or financial effect.

begin;

insert into public.eva_live_map_components (
  component_key, display_name, layer, component_kind, runtime_location, metadata
)
values
  ('finance.customers', 'Cliente Financeiro', 'context', 'data', 'supabase', '{"authority":"eva_finance_customers","mode":"read_only"}'::jsonb),
  ('finance.contracts', 'Contratos', 'decision', 'data', 'supabase', '{"authority":"eva_finance_contracts","mode":"read_only"}'::jsonb),
  ('finance.installments', 'Parcelas', 'action', 'data', 'supabase', '{"authority":"eva_finance_installments","mode":"read_only"}'::jsonb),
  ('finance.payments', 'Pagamentos', 'action', 'data', 'supabase', '{"authority":"eva_finance_payments","mode":"read_only"}'::jsonb),
  ('finance.receivables', 'Recebíveis', 'action', 'data', 'supabase', '{"authority":"eva_finance_receivables","mode":"read_only"}'::jsonb),
  ('finance.cash', 'Caixa', 'action', 'data', 'supabase', '{"authority":"eva_finance_cash_read_models","mode":"read_only"}'::jsonb),
  ('finance.approvals', 'Aprovações Financeiras', 'decision', 'service', 'supabase', '{"authority":"eva_finance_approval_requests","mode":"read_only"}'::jsonb),
  ('finance.commissions', 'Comissões', 'action', 'service', 'supabase', '{"authority":"eva_finance_commissions","mode":"read_only"}'::jsonb)
on conflict (component_key) do update
set display_name = excluded.display_name,
    layer = excluded.layer,
    component_kind = excluded.component_kind,
    runtime_location = excluded.runtime_location,
    metadata = excluded.metadata,
    updated_at = now();

insert into public.eva_live_map_connections (
  connection_key, source_component_id, target_component_id, transport, metadata
)
select edge.connection_key, source_component.id, target_component.id, edge.transport, edge.metadata
from (values
  ('customer-lifecycle-to-finance-customer', 'customer.lifecycle', 'finance.customers', 'internal', '{"semantic":"governed_customer_projection"}'::jsonb),
  ('finance-customer-to-contract', 'finance.customers', 'finance.contracts', 'database', '{"semantic":"customer_contract_relationship"}'::jsonb),
  ('finance-contract-to-installment', 'finance.contracts', 'finance.installments', 'database', '{"semantic":"contract_schedule"}'::jsonb),
  ('finance-installment-to-payment', 'finance.installments', 'finance.payments', 'database', '{"semantic":"payment_lifecycle"}'::jsonb),
  ('finance-asaas-to-payment', 'finance.asaas', 'finance.payments', 'provider', '{"semantic":"provider_receipt_only","external_effects":false}'::jsonb),
  ('finance-payment-to-receivable', 'finance.payments', 'finance.receivables', 'database', '{"semantic":"confirmed_payment_projection"}'::jsonb),
  ('finance-receivable-to-cash', 'finance.receivables', 'finance.cash', 'internal', '{"semantic":"cash_read_model"}'::jsonb),
  ('finance-contract-to-commission', 'finance.contracts', 'finance.commissions', 'internal', '{"semantic":"governed_commission_projection"}'::jsonb),
  ('finance-receivable-to-approval', 'finance.receivables', 'finance.approvals', 'internal', '{"semantic":"governed_approval_read_model"}'::jsonb)
) as edge(connection_key, source_key, target_key, transport, metadata)
join public.eva_live_map_components source_component on source_component.component_key = edge.source_key
join public.eva_live_map_components target_component on target_component.component_key = edge.target_key
on conflict (connection_key) do update
set source_component_id = excluded.source_component_id,
    target_component_id = excluded.target_component_id,
    transport = excluded.transport,
    metadata = excluded.metadata,
    updated_at = now();

commit;
