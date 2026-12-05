-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200007_luto_jobs_switches.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

insert into gestor.system_switches (
  organization_id, switch_key, enabled, reason, configuration
)
select
  o.id,
  switches.switch_key,
  false,
  'Bloqueado até homologação e aprovação de produção.',
  '{}'::jsonb
from gestor.organizations o
cross join (
  values
    ('billing.create_external_charges'),
    ('billing.pix'),
    ('billing.boleto'),
    ('billing.split'),
    ('telemedicine.provision'),
    ('eva.publish'),
    ('signature.send'),
    ('subscriptions.auto_suspend'),
    ('collections.auto_contact'),
    ('commission.auto_pay')
) as switches(switch_key)
where o.slug = 'luto-cruzeiro-demo'
on conflict (organization_id, switch_key) do nothing;

insert into gestor.scheduled_jobs (
  organization_id,
  job_type,
  schedule_expression,
  enabled,
  next_run_at,
  configuration
)
select
  o.id,
  jobs.job_type,
  jobs.schedule_expression,
  true,
  timezone('utc', now()) + interval '1 hour',
  jobs.configuration
from gestor.organizations o
cross join (
  values
    ('GENERATE_INVOICES','0 2 * * *','{}'::jsonb),
    ('MARK_OVERDUE','0 6 * * *','{}'::jsonb),
    ('EMIT_DELINQUENCY_EVENTS','15 6 * * *','{}'::jsonb),
    ('END_WAITING_PERIODS','15 6 * * *','{}'::jsonb),
    ('MAKE_COMMISSIONS_ELIGIBLE','30 6 * * *','{}'::jsonb),
    ('RETRY_INTEGRATIONS','*/10 * * * *','{}'::jsonb),
    ('MONITOR_DEAD_LETTERS','*/15 * * * *','{}'::jsonb),
    ('CHECK_PROVIDER_HEALTH','*/5 * * * *','{}'::jsonb),
    ('RECONCILE_MANUAL','0 4 * * *','{"requires_provider":"MANUAL"}'::jsonb),
    ('DELIVER_EVA_OUTBOX','*/5 * * * *','{"requires_provider":"EVA"}'::jsonb)
) as jobs(job_type,schedule_expression,configuration)
where o.slug = 'luto-cruzeiro-demo'
on conflict (organization_id, job_type) do nothing;

commit;

reset search_path;
