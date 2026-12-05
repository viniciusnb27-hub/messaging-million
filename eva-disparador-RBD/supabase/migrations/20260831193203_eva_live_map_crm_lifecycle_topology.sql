-- Add the canonical CRM lifecycle to the Live Map registry.
--
-- This migration is presentation/read-model metadata only. It does not create
-- a CRM, mutate a lead, enqueue work, or authorize an ERP/provider effect.
-- The customer node is a projection of the same crm_leads identity after a
-- governed conversion; it is deliberately not a second customer authority.

begin;

insert into public.eva_live_map_components (
  component_key,
  display_name,
  layer,
  component_kind,
  runtime_location,
  metadata
)
values
  ('crm.lead_intake', 'Entrada de Leads', 'perception', 'queue', 'supabase', '{"authority":"crm_lead_intake_queues","mode":"read_only"}'::jsonb),
  ('crm.leads', 'CRM • Lead', 'context', 'data', 'supabase', '{"authority":"crm_leads","mode":"read_only"}'::jsonb),
  ('crm.pipeline', 'Pipeline Comercial', 'decision', 'service', 'supabase', '{"authority":"pipeline_stages","mode":"read_only"}'::jsonb),
  ('crm.commercial.routing', 'Comercial • Roteamento', 'action', 'service', 'supabase', '{"authority":"commercial_teams","mode":"read_only"}'::jsonb),
  ('erp.crm.outbox', 'Conversão Governada', 'action', 'service', 'supabase', '{"authority":"erp_integration_outbox","mode":"read_only"}'::jsonb),
  ('customer.lifecycle', 'Cliente • Ciclo de Vida', 'action', 'product', 'supabase', '{"authority":"crm_leads.lifecycle_status","projection":true,"mode":"read_only"}'::jsonb)
on conflict (component_key) do update
set display_name = excluded.display_name,
    layer = excluded.layer,
    component_kind = excluded.component_kind,
    runtime_location = excluded.runtime_location,
    metadata = excluded.metadata,
    updated_at = now();

insert into public.eva_live_map_connections (
  connection_key,
  source_component_id,
  target_component_id,
  transport,
  metadata
)
select edge.connection_key, source_component.id, target_component.id, edge.transport, edge.metadata
from (values
  ('eva-to-crm-lead-intake', 'eva.core', 'crm.lead_intake', 'internal', '{"semantic":"inbound_or_transfer"}'::jsonb),
  ('crm-lead-intake-to-leads', 'crm.lead_intake', 'crm.leads', 'database', '{"semantic":"canonical_materialization"}'::jsonb),
  ('crm-leads-to-pipeline', 'crm.leads', 'crm.pipeline', 'internal', '{"semantic":"stage_projection"}'::jsonb),
  ('crm-pipeline-to-commercial-routing', 'crm.pipeline', 'crm.commercial.routing', 'internal', '{"semantic":"governed_assignment"}'::jsonb),
  ('crm-commercial-routing-to-outbox', 'crm.commercial.routing', 'erp.crm.outbox', 'internal', '{"semantic":"authorized_command_only"}'::jsonb),
  ('crm-outbox-to-customer-lifecycle', 'erp.crm.outbox', 'customer.lifecycle', 'internal', '{"semantic":"governed_conversion_projection"}'::jsonb),
  ('crm-leads-to-customer-lifecycle', 'crm.leads', 'customer.lifecycle', 'internal', '{"semantic":"same_identity_after_conversion"}'::jsonb)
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
