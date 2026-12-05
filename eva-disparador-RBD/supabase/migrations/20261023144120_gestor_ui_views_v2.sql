-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200036_ui_views_v2.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create or replace view gestor.app_universal_receivables_directory
with (security_invoker = true)
as
select
  ro.id,
  ro.organization_id,
  ba.customer_account_id,
  ca.display_name as customer,
  ba.number as agreement_number,
  ba.agreement_kind,
  ba.source_kind,
  ro.sequence,
  ro.description,
  ro.due_date,
  ro.original_amount_cents,
  ro.paid_amount_cents,
  balances.adjustment_cents,
  balances.outstanding_cents,
  ro.status,
  case when ro.due_date < current_date and balances.outstanding_cents > 0 then current_date - ro.due_date else 0 end as days_late
from gestor.receivable_obligations ro
join gestor.billing_agreements ba on ba.id=ro.billing_agreement_id
left join gestor.customer_accounts ca on ca.id=ba.customer_account_id
join gestor.app_receivable_obligation_balances balances on balances.id=ro.id;

create or replace view gestor.app_workflow_queue
with (security_invoker = true)
as
select
  wi.id,
  wi.organization_id,
  wd.code as workflow_code,
  wd.name as workflow_name,
  wi.entity_type,
  wi.entity_id,
  wi.current_state_code,
  wi.status,
  wi.updated_at,
  coalesce(actions.pending_actions,0)::integer as pending_actions,
  coalesce(actions.failed_actions,0)::integer as failed_actions
from gestor.workflow_instances wi
join gestor.workflow_versions wv on wv.id=wi.workflow_version_id
join gestor.workflow_definitions wd on wd.id=wv.workflow_definition_id
left join lateral (
  select
    count(*) filter (where war.status in ('PENDING','PROCESSING','RETRY'))::integer as pending_actions,
    count(*) filter (where war.status='FAILED')::integer as failed_actions
  from gestor.workflow_events we
  join gestor.workflow_action_runs war on war.workflow_event_id=we.id
  where we.workflow_instance_id=wi.id
) actions on true;

create or replace view gestor.app_notification_directory
with (security_invoker = true)
as
select
  nm.id,
  nm.organization_id,
  nm.customer_account_id,
  ca.display_name as customer,
  nm.channel,
  nm.destination_masked,
  nm.subject,
  nm.status,
  nm.scheduled_at,
  nm.sent_at,
  nm.delivered_at,
  nm.external_id,
  nm.created_at,
  coalesce(attempts.attempt_count,0)::integer as attempt_count,
  attempts.last_error
from gestor.notification_messages nm
left join gestor.customer_accounts ca on ca.id=nm.customer_account_id
left join lateral (
  select count(*)::integer as attempt_count, max(na.error_message) filter (where na.error_message is not null) as last_error
  from gestor.notification_attempts na where na.notification_message_id=nm.id
) attempts on true;

create or replace view gestor.app_document_template_directory
with (security_invoker = true)
as
select
  dt.id,
  dt.organization_id,
  dt.code,
  dt.name,
  dt.document_type,
  dt.version,
  dt.status,
  dt.approval_status,
  dt.vertical_template_code,
  dt.locale,
  dt.effective_from,
  dt.effective_to,
  coalesce(approvals.required_count,0)::integer as approval_count,
  coalesce(approvals.approved_count,0)::integer as approved_count
from gestor.document_templates dt
left join lateral (
  select count(*)::integer as required_count,
         count(*) filter (where a.status='APPROVED')::integer as approved_count
  from gestor.document_template_approvals a where a.template_id=dt.id
) approvals on true;

create or replace view gestor.app_import_profile_directory
with (security_invoker = true)
as
select
  p.id,
  p.organization_id,
  p.vertical_template_code,
  p.code,
  p.name,
  p.target_entity_type,
  p.source_format,
  p.status,
  p.duplicate_policy,
  coalesce(columns.mapping_count,0)::integer as mapping_count,
  p.updated_at
from gestor.import_mapping_profiles p
left join lateral (
  select count(*)::integer as mapping_count from gestor.import_column_mappings m where m.mapping_profile_id=p.id
) columns on true;

grant select on gestor.app_universal_receivables_directory to authenticated;
grant select on gestor.app_workflow_queue to authenticated;
grant select on gestor.app_notification_directory to authenticated;
grant select on gestor.app_document_template_directory to authenticated;
grant select on gestor.app_import_profile_directory to authenticated;

commit;

reset search_path;
