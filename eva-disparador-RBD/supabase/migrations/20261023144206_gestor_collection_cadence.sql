-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170014_collection_cadence.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- =============================================================================
-- Régua de cobrança automática (EVA Flow / Celomar)
--
-- Parcelas de venda e aluguel (receivable_installments) recebem passos
-- configuráveis por organização: lembrete antes do vencimento, aviso no dia,
-- avisos de atraso, tarefa de cobrança e revisão manual. Cada passo vira uma
-- linha idempotente em collection_dispatches (uma por parcela e passo), aplica
-- uma transição do workflow COLLECTION_CADENCE e as ações do workflow geram
-- notification_messages (WhatsApp pela EVA e e-mail) e tarefas.
--
-- Regras:
-- - para ao receber baixa (trigger em receivable_installments);
-- - respeita opt-out (notification_preferences.enabled = false) e, para
--   WhatsApp, exige opt-in quando require_whatsapp_opt_in = true;
-- - aviso só sai no próprio dia, dentro da janela comercial local
--   (padrão 8h às 20h, America/Sao_Paulo); fora dela é pulado, nunca reenviado;
-- - tarefa e revisão manual valem com até 30 dias de atraso.
--
-- Espelho TypeScript: packages/domain/src/collection-cadence.ts.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Wrappers públicos para os workers.
-- As Edge Functions chamam client.rpc(...), que só enxerga o schema gestor; as
-- funções originais ficam em gestor_private. Só service_role executa.
-- -----------------------------------------------------------------------------

create or replace function gestor.claim_scheduled_jobs(
  worker_name text,
  batch_size integer default 10
)
returns setof gestor.scheduled_jobs
language sql
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select * from gestor_private.claim_scheduled_jobs(worker_name, batch_size);
$$;

create or replace function gestor.run_safe_job_handler(target_job_id uuid)
returns jsonb
language sql
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select gestor_private.run_safe_job_handler(target_job_id);
$$;

create or replace function gestor.claim_notification_messages(
  worker_name text,
  batch_size integer default 20
)
returns setof gestor.notification_messages
language sql
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select * from gestor_private.claim_notification_messages(worker_name, batch_size);
$$;

create or replace function gestor.claim_workflow_action_runs(
  worker_name text,
  batch_size integer default 20
)
returns table (
  action_run_id uuid,
  organization_id uuid,
  action_type text,
  action_code text,
  action_configuration jsonb,
  entity_type text,
  entity_id uuid,
  workflow_instance_id uuid,
  workflow_event_id uuid,
  context_snapshot jsonb,
  event_payload jsonb,
  idempotency_key text,
  attempts integer
)
language sql
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select * from gestor_private.claim_workflow_action_runs(worker_name, batch_size);
$$;

create or replace function gestor.complete_workflow_action(
  target_action_run_id uuid,
  target_result jsonb default '{}'::jsonb
)
returns void
language sql
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select gestor_private.complete_workflow_action(target_action_run_id, target_result);
$$;

create or replace function gestor.retry_workflow_action(
  target_action_run_id uuid,
  target_error text,
  retry_at timestamptz
)
returns void
language sql
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select gestor_private.retry_workflow_action(target_action_run_id, target_error, retry_at);
$$;

revoke all on function gestor.claim_scheduled_jobs(text, integer) from public, anon, authenticated;
revoke all on function gestor.run_safe_job_handler(uuid) from public, anon, authenticated;
revoke all on function gestor.claim_notification_messages(text, integer) from public, anon, authenticated;
revoke all on function gestor.claim_workflow_action_runs(text, integer) from public, anon, authenticated;
revoke all on function gestor.complete_workflow_action(uuid, jsonb) from public, anon, authenticated;
revoke all on function gestor.retry_workflow_action(uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function gestor.claim_scheduled_jobs(text, integer) to service_role;
grant execute on function gestor.run_safe_job_handler(uuid) to service_role;
grant execute on function gestor.claim_notification_messages(text, integer) to service_role;
grant execute on function gestor.claim_workflow_action_runs(text, integer) to service_role;
grant execute on function gestor.complete_workflow_action(uuid, jsonb) to service_role;
grant execute on function gestor.retry_workflow_action(uuid, text, timestamptz) to service_role;

-- -----------------------------------------------------------------------------
-- 2. Novo tipo de job, preservando os tipos que outras migrations adicionaram.
-- -----------------------------------------------------------------------------

do $$
declare
  v_definition text;
  v_values text[];
begin
  select pg_get_constraintdef(c.oid)
    into v_definition
  from pg_constraint c
  where c.conrelid = 'gestor.scheduled_jobs'::regclass
    and c.conname = 'scheduled_jobs_job_type_check';

  if v_definition is null then
    raise exception 'scheduled_jobs_job_type_check not found';
  end if;
  if position('''RUN_COLLECTION_CADENCE''' in v_definition) > 0 then
    return;
  end if;

  select array_agg(distinct s.value order by s.value)
    into v_values
  from (
    select (regexp_matches(v_definition, '''([A-Z0-9_]+)''', 'g'))[1] as value
  ) s;

  v_values := v_values || array['RUN_COLLECTION_CADENCE'];

  alter table gestor.scheduled_jobs drop constraint scheduled_jobs_job_type_check;
  execute format(
    'alter table gestor.scheduled_jobs add constraint scheduled_jobs_job_type_check check (job_type = any (%L::text[]))',
    v_values
  );
end;
$$;

-- -----------------------------------------------------------------------------
-- 3. Configuração da régua
-- -----------------------------------------------------------------------------

create table if not exists gestor.collection_cadence_settings (
  organization_id uuid primary key references gestor.organizations(id),
  enabled boolean not null default true,
  timezone text not null default 'America/Sao_Paulo',
  send_window_start_hour integer not null default 8
    check (send_window_start_hour between 0 and 23),
  send_window_end_hour integer not null default 20
    check (send_window_end_hour between 1 and 24),
  require_whatsapp_opt_in boolean not null default true,
  portal_base_url text
    check (portal_base_url is null or portal_base_url ~ '^https://[^[:space:]/]+'),
  updated_at timestamptz not null default timezone('utc', now()),
  updated_by uuid references gestor.profiles(id),
  check (send_window_start_hour < send_window_end_hour)
);

-- organization_id nulo = régua padrão global. Uma organização que grava
-- qualquer passo de um tipo passa a usar só os próprios passos desse tipo.
create table if not exists gestor.collection_cadence_steps (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references gestor.organizations(id),
  cadence_kind text not null check (cadence_kind in ('INSTALLMENT', 'WEEKLY_RENTAL')),
  step_code citext not null check (step_code ~ '^[A-Z0-9_]{2,40}$'),
  offset_days integer not null check (offset_days between -30 and 90),
  action text not null check (action in ('NOTIFY', 'NOTIFY_AND_TASK', 'MANUAL_REVIEW')),
  channels text[] not null default '{}'::text[]
    check (channels <@ array['WHATSAPP', 'EMAIL']::text[]),
  template_code citext,
  enabled boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  check (
    (action = 'MANUAL_REVIEW' and cardinality(channels) = 0 and template_code is null)
    or
    (action <> 'MANUAL_REVIEW' and cardinality(channels) > 0 and template_code is not null)
  )
);

create unique index if not exists collection_cadence_steps_scope_unique
  on gestor.collection_cadence_steps(
    coalesce(organization_id, '00000000-0000-0000-0000-000000000000'::uuid),
    cadence_kind,
    step_code
  );

-- Agendamento idempotente: uma linha por parcela e passo, para sempre.
create table if not exists gestor.collection_dispatches (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  receivable_installment_id uuid not null
    references gestor.receivable_installments(id) on delete cascade,
  cadence_kind text not null check (cadence_kind in ('INSTALLMENT', 'WEEKLY_RENTAL')),
  step_code citext not null,
  offset_days integer not null,
  action text not null check (action in ('NOTIFY', 'NOTIFY_AND_TASK', 'MANUAL_REVIEW')),
  channels text[] not null default '{}'::text[],
  template_code citext,
  due_date date not null,
  planned_date date not null,
  scheduled_at timestamptz not null,
  status text not null default 'SCHEDULED'
    check (status in ('SCHEDULED', 'DISPATCHED', 'SKIPPED', 'CANCELLED', 'FAILED')),
  status_reason text,
  send_messages boolean not null default false,
  workflow_instance_id uuid references gestor.workflow_instances(id),
  workflow_event_id uuid references gestor.workflow_events(id),
  notification_message_ids uuid[] not null default '{}'::uuid[],
  customer_task_id uuid references gestor.customer_tasks(id),
  operational_issue_id uuid references gestor.operational_issues(id),
  outcome jsonb not null default '{}'::jsonb,
  dispatched_at timestamptz,
  messages_queued_at timestamptz,
  task_created_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (receivable_installment_id, step_code)
);

create index if not exists collection_dispatches_due_idx
  on gestor.collection_dispatches(organization_id, status, scheduled_at);

create trigger collection_cadence_steps_touch_updated_at
before update on gestor.collection_cadence_steps
for each row execute function gestor_private.touch_updated_at();
create trigger collection_dispatches_touch_updated_at
before update on gestor.collection_dispatches
for each row execute function gestor_private.touch_updated_at();

alter table gestor.collection_cadence_settings enable row level security;
alter table gestor.collection_cadence_steps enable row level security;
alter table gestor.collection_dispatches enable row level security;

-- Leitura por membros; escrita só pelos comandos abaixo.
create policy collection_cadence_settings_read on gestor.collection_cadence_settings
for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));

create policy collection_cadence_steps_read on gestor.collection_cadence_steps
for select to authenticated
using (
  organization_id is null
  or gestor_private.is_active_member(organization_id)
  or gestor_private.is_platform_member(null)
);

create policy collection_dispatches_read on gestor.collection_dispatches
for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));

-- Régua padrão do Celomar (global).
insert into gestor.collection_cadence_steps (
  organization_id, cadence_kind, step_code, offset_days, action, channels, template_code, sort_order
) values
  (null, 'INSTALLMENT', 'D_MINUS_3', -3, 'NOTIFY', array['WHATSAPP','EMAIL'], 'COLLECTION_REMINDER_BEFORE_DUE', 1),
  (null, 'INSTALLMENT', 'D_0', 0, 'NOTIFY', array['WHATSAPP','EMAIL'], 'COLLECTION_DUE_TODAY', 2),
  (null, 'INSTALLMENT', 'D_PLUS_1', 1, 'NOTIFY', array['WHATSAPP','EMAIL'], 'COLLECTION_OVERDUE_FIRST', 3),
  (null, 'INSTALLMENT', 'D_PLUS_7', 7, 'NOTIFY_AND_TASK', array['WHATSAPP','EMAIL'], 'COLLECTION_OVERDUE_FOLLOW_UP', 4),
  (null, 'INSTALLMENT', 'D_PLUS_15', 15, 'MANUAL_REVIEW', '{}'::text[], null, 5),
  (null, 'WEEKLY_RENTAL', 'D_MINUS_1', -1, 'NOTIFY', array['WHATSAPP','EMAIL'], 'COLLECTION_RENTAL_REMINDER', 1),
  (null, 'WEEKLY_RENTAL', 'D_0', 0, 'NOTIFY', array['WHATSAPP','EMAIL'], 'COLLECTION_RENTAL_DUE_TODAY', 2)
on conflict do nothing;

-- -----------------------------------------------------------------------------
-- 4. Templates globais (mesmo texto de COLLECTION_TEMPLATES no domínio).
-- Placeholders: customer.firstName, organization.name, installment.label,
-- installment.dueDate, installment.daysLate, amount.original, amount.lateFee,
-- amount.interest, amount.updated, links.secondCopy. Sem CPF, nome completo
-- ou placa. A organização pode criar o próprio template com o mesmo código.
-- -----------------------------------------------------------------------------

insert into gestor.notification_templates (
  organization_id, vertical_template_code, code, name, event_type, channel, locale,
  subject_template, body_text_template, status
) values
  (null, 'ASSET_RECEIVABLES_V1', 'COLLECTION_REMINDER_BEFORE_DUE', 'Régua: lembrete antes do vencimento', 'collection.cadence.step', 'WHATSAPP', 'pt-BR',
   'Lembrete: parcela vence em {{installment.dueDate}}',
   'Olá, {{customer.firstName}}! A parcela {{installment.label}} com a {{organization.name}} vence em {{installment.dueDate}}. Valor: {{amount.updated}}. Pague por Pix ou boleto em {{links.secondCopy}} (informe seu CPF ou CNPJ). Se já pagou, desconsidere.',
   'ACTIVE'),
  (null, 'ASSET_RECEIVABLES_V1', 'COLLECTION_REMINDER_BEFORE_DUE', 'Régua: lembrete antes do vencimento', 'collection.cadence.step', 'EMAIL', 'pt-BR',
   'Lembrete: parcela vence em {{installment.dueDate}}',
   E'Olá, {{customer.firstName}}.\n\nA parcela {{installment.label}} com a {{organization.name}} vence em {{installment.dueDate}}.\nValor: {{amount.updated}}.\n\nPara pagar por Pix ou boleto, acesse {{links.secondCopy}} e informe seu CPF ou CNPJ.\n\nSe já pagou, desconsidere esta mensagem.',
   'ACTIVE'),
  (null, 'ASSET_RECEIVABLES_V1', 'COLLECTION_DUE_TODAY', 'Régua: vencimento hoje', 'collection.cadence.step', 'WHATSAPP', 'pt-BR',
   'Sua parcela vence hoje',
   'Olá, {{customer.firstName}}! A parcela {{installment.label}} com a {{organization.name}} vence hoje ({{installment.dueDate}}). Valor: {{amount.updated}}. Segunda via por Pix ou boleto: {{links.secondCopy}}. Se já pagou, desconsidere.',
   'ACTIVE'),
  (null, 'ASSET_RECEIVABLES_V1', 'COLLECTION_DUE_TODAY', 'Régua: vencimento hoje', 'collection.cadence.step', 'EMAIL', 'pt-BR',
   'Sua parcela vence hoje',
   E'Olá, {{customer.firstName}}.\n\nA parcela {{installment.label}} com a {{organization.name}} vence hoje ({{installment.dueDate}}).\nValor: {{amount.updated}}.\n\nSegunda via por Pix ou boleto: {{links.secondCopy}}\n\nSe já pagou, desconsidere esta mensagem.',
   'ACTIVE'),
  (null, 'ASSET_RECEIVABLES_V1', 'COLLECTION_OVERDUE_FIRST', 'Régua: primeiro aviso de atraso', 'collection.cadence.step', 'WHATSAPP', 'pt-BR',
   'Parcela vencida em {{installment.dueDate}}',
   'Olá, {{customer.firstName}}. Não identificamos o pagamento da parcela {{installment.label}} com a {{organization.name}}, vencida em {{installment.dueDate}}. Valor atualizado com multa e juros: {{amount.updated}}. Segunda via: {{links.secondCopy}}. Se já pagou, desconsidere.',
   'ACTIVE'),
  (null, 'ASSET_RECEIVABLES_V1', 'COLLECTION_OVERDUE_FIRST', 'Régua: primeiro aviso de atraso', 'collection.cadence.step', 'EMAIL', 'pt-BR',
   'Parcela vencida em {{installment.dueDate}}',
   E'Olá, {{customer.firstName}}.\n\nNão identificamos o pagamento da parcela {{installment.label}} com a {{organization.name}}, vencida em {{installment.dueDate}}.\nValor original: {{amount.original}}.\nMulta: {{amount.lateFee}}. Juros: {{amount.interest}}.\nValor atualizado: {{amount.updated}}.\n\nSegunda via por Pix ou boleto: {{links.secondCopy}}\n\nSe já pagou, desconsidere esta mensagem.',
   'ACTIVE'),
  (null, 'ASSET_RECEIVABLES_V1', 'COLLECTION_OVERDUE_FOLLOW_UP', 'Régua: aviso de atraso com cobrança', 'collection.cadence.step', 'WHATSAPP', 'pt-BR',
   'Parcela em atraso há {{installment.daysLate}} dias',
   'Olá, {{customer.firstName}}. A parcela {{installment.label}} com a {{organization.name}} está em atraso desde {{installment.dueDate}}. Valor atualizado com multa e juros: {{amount.updated}}. Regularize pela segunda via em {{links.secondCopy}}. Nossa equipe vai entrar em contato para ajudar.',
   'ACTIVE'),
  (null, 'ASSET_RECEIVABLES_V1', 'COLLECTION_OVERDUE_FOLLOW_UP', 'Régua: aviso de atraso com cobrança', 'collection.cadence.step', 'EMAIL', 'pt-BR',
   'Parcela em atraso há {{installment.daysLate}} dias',
   E'Olá, {{customer.firstName}}.\n\nA parcela {{installment.label}} com a {{organization.name}} está em atraso desde {{installment.dueDate}}.\nValor original: {{amount.original}}.\nMulta: {{amount.lateFee}}. Juros: {{amount.interest}}.\nValor atualizado: {{amount.updated}}.\n\nRegularize pela segunda via: {{links.secondCopy}}\n\nNossa equipe vai entrar em contato para ajudar.',
   'ACTIVE'),
  (null, 'ASSET_RECEIVABLES_V1', 'COLLECTION_RENTAL_REMINDER', 'Régua: lembrete do aluguel semanal', 'collection.cadence.step', 'WHATSAPP', 'pt-BR',
   'Aluguel semanal vence amanhã',
   'Olá, {{customer.firstName}}! O aluguel semanal com a {{organization.name}} vence amanhã ({{installment.dueDate}}). Valor: {{amount.updated}}. Pague por Pix ou boleto em {{links.secondCopy}}. Se já pagou, desconsidere.',
   'ACTIVE'),
  (null, 'ASSET_RECEIVABLES_V1', 'COLLECTION_RENTAL_REMINDER', 'Régua: lembrete do aluguel semanal', 'collection.cadence.step', 'EMAIL', 'pt-BR',
   'Aluguel semanal vence amanhã',
   E'Olá, {{customer.firstName}}.\n\nO aluguel semanal com a {{organization.name}} vence amanhã ({{installment.dueDate}}).\nValor: {{amount.updated}}.\n\nPague por Pix ou boleto em {{links.secondCopy}}\n\nSe já pagou, desconsidere esta mensagem.',
   'ACTIVE'),
  (null, 'ASSET_RECEIVABLES_V1', 'COLLECTION_RENTAL_DUE_TODAY', 'Régua: aluguel semanal vence hoje', 'collection.cadence.step', 'WHATSAPP', 'pt-BR',
   'Aluguel semanal vence hoje',
   'Olá, {{customer.firstName}}! O aluguel semanal com a {{organization.name}} vence hoje ({{installment.dueDate}}). Valor: {{amount.updated}}. Segunda via por Pix ou boleto: {{links.secondCopy}}. Se já pagou, desconsidere.',
   'ACTIVE'),
  (null, 'ASSET_RECEIVABLES_V1', 'COLLECTION_RENTAL_DUE_TODAY', 'Régua: aluguel semanal vence hoje', 'collection.cadence.step', 'EMAIL', 'pt-BR',
   'Aluguel semanal vence hoje',
   E'Olá, {{customer.firstName}}.\n\nO aluguel semanal com a {{organization.name}} vence hoje ({{installment.dueDate}}).\nValor: {{amount.updated}}.\n\nSegunda via por Pix ou boleto: {{links.secondCopy}}\n\nSe já pagou, desconsidere esta mensagem.',
   'ACTIVE')
on conflict do nothing;

-- -----------------------------------------------------------------------------
-- 5. Workflow COLLECTION_CADENCE (uma instância por parcela)
-- -----------------------------------------------------------------------------

insert into gestor.workflow_definitions (
  id, organization_id, vertical_template_code, code, name, entity_type, status
) values (
  'e2000000-0000-4000-8000-000000000001', null, 'ASSET_RECEIVABLES_V1',
  'COLLECTION_CADENCE', 'Régua de cobrança de parcelas', 'RECEIVABLE_INSTALLMENT', 'ACTIVE'
)
on conflict do nothing;

insert into gestor.workflow_versions (
  id, workflow_definition_id, version, initial_state_code, status,
  definition_snapshot, checksum, approved_at
) values (
  'e2100000-0000-4000-8000-000000000001', 'e2000000-0000-4000-8000-000000000001', 1,
  'IN_CADENCE', 'ACTIVE',
  '{"policy":"collection_cadence_settings","steps":"collection_cadence_steps"}',
  'collection-cadence-v1', timezone('utc', now())
)
on conflict do nothing;

insert into gestor.workflow_states (id, workflow_version_id, code, name, terminal, sort_order) values
  ('e2200000-0000-4000-8000-000000000001', 'e2100000-0000-4000-8000-000000000001', 'IN_CADENCE', 'Em régua', false, 1),
  ('e2200000-0000-4000-8000-000000000002', 'e2100000-0000-4000-8000-000000000001', 'UNDER_REVIEW', 'Em revisão manual', false, 2),
  ('e2200000-0000-4000-8000-000000000003', 'e2100000-0000-4000-8000-000000000001', 'SETTLED', 'Quitada', true, 3),
  ('e2200000-0000-4000-8000-000000000004', 'e2100000-0000-4000-8000-000000000001', 'CLOSED', 'Encerrada', true, 4)
on conflict do nothing;

insert into gestor.workflow_transitions (
  id, workflow_version_id, code, name, from_state_code, to_state_code,
  allowed_role_codes, requirements, sort_order
) values
  ('e2300000-0000-4000-8000-000000000001', 'e2100000-0000-4000-8000-000000000001', 'SEND_REMINDER', 'Enviar aviso da régua', 'IN_CADENCE', 'IN_CADENCE', array['SYSTEM'], '[]', 1),
  ('e2300000-0000-4000-8000-000000000002', 'e2100000-0000-4000-8000-000000000001', 'START_COLLECTION', 'Aviso com tarefa de cobrança', 'IN_CADENCE', 'IN_CADENCE', array['SYSTEM'], '[]', 2),
  ('e2300000-0000-4000-8000-000000000003', 'e2100000-0000-4000-8000-000000000001', 'REQUEST_MANUAL_REVIEW', 'Enviar para revisão manual', 'IN_CADENCE', 'UNDER_REVIEW', array['SYSTEM'], '[]', 3),
  ('e2300000-0000-4000-8000-000000000004', 'e2100000-0000-4000-8000-000000000001', 'RESUME_CADENCE', 'Retomar régua', 'UNDER_REVIEW', 'IN_CADENCE', array['OWNER','ADMIN','FINANCE'], '[]', 4),
  ('e2300000-0000-4000-8000-000000000005', 'e2100000-0000-4000-8000-000000000001', 'SETTLE', 'Baixa recebida', 'IN_CADENCE', 'SETTLED', array['SYSTEM'], '[{"code":"installment_paid"}]', 5),
  ('e2300000-0000-4000-8000-000000000006', 'e2100000-0000-4000-8000-000000000001', 'SETTLE_AFTER_REVIEW', 'Baixa recebida', 'UNDER_REVIEW', 'SETTLED', array['SYSTEM'], '[{"code":"installment_paid"}]', 6),
  ('e2300000-0000-4000-8000-000000000007', 'e2100000-0000-4000-8000-000000000001', 'CLOSE', 'Parcela encerrada', 'IN_CADENCE', 'CLOSED', array['SYSTEM'], '[]', 7),
  ('e2300000-0000-4000-8000-000000000008', 'e2100000-0000-4000-8000-000000000001', 'CLOSE_AFTER_REVIEW', 'Parcela encerrada', 'UNDER_REVIEW', 'CLOSED', array['SYSTEM'], '[]', 8)
on conflict do nothing;

insert into gestor.workflow_transition_actions (
  id, workflow_transition_id, code, action_type, configuration, sort_order
) values
  ('e2400000-0000-4000-8000-000000000001', 'e2300000-0000-4000-8000-000000000001', 'COLLECTION_MESSAGES', 'QUEUE_NOTIFICATION', '{"source":"COLLECTION_CADENCE"}', 1),
  ('e2400000-0000-4000-8000-000000000002', 'e2300000-0000-4000-8000-000000000002', 'COLLECTION_MESSAGES', 'QUEUE_NOTIFICATION', '{"source":"COLLECTION_CADENCE"}', 1),
  ('e2400000-0000-4000-8000-000000000003', 'e2300000-0000-4000-8000-000000000002', 'COLLECTION_TASK', 'CREATE_TASK', '{"source":"COLLECTION_CADENCE","taskType":"COLLECTION"}', 2),
  ('e2400000-0000-4000-8000-000000000004', 'e2300000-0000-4000-8000-000000000003', 'MANUAL_REVIEW_TASK', 'CREATE_TASK', '{"source":"COLLECTION_CADENCE","taskType":"MANUAL_REVIEW"}', 1)
on conflict do nothing;

-- -----------------------------------------------------------------------------
-- 6. Funções auxiliares
-- -----------------------------------------------------------------------------

create or replace function gestor_private.collection_cadence_kind(target_frequency text)
returns text
language sql
immutable
as $$
  select case when target_frequency in ('WEEKLY', 'DAILY') then 'WEEKLY_RENTAL' else 'INSTALLMENT' end;
$$;

create or replace function gestor_private.collection_installment_open(
  target_status text,
  target_original_cents bigint,
  target_paid_cents bigint
)
returns boolean
language sql
immutable
as $$
  select target_status in ('PLANNED', 'OPEN', 'PARTIALLY_PAID', 'OVERDUE')
    and target_paid_cents < target_original_cents;
$$;

create or replace function gestor_private.collection_format_brl(target_cents bigint)
returns text
language sql
immutable
as $$
  select case when target_cents < 0 then '-' else '' end
    || 'R$ '
    || regexp_replace((abs(target_cents) / 100)::text, '(\d)(?=(\d{3})+$)', '\1.', 'g')
    || ','
    || lpad((abs(target_cents) % 100)::text, 2, '0');
$$;

-- Substitui {{chave}}; chave desconhecida vira vazio. Valores perdem chaves
-- para não injetar placeholders.
create or replace function gestor_private.render_collection_template(target_template text, target_values jsonb)
returns text
language plpgsql
immutable
as $$
declare
  v_result text := coalesce(target_template, '');
  v_key text;
  v_value text;
begin
  for v_key, v_value in
    select key, value from jsonb_each_text(coalesce(target_values, '{}'::jsonb))
  loop
    v_result := replace(
      v_result,
      '{{' || v_key || '}}',
      replace(replace(coalesce(v_value, ''), '{', ''), '}', '')
    );
  end loop;
  return regexp_replace(v_result, '\{\{\s*[A-Za-z0-9_.]+\s*\}\}', '', 'g');
end;
$$;

create or replace function gestor_private.collection_effective_settings(target_organization_id uuid)
returns table (
  enabled boolean,
  timezone text,
  send_window_start_hour integer,
  send_window_end_hour integer,
  require_whatsapp_opt_in boolean,
  portal_base_url text,
  configured_portal_base_url text,
  customized boolean
)
language sql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select
    coalesce(s.enabled, true),
    coalesce(s.timezone, o.timezone, 'America/Sao_Paulo'),
    coalesce(s.send_window_start_hour, 8),
    coalesce(s.send_window_end_hour, 20),
    coalesce(s.require_whatsapp_opt_in, true),
    coalesce(
      nullif(s.portal_base_url, ''),
      (
        select 'https://' || d.hostname::text
        from gestor.tenant_domains d
        where d.organization_id = o.id
          and d.domain_type in ('PAYMENT_PORTAL', 'PORTAL')
        order by d.is_primary desc,
          case d.domain_type when 'PAYMENT_PORTAL' then 0 else 1 end,
          d.created_at
        limit 1
      )
    ),
    s.portal_base_url,
    s.organization_id is not null
  from gestor.organizations o
  left join gestor.collection_cadence_settings s on s.organization_id = o.id
  where o.id = target_organization_id;
$$;

-- Passos configurados (inclusive desligados): os da organização para cada
-- tipo que ela personalizou; os globais para os demais.
create or replace function gestor_private.collection_configured_steps(target_organization_id uuid)
returns setof gestor.collection_cadence_steps
language sql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select s.*
  from gestor.collection_cadence_steps s
  where s.organization_id = target_organization_id
     or (
       s.organization_id is null
       and not exists (
         select 1
         from gestor.collection_cadence_steps o
         where o.organization_id = target_organization_id
           and o.cadence_kind = s.cadence_kind
       )
     );
$$;

create or replace function gestor_private.collection_effective_steps(
  target_organization_id uuid,
  target_kind text
)
returns setof gestor.collection_cadence_steps
language sql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select s.*
  from gestor_private.collection_configured_steps(target_organization_id) s
  where s.cadence_kind = target_kind
    and s.enabled
  order by s.offset_days, s.sort_order;
$$;

-- Motivo de bloqueio do canal, ou null quando pode enviar.
create or replace function gestor_private.collection_channel_block_reason(
  target_organization_id uuid,
  target_counterparty_id uuid,
  target_person_id uuid,
  target_customer_account_id uuid,
  target_channel text,
  target_require_whatsapp_opt_in boolean
)
returns text
language sql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
  with prefs as (
    select np.enabled, nullif(btrim(np.consent_reference), '') as consent_reference
    from gestor.notification_preferences np
    where np.organization_id = target_organization_id
      and np.channel = target_channel
      and np.category in ('COLLECTION', 'TRANSACTIONAL')
      and (
        np.counterparty_id = target_counterparty_id
        or (target_person_id is not null and np.person_id = target_person_id)
        or (target_customer_account_id is not null and np.customer_account_id = target_customer_account_id)
      )
  )
  select case
    when exists (select 1 from prefs where not prefs.enabled) then 'OPT_OUT'
    when target_channel = 'WHATSAPP'
      and target_require_whatsapp_opt_in
      and not exists (select 1 from prefs where prefs.enabled and prefs.consent_reference is not null)
      then 'SEM_OPT_IN'
    else null
  end;
$$;

create or replace function gestor_private.collection_message_values(
  target_dispatch_id uuid,
  target_as_of date
)
returns jsonb
language sql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select jsonb_build_object(
    'customer.firstName', coalesce(nullif(split_part(btrim(cp.display_name), ' ', 1), ''), 'cliente'),
    'organization.name', coalesce(nullif(b.short_name, ''), o.trade_name),
    'installment.label', case
      when p.installment_count is not null then i.sequence::text || ' de ' || p.installment_count::text
      else 'nº ' || i.sequence::text
    end,
    'installment.dueDate', to_char(i.due_date, 'DD/MM/YYYY'),
    'installment.daysLate', greatest(target_as_of - i.due_date, 0)::text,
    'amount.original', gestor_private.collection_format_brl(calc.principal_balance_cents),
    'amount.lateFee', gestor_private.collection_format_brl(calc.late_fee_cents),
    'amount.interest', gestor_private.collection_format_brl(calc.interest_cents),
    'amount.updated', gestor_private.collection_format_brl(calc.updated_amount_cents),
    'links.secondCopy', coalesce(rtrim(st.portal_base_url, '/'), '') || '/segunda-via'
  )
  from gestor.collection_dispatches cd
  join gestor.receivable_installments i on i.id = cd.receivable_installment_id
  join gestor.receivable_plans p on p.id = i.receivable_plan_id
  join gestor.counterparties cp on cp.id = p.counterparty_id
  join gestor.organizations o on o.id = cd.organization_id
  left join gestor.tenant_branding b on b.organization_id = o.id
  cross join lateral gestor_private.calculate_receivable_amount(i.id, target_as_of) calc
  cross join lateral gestor_private.collection_effective_settings(cd.organization_id) st
  where cd.id = target_dispatch_id;
$$;

create or replace function gestor_private.collection_workflow_version(target_organization_id uuid)
returns uuid
language sql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select v.id
  from gestor.workflow_definitions d
  join gestor.workflow_versions v on v.workflow_definition_id = d.id
  where d.code = 'COLLECTION_CADENCE'
    and d.status = 'ACTIVE'
    and v.status = 'ACTIVE'
    and (d.organization_id = target_organization_id or d.organization_id is null)
  order by d.organization_id nulls last, v.version desc
  limit 1;
$$;

-- Garante a instância do workflow da parcela. Devolve null quando não há
-- versão ativa ou a instância já terminou (a régua então executa direto).
create or replace function gestor_private.collection_workflow_instance(
  target_organization_id uuid,
  target_installment_id uuid,
  target_context jsonb
)
returns gestor.workflow_instances
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_version_id uuid := gestor_private.collection_workflow_version(target_organization_id);
  v_instance gestor.workflow_instances%rowtype;
begin
  if v_version_id is null then
    return null;
  end if;

  insert into gestor.workflow_instances (
    organization_id, workflow_version_id, entity_type, entity_id,
    current_state_code, context_snapshot
  ) values (
    target_organization_id, v_version_id, 'RECEIVABLE_INSTALLMENT', target_installment_id,
    'IN_CADENCE', coalesce(target_context, '{}'::jsonb)
  )
  on conflict (workflow_version_id, entity_type, entity_id) do nothing;

  select * into v_instance
  from gestor.workflow_instances
  where workflow_version_id = v_version_id
    and entity_type = 'RECEIVABLE_INSTALLMENT'
    and entity_id = target_installment_id;

  if v_instance.status <> 'ACTIVE' then
    return null;
  end if;
  return v_instance;
end;
$$;

-- -----------------------------------------------------------------------------
-- 7. Ações executadas pelo workflow-worker (idempotentes)
-- -----------------------------------------------------------------------------

create or replace function gestor.command_queue_collection_messages(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_dispatch gestor.collection_dispatches%rowtype;
  v_installment gestor.receivable_installments%rowtype;
  v_counterparty gestor.counterparties%rowtype;
  v_account_id uuid;
  v_settings record;
  v_now timestamptz := coalesce(nullif(input->>'now', '')::timestamptz, timezone('utc', now()));
  v_as_of date;
  v_values jsonb;
  v_channel text;
  v_reason text;
  v_ciphertext text;
  v_masked text;
  v_hash text;
  v_template gestor.notification_templates%rowtype;
  v_message_id uuid;
  v_outcome jsonb := '{}'::jsonb;
  v_message_ids uuid[] := '{}'::uuid[];
begin
  select * into v_dispatch
  from gestor.collection_dispatches
  where id = nullif(input->>'dispatchId', '')::uuid
  for update;
  if not found then
    raise exception 'collection dispatch not found';
  end if;

  if v_dispatch.messages_queued_at is not null then
    return jsonb_build_object('dispatchId', v_dispatch.id, 'duplicate', true, 'outcome', v_dispatch.outcome);
  end if;
  if not v_dispatch.send_messages or v_dispatch.status <> 'DISPATCHED' then
    return jsonb_build_object('dispatchId', v_dispatch.id, 'queued', 0, 'reason', 'SEM_ENVIO');
  end if;

  select * into v_installment
  from gestor.receivable_installments
  where id = v_dispatch.receivable_installment_id;
  if not gestor_private.collection_installment_open(
    v_installment.status, v_installment.original_amount_cents, v_installment.paid_amount_cents
  ) then
    update gestor.collection_dispatches
    set outcome = outcome || jsonb_build_object('messages', 'PARCELA_ENCERRADA'),
        messages_queued_at = v_now
    where id = v_dispatch.id;
    return jsonb_build_object('dispatchId', v_dispatch.id, 'queued', 0, 'reason', 'PARCELA_ENCERRADA');
  end if;

  select cp.* into v_counterparty
  from gestor.receivable_plans p
  join gestor.counterparties cp on cp.id = p.counterparty_id
  where p.id = v_installment.receivable_plan_id;

  select ca.id into v_account_id
  from gestor.customer_accounts ca
  where ca.organization_id = v_dispatch.organization_id
    and ca.counterparty_id = v_counterparty.id
  limit 1;

  select * into v_settings from gestor_private.collection_effective_settings(v_dispatch.organization_id);
  v_as_of := (v_now at time zone v_settings.timezone)::date;
  v_values := gestor_private.collection_message_values(v_dispatch.id, v_as_of);

  foreach v_channel in array v_dispatch.channels
  loop
    if v_channel = 'WHATSAPP' then
      v_ciphertext := nullif(v_counterparty.billing_contact_ciphertext, '');
      v_masked := v_counterparty.billing_contact_masked;
      v_hash := v_counterparty.billing_contact_hash;
    else
      v_ciphertext := nullif(v_counterparty.billing_email_ciphertext, '');
      v_masked := v_counterparty.billing_email_masked;
      v_hash := null;
    end if;

    v_reason := gestor_private.collection_channel_block_reason(
      v_dispatch.organization_id, v_counterparty.id, v_counterparty.person_id,
      v_account_id, v_channel, v_settings.require_whatsapp_opt_in
    );
    if v_reason is null and v_ciphertext is null then
      v_reason := 'SEM_CONTATO';
    end if;

    if v_reason is null then
      select * into v_template
      from gestor.notification_templates t
      where t.code = v_dispatch.template_code
        and t.channel = v_channel
        and t.locale = 'pt-BR'
        and t.status = 'ACTIVE'
        and (t.organization_id = v_dispatch.organization_id or t.organization_id is null)
      order by t.organization_id nulls last
      limit 1;
      if not found then
        v_reason := 'SEM_TEMPLATE';
      end if;
    end if;

    if v_reason is not null then
      v_outcome := v_outcome || jsonb_build_object(
        v_channel, jsonb_build_object('status', 'SUPPRESSED', 'reason', v_reason)
      );
      continue;
    end if;

    v_message_id := null;
    insert into gestor.notification_messages (
      organization_id, template_id, idempotency_key, event_type,
      aggregate_type, aggregate_id, customer_account_id, channel,
      destination_ciphertext, destination_hash, destination_masked,
      subject, body_text, status, scheduled_at, metadata
    ) values (
      v_dispatch.organization_id,
      v_template.id,
      'collection:' || v_installment.id::text || ':' || v_dispatch.step_code::text || ':' || v_channel,
      'collection.cadence.step',
      'RECEIVABLE_INSTALLMENT',
      v_installment.id,
      v_account_id,
      v_channel,
      v_ciphertext,
      v_hash,
      coalesce(nullif(v_masked, ''), '***'),
      nullif(gestor_private.render_collection_template(v_template.subject_template, v_values), ''),
      gestor_private.render_collection_template(v_template.body_text_template, v_values),
      'QUEUED',
      greatest(v_dispatch.scheduled_at, v_now),
      jsonb_build_object(
        'source', 'COLLECTION_CADENCE',
        'dispatchId', v_dispatch.id,
        'installmentId', v_installment.id,
        'stepCode', v_dispatch.step_code,
        'plannedDate', v_dispatch.planned_date,
        'templateCode', v_dispatch.template_code,
        'deliveryProvider', case when v_channel = 'WHATSAPP' then 'EVA' else 'ADAPTER' end
      )
    )
    on conflict (organization_id, idempotency_key) do nothing
    returning id into v_message_id;

    if v_message_id is null then
      select id into v_message_id
      from gestor.notification_messages
      where organization_id = v_dispatch.organization_id
        and idempotency_key = 'collection:' || v_installment.id::text || ':' || v_dispatch.step_code::text || ':' || v_channel;
    end if;

    v_message_ids := v_message_ids || v_message_id;
    v_outcome := v_outcome || jsonb_build_object(
      v_channel, jsonb_build_object('status', 'QUEUED', 'messageId', v_message_id)
    );
  end loop;

  update gestor.collection_dispatches
  set outcome = outcome || jsonb_build_object('channels', v_outcome),
      notification_message_ids = v_message_ids,
      messages_queued_at = v_now
  where id = v_dispatch.id;

  return jsonb_build_object(
    'dispatchId', v_dispatch.id,
    'queued', cardinality(v_message_ids),
    'channels', v_outcome
  );
end;
$$;

create or replace function gestor.command_create_collection_task(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_dispatch gestor.collection_dispatches%rowtype;
  v_installment gestor.receivable_installments%rowtype;
  v_plan gestor.receivable_plans%rowtype;
  v_agreement_number text;
  v_counterparty_id uuid;
  v_account_id uuid;
  v_settings record;
  v_now timestamptz := coalesce(nullif(input->>'now', '')::timestamptz, timezone('utc', now()));
  v_calc record;
  v_label text;
  v_title text;
  v_description text;
  v_task_id uuid;
  v_issue_id uuid;
begin
  select * into v_dispatch
  from gestor.collection_dispatches
  where id = nullif(input->>'dispatchId', '')::uuid
  for update;
  if not found then
    raise exception 'collection dispatch not found';
  end if;

  if v_dispatch.task_created_at is not null then
    return jsonb_build_object(
      'dispatchId', v_dispatch.id, 'duplicate', true,
      'taskId', v_dispatch.customer_task_id, 'issueId', v_dispatch.operational_issue_id
    );
  end if;
  if v_dispatch.action not in ('NOTIFY_AND_TASK', 'MANUAL_REVIEW') or v_dispatch.status <> 'DISPATCHED' then
    return jsonb_build_object('dispatchId', v_dispatch.id, 'created', false, 'reason', 'SEM_TAREFA');
  end if;

  select * into v_installment
  from gestor.receivable_installments
  where id = v_dispatch.receivable_installment_id;
  if not gestor_private.collection_installment_open(
    v_installment.status, v_installment.original_amount_cents, v_installment.paid_amount_cents
  ) then
    update gestor.collection_dispatches
    set outcome = outcome || jsonb_build_object('task', 'PARCELA_ENCERRADA'),
        task_created_at = v_now
    where id = v_dispatch.id;
    return jsonb_build_object('dispatchId', v_dispatch.id, 'created', false, 'reason', 'PARCELA_ENCERRADA');
  end if;

  select * into v_plan from gestor.receivable_plans where id = v_installment.receivable_plan_id;
  select ag.number, ag.counterparty_id into v_agreement_number, v_counterparty_id
  from gestor.asset_agreements ag
  where ag.id = v_plan.agreement_id;

  select ca.id into v_account_id
  from gestor.customer_accounts ca
  where ca.organization_id = v_dispatch.organization_id
    and ca.counterparty_id = coalesce(v_plan.counterparty_id, v_counterparty_id)
  limit 1;

  select * into v_settings from gestor_private.collection_effective_settings(v_dispatch.organization_id);
  select * into v_calc
  from gestor_private.calculate_receivable_amount(v_installment.id, (v_now at time zone v_settings.timezone)::date);

  v_label := case
    when v_plan.installment_count is not null
      then 'Parcela ' || v_installment.sequence || ' de ' || v_plan.installment_count
    else 'Parcela nº ' || v_installment.sequence
  end;
  v_title := case v_dispatch.action
    when 'MANUAL_REVIEW' then 'Revisão manual de cobrança'
    else 'Cobrar parcela em atraso'
  end || ' — ' || v_agreement_number;
  v_description := v_label || ' do contrato ' || v_agreement_number
    || ' venceu em ' || to_char(v_installment.due_date, 'DD/MM/YYYY')
    || '. Valor atualizado: ' || gestor_private.collection_format_brl(v_calc.updated_amount_cents)
    || '. Passo ' || v_dispatch.step_code || ' da régua de cobrança.';

  if v_account_id is not null then
    insert into gestor.customer_tasks (
      organization_id, customer_account_id, title, description, task_type, priority, status, due_at
    ) values (
      v_dispatch.organization_id, v_account_id, v_title, v_description,
      case v_dispatch.action when 'MANUAL_REVIEW' then 'MANUAL_REVIEW' else 'COLLECTION' end,
      case v_dispatch.action when 'MANUAL_REVIEW' then 'URGENT' else 'HIGH' end,
      'OPEN',
      v_now + interval '1 day'
    )
    returning id into v_task_id;
  end if;

  -- Revisão manual sempre abre pendência operacional; a tarefa de cobrança
  -- também abre quando não existe conta 360 para receber a tarefa.
  if v_dispatch.action = 'MANUAL_REVIEW' or v_task_id is null then
    insert into gestor.operational_issues (
      organization_id, issue_type, severity, entity_type, entity_id,
      title, description, metadata
    ) values (
      v_dispatch.organization_id,
      'MANUAL_REVIEW_REQUIRED',
      case v_dispatch.action when 'MANUAL_REVIEW' then 'HIGH' else 'MEDIUM' end,
      'RECEIVABLE_INSTALLMENT',
      v_installment.id,
      v_title,
      v_description,
      jsonb_build_object(
        'source', 'COLLECTION_CADENCE',
        'dispatchId', v_dispatch.id,
        'stepCode', v_dispatch.step_code,
        'customerTaskId', v_task_id
      )
    )
    returning id into v_issue_id;
  end if;

  update gestor.collection_dispatches
  set customer_task_id = v_task_id,
      operational_issue_id = v_issue_id,
      task_created_at = v_now,
      outcome = outcome || jsonb_build_object('task', jsonb_build_object('taskId', v_task_id, 'issueId', v_issue_id))
  where id = v_dispatch.id;

  return jsonb_build_object(
    'dispatchId', v_dispatch.id, 'created', true, 'taskId', v_task_id, 'issueId', v_issue_id
  );
end;
$$;

-- -----------------------------------------------------------------------------
-- 8. Execução da régua (scheduled-jobs-worker, job RUN_COLLECTION_CADENCE)
-- -----------------------------------------------------------------------------

create or replace function gestor.command_run_collection_cadence(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_org uuid := nullif(input->>'organizationId', '')::uuid;
  v_now timestamptz := coalesce(nullif(input->>'now', '')::timestamptz, timezone('utc', now()));
  v_batch integer := least(greatest(coalesce((input->>'batchSize')::integer, 200), 1), 1000);
  v_settings record;
  v_local timestamp;
  v_today date;
  v_hour integer;
  v_row record;
  v_dispatch gestor.collection_dispatches%rowtype;
  v_installment gestor.receivable_installments%rowtype;
  v_plan gestor.receivable_plans%rowtype;
  v_account_id uuid;
  v_instance gestor.workflow_instances%rowtype;
  v_planned_date date;
  v_window_start timestamptz;
  v_before_end boolean;
  v_sends boolean;
  v_send boolean;
  v_status text;
  v_reason text;
  v_scheduled_at timestamptz;
  v_transition text;
  v_event jsonb;
  v_planned integer := 0;
  v_skipped integer := 0;
  v_dispatched integer := 0;
  v_cancelled integer := 0;
begin
  if v_org is null then
    raise exception 'organizationId is required';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('collection-cadence:' || v_org::text, 0));

  select * into v_settings from gestor_private.collection_effective_settings(v_org);
  if not found then
    raise exception 'organization not found';
  end if;
  if not v_settings.enabled then
    return jsonb_build_object('organizationId', v_org, 'enabled', false);
  end if;

  v_local := v_now at time zone v_settings.timezone;
  v_today := v_local::date;
  v_hour := extract(hour from v_local)::integer;

  -- Planejamento: só passos cuja data local já chegou e que ainda não existem.
  for v_row in
    select
      i.id as installment_id,
      i.due_date,
      gestor_private.collection_cadence_kind(p.frequency) as cadence_kind,
      s.step_code,
      s.offset_days,
      s.action,
      s.channels,
      s.template_code
    from gestor.receivable_installments i
    join gestor.receivable_plans p on p.id = i.receivable_plan_id
    join gestor.asset_agreements ag on ag.id = p.agreement_id
    cross join lateral gestor_private.collection_effective_steps(v_org, gestor_private.collection_cadence_kind(p.frequency)) s
    where i.organization_id = v_org
      and gestor_private.collection_installment_open(i.status, i.original_amount_cents, i.paid_amount_cents)
      and p.status = 'ACTIVE'
      and ag.status in ('ACTIVE', 'OVERDUE')
      and i.due_date >= v_today - 120
      and i.due_date + s.offset_days <= v_today
      and not exists (
        select 1
        from gestor.collection_dispatches cd
        where cd.receivable_installment_id = i.id
          and cd.step_code = s.step_code
      )
    order by i.due_date, s.offset_days
  loop
    v_planned_date := v_row.due_date + v_row.offset_days;
    v_window_start := (v_planned_date + make_time(v_settings.send_window_start_hour, 0, 0))
      at time zone v_settings.timezone;
    v_before_end := v_planned_date = v_today and v_hour < v_settings.send_window_end_hour;
    v_sends := v_row.action <> 'MANUAL_REVIEW' and cardinality(v_row.channels) > 0;

    if v_row.action = 'NOTIFY' and not v_before_end then
      v_status := 'SKIPPED';
      v_reason := 'JANELA_PERDIDA';
    elsif v_row.action <> 'NOTIFY' and v_planned_date < v_today - 30 then
      v_status := 'SKIPPED';
      v_reason := 'FORA_DO_PRAZO';
    else
      v_status := 'SCHEDULED';
      v_reason := null;
    end if;
    v_scheduled_at := case
      when v_before_end and v_sends and v_now < v_window_start then v_window_start
      else v_now
    end;

    insert into gestor.collection_dispatches (
      organization_id, receivable_installment_id, cadence_kind, step_code, offset_days,
      action, channels, template_code, due_date, planned_date, scheduled_at,
      status, status_reason
    ) values (
      v_org, v_row.installment_id, v_row.cadence_kind, v_row.step_code, v_row.offset_days,
      v_row.action, v_row.channels, v_row.template_code, v_row.due_date, v_planned_date, v_scheduled_at,
      v_status, v_reason
    )
    on conflict (receivable_installment_id, step_code) do nothing;

    if found then
      if v_status = 'SKIPPED' then v_skipped := v_skipped + 1; else v_planned := v_planned + 1; end if;
    end if;
  end loop;

  -- Execução dos passos vencidos.
  for v_dispatch in
    select cd.*
    from gestor.collection_dispatches cd
    where cd.organization_id = v_org
      and cd.status = 'SCHEDULED'
      and cd.scheduled_at <= v_now
    order by cd.scheduled_at, cd.planned_date, cd.offset_days, cd.created_at
    limit v_batch
    for update skip locked
  loop
    select * into v_installment
    from gestor.receivable_installments
    where id = v_dispatch.receivable_installment_id;

    if not gestor_private.collection_installment_open(
      v_installment.status, v_installment.original_amount_cents, v_installment.paid_amount_cents
    ) then
      update gestor.collection_dispatches
      set status = 'CANCELLED',
          status_reason = case
            when v_installment.status = 'PAID'
              or v_installment.paid_amount_cents >= v_installment.original_amount_cents
              then 'PARCELA_PAGA'
            else 'PARCELA_ENCERRADA'
          end
      where id = v_dispatch.id;
      v_cancelled := v_cancelled + 1;
      continue;
    end if;

    v_send := v_dispatch.action <> 'MANUAL_REVIEW'
      and cardinality(v_dispatch.channels) > 0
      and v_dispatch.planned_date = v_today
      and v_hour >= v_settings.send_window_start_hour
      and v_hour < v_settings.send_window_end_hour;

    if v_dispatch.action = 'NOTIFY' and not v_send then
      if v_dispatch.planned_date = v_today and v_hour < v_settings.send_window_start_hour then
        continue;
      end if;
      update gestor.collection_dispatches
      set status = 'SKIPPED', status_reason = 'JANELA_PERDIDA'
      where id = v_dispatch.id;
      v_skipped := v_skipped + 1;
      continue;
    end if;

    select * into v_plan from gestor.receivable_plans where id = v_installment.receivable_plan_id;
    select ca.id into v_account_id
    from gestor.customer_accounts ca
    where ca.organization_id = v_org and ca.counterparty_id = v_plan.counterparty_id
    limit 1;

    v_instance := gestor_private.collection_workflow_instance(
      v_org,
      v_installment.id,
      jsonb_build_object(
        'installmentId', v_installment.id,
        'receivablePlanId', v_plan.id,
        'counterpartyId', v_plan.counterparty_id,
        'customerAccountId', v_account_id
      )
    );

    -- Revisão manual em andamento suspende os passos automáticos.
    if v_instance.id is not null and v_instance.current_state_code = 'UNDER_REVIEW' then
      update gestor.collection_dispatches
      set status = 'SKIPPED',
          status_reason = case when v_dispatch.action = 'MANUAL_REVIEW' then 'JA_EM_REVISAO' else 'EM_REVISAO_MANUAL' end,
          workflow_instance_id = v_instance.id
      where id = v_dispatch.id;
      v_skipped := v_skipped + 1;
      continue;
    end if;

    update gestor.collection_dispatches
    set status = 'DISPATCHED',
        send_messages = v_send,
        dispatched_at = v_now,
        workflow_instance_id = v_instance.id,
        outcome = outcome || case
          when v_dispatch.action = 'NOTIFY_AND_TASK' and not v_send
            then jsonb_build_object('messages', 'JANELA_PERDIDA')
          else '{}'::jsonb
        end
    where id = v_dispatch.id;
    v_dispatched := v_dispatched + 1;

    if v_instance.id is not null then
      v_transition := case v_dispatch.action
        when 'NOTIFY' then 'SEND_REMINDER'
        when 'NOTIFY_AND_TASK' then 'START_COLLECTION'
        else 'REQUEST_MANUAL_REVIEW'
      end;
      v_event := gestor_private.apply_workflow_transition(
        v_instance.id,
        v_transition,
        null,
        'collection:' || v_dispatch.id::text,
        jsonb_build_object(
          'dispatchId', v_dispatch.id,
          'installmentId', v_installment.id,
          'stepCode', v_dispatch.step_code,
          'customerAccountId', v_account_id,
          'sendMessages', v_send
        )
      );
      update gestor.collection_dispatches
      set workflow_event_id = (v_event->>'eventId')::uuid
      where id = v_dispatch.id;
    else
      -- Sem workflow ativo: executa as mesmas ações na hora.
      if v_dispatch.action in ('NOTIFY', 'NOTIFY_AND_TASK') and v_send then
        perform gestor.command_queue_collection_messages(
          jsonb_build_object('dispatchId', v_dispatch.id, 'now', v_now)
        );
      end if;
      if v_dispatch.action in ('NOTIFY_AND_TASK', 'MANUAL_REVIEW') then
        perform gestor.command_create_collection_task(
          jsonb_build_object('dispatchId', v_dispatch.id, 'now', v_now)
        );
      end if;
    end if;
  end loop;

  return jsonb_build_object(
    'organizationId', v_org,
    'enabled', true,
    'localDate', v_today,
    'planned', v_planned,
    'skipped', v_skipped,
    'dispatched', v_dispatched,
    'cancelled', v_cancelled
  );
end;
$$;

-- -----------------------------------------------------------------------------
-- 9. Portão do notification-worker: decide na hora do envio.
-- SEND: envia. DEFER: volta para a fila no início da janela. CANCEL: cancela.
-- -----------------------------------------------------------------------------

create or replace function gestor.collection_message_gate(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_now timestamptz := coalesce(nullif(input->>'now', '')::timestamptz, timezone('utc', now()));
  v_message gestor.notification_messages%rowtype;
  v_dispatch gestor.collection_dispatches%rowtype;
  v_installment gestor.receivable_installments%rowtype;
  v_counterparty gestor.counterparties%rowtype;
  v_settings record;
  v_local timestamp;
  v_reason text;
  v_defer_until timestamptz;
begin
  select * into v_message
  from gestor.notification_messages
  where id = nullif(input->>'messageId', '')::uuid
  for update;
  if not found then
    raise exception 'notification message not found';
  end if;
  if coalesce(v_message.metadata->>'source', '') <> 'COLLECTION_CADENCE' then
    return jsonb_build_object('decision', 'SEND');
  end if;

  select * into v_dispatch
  from gestor.collection_dispatches
  where id = nullif(v_message.metadata->>'dispatchId', '')::uuid;
  select * into v_installment
  from gestor.receivable_installments
  where id = v_dispatch.receivable_installment_id;
  select cp.* into v_counterparty
  from gestor.receivable_plans p
  join gestor.counterparties cp on cp.id = p.counterparty_id
  where p.id = v_installment.receivable_plan_id;
  select * into v_settings from gestor_private.collection_effective_settings(v_message.organization_id);
  v_local := v_now at time zone v_settings.timezone;

  if v_dispatch.id is null or v_installment.id is null then
    v_reason := 'PASSO_INEXISTENTE';
  elsif not gestor_private.collection_installment_open(
    v_installment.status, v_installment.original_amount_cents, v_installment.paid_amount_cents
  ) then
    v_reason := case
      when v_installment.status = 'PAID'
        or v_installment.paid_amount_cents >= v_installment.original_amount_cents
        then 'PARCELA_PAGA'
      else 'PARCELA_ENCERRADA'
    end;
  elsif v_dispatch.status = 'CANCELLED' then
    v_reason := coalesce(v_dispatch.status_reason, 'PASSO_CANCELADO');
  elsif not v_settings.enabled then
    v_reason := 'REGUA_DESLIGADA';
  elsif v_local::date <> v_dispatch.planned_date
     or extract(hour from v_local)::integer >= v_settings.send_window_end_hour then
    v_reason := 'JANELA_PERDIDA';
  else
    v_reason := gestor_private.collection_channel_block_reason(
      v_message.organization_id, v_counterparty.id, v_counterparty.person_id,
      v_message.customer_account_id, v_message.channel, v_settings.require_whatsapp_opt_in
    );
  end if;

  if v_reason is not null then
    update gestor.notification_messages
    set status = 'CANCELLED',
        metadata = metadata || jsonb_build_object('cancelReason', v_reason, 'cancelledAt', v_now)
    where id = v_message.id;
    return jsonb_build_object('decision', 'CANCEL', 'reason', v_reason);
  end if;

  if extract(hour from v_local)::integer < v_settings.send_window_start_hour then
    v_defer_until := (v_local::date + make_time(v_settings.send_window_start_hour, 0, 0))
      at time zone v_settings.timezone;
    -- A reserva do worker contou uma tentativa; adiar não consome tentativa.
    update gestor.notification_messages
    set status = 'QUEUED',
        scheduled_at = v_defer_until,
        metadata = metadata || jsonb_build_object(
          'attempts', greatest(coalesce((metadata->>'attempts')::integer, 1) - 1, 0)
        )
    where id = v_message.id;
    return jsonb_build_object('decision', 'DEFER', 'reason', 'FORA_DO_HORARIO', 'deferUntil', v_defer_until);
  end if;

  return jsonb_build_object('decision', 'SEND');
end;
$$;

-- -----------------------------------------------------------------------------
-- 10. Parada ao receber baixa
-- -----------------------------------------------------------------------------

create or replace function gestor_private.stop_collection_cadence(
  target_installment_id uuid,
  target_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_dispatches integer;
  v_messages integer;
  v_actions integer;
  v_instance gestor.workflow_instances%rowtype;
begin
  update gestor.collection_dispatches
  set status = 'CANCELLED', status_reason = target_reason
  where receivable_installment_id = target_installment_id
    and status = 'SCHEDULED';
  get diagnostics v_dispatches = row_count;

  update gestor.notification_messages
  set status = 'CANCELLED',
      metadata = metadata || jsonb_build_object('cancelReason', target_reason)
  where aggregate_type = 'RECEIVABLE_INSTALLMENT'
    and aggregate_id = target_installment_id
    and metadata->>'source' = 'COLLECTION_CADENCE'
    and status in ('QUEUED', 'FAILED');
  get diagnostics v_messages = row_count;

  select wi.* into v_instance
  from gestor.workflow_instances wi
  join gestor.workflow_versions v on v.id = wi.workflow_version_id
  join gestor.workflow_definitions d on d.id = v.workflow_definition_id
  where d.code = 'COLLECTION_CADENCE'
    and wi.entity_type = 'RECEIVABLE_INSTALLMENT'
    and wi.entity_id = target_installment_id
    and wi.status = 'ACTIVE'
  limit 1;

  v_actions := 0;
  if v_instance.id is not null then
    update gestor.workflow_action_runs ar
    set status = 'CANCELLED',
        last_error = 'collection stopped: ' || target_reason,
        completed_at = timezone('utc', now())
    from gestor.workflow_events we
    where we.id = ar.workflow_event_id
      and we.workflow_instance_id = v_instance.id
      and ar.status in ('PENDING', 'RETRY');
    get diagnostics v_actions = row_count;

    perform gestor_private.apply_workflow_transition(
      v_instance.id,
      case
        when v_instance.current_state_code = 'UNDER_REVIEW' then
          case when target_reason = 'PARCELA_PAGA' then 'SETTLE_AFTER_REVIEW' else 'CLOSE_AFTER_REVIEW' end
        else
          case when target_reason = 'PARCELA_PAGA' then 'SETTLE' else 'CLOSE' end
      end,
      null,
      'collection-stop:' || target_installment_id::text,
      jsonb_build_object('reason', target_reason)
    );
  end if;

  return jsonb_build_object(
    'dispatchesCancelled', v_dispatches,
    'messagesCancelled', v_messages,
    'actionsCancelled', v_actions
  );
end;
$$;

create or replace function gestor_private.collection_stop_on_settlement()
returns trigger
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
begin
  if gestor_private.collection_installment_open(old.status, old.original_amount_cents, old.paid_amount_cents)
     and not gestor_private.collection_installment_open(new.status, new.original_amount_cents, new.paid_amount_cents)
  then
    begin
      perform gestor_private.stop_collection_cadence(
        new.id,
        case
          when new.status = 'PAID' or new.paid_amount_cents >= new.original_amount_cents
            then 'PARCELA_PAGA'
          else 'PARCELA_ENCERRADA'
        end
      );
    exception when others then
      -- A baixa nunca falha por causa da régua; o portão do envio e as ações
      -- revalidam a parcela antes de enviar ou criar tarefa.
      raise warning 'collection cadence stop failed for installment %: %', new.id, sqlerrm;
    end;
  end if;
  return new;
end;
$$;

drop trigger if exists receivable_installments_collection_stop on gestor.receivable_installments;
create trigger receivable_installments_collection_stop
after update of status, paid_amount_cents on gestor.receivable_installments
for each row execute function gestor_private.collection_stop_on_settlement();

-- -----------------------------------------------------------------------------
-- 11. Comandos da tela
-- -----------------------------------------------------------------------------

create or replace function gestor.collection_cadence_effective(target_organization_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  v_settings record;
  v_steps jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role'
     and not (gestor_private.is_active_member(target_organization_id) or gestor_private.is_platform_member(null)) then
    raise exception 'Acesso negado à régua de cobrança' using errcode = '42501';
  end if;

  select * into v_settings from gestor_private.collection_effective_settings(target_organization_id);
  if not found then
    raise exception 'Organização não encontrada';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
      'cadenceKind', s.cadence_kind,
      'stepCode', s.step_code,
      'offsetDays', s.offset_days,
      'action', s.action,
      'channels', to_jsonb(s.channels),
      'templateCode', s.template_code,
      'enabled', s.enabled,
      'sortOrder', s.sort_order,
      'custom', s.organization_id is not null
    ) order by s.cadence_kind, s.offset_days, s.sort_order), '[]'::jsonb)
    into v_steps
  from gestor_private.collection_configured_steps(target_organization_id) s;

  return jsonb_build_object(
    'organizationId', target_organization_id,
    'settings', jsonb_build_object(
      'enabled', v_settings.enabled,
      'timezone', v_settings.timezone,
      'sendWindowStartHour', v_settings.send_window_start_hour,
      'sendWindowEndHour', v_settings.send_window_end_hour,
      'requireWhatsappOptIn', v_settings.require_whatsapp_opt_in,
      'portalBaseUrl', v_settings.configured_portal_base_url,
      'resolvedPortalBaseUrl', v_settings.portal_base_url,
      'customized', v_settings.customized
    ),
    'steps', v_steps
  );
end;
$$;

create or replace function gestor.command_save_collection_cadence(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  v_org uuid := nullif(input->>'organizationId', '')::uuid;
  v_settings jsonb := coalesce(input->'settings', '{}'::jsonb);
  v_timezone text := coalesce(nullif(v_settings->>'timezone', ''), 'America/Sao_Paulo');
  v_start integer := coalesce((v_settings->>'sendWindowStartHour')::integer, 8);
  v_end integer := coalesce((v_settings->>'sendWindowEndHour')::integer, 20);
  v_portal text := nullif(btrim(coalesce(v_settings->>'portalBaseUrl', '')), '');
  v_step jsonb;
  v_kind text;
  v_offset integer;
  v_action text;
  v_channels text[];
  v_template text;
  v_code text;
  v_channel text;
  v_sort integer := 0;
begin
  if v_org is null then
    raise exception 'organizationId is required';
  end if;
  if coalesce(auth.role(), '') <> 'service_role'
     and not (
       gestor_private.has_permission(v_org, 'settings.write')
       or gestor_private.has_permission(v_org, 'admin.full')
     ) then
    raise exception 'Só o administrador do parceiro pode alterar a régua de cobrança'
      using errcode = '42501';
  end if;

  begin
    perform timezone(v_timezone, timezone('utc', now()));
  exception when others then
    raise exception 'Fuso horário inválido';
  end;
  if v_start < 0 or v_end > 24 or v_start >= v_end then
    raise exception 'A janela de envio precisa começar antes de terminar, entre 0h e 24h';
  end if;
  if v_portal is not null and v_portal !~ '^https://[^[:space:]/]+' then
    raise exception 'O endereço do portal precisa usar https';
  end if;

  insert into gestor.collection_cadence_settings (
    organization_id, enabled, timezone, send_window_start_hour, send_window_end_hour,
    require_whatsapp_opt_in, portal_base_url, updated_at, updated_by
  ) values (
    v_org,
    coalesce((v_settings->>'enabled')::boolean, true),
    v_timezone, v_start, v_end,
    coalesce((v_settings->>'requireWhatsappOptIn')::boolean, true),
    rtrim(v_portal, '/'),
    timezone('utc', now()),
    auth.uid()
  )
  on conflict (organization_id) do update
  set enabled = excluded.enabled,
      timezone = excluded.timezone,
      send_window_start_hour = excluded.send_window_start_hour,
      send_window_end_hour = excluded.send_window_end_hour,
      require_whatsapp_opt_in = excluded.require_whatsapp_opt_in,
      portal_base_url = excluded.portal_base_url,
      updated_at = excluded.updated_at,
      updated_by = excluded.updated_by;

  if jsonb_typeof(input->'steps') = 'array' then
    delete from gestor.collection_cadence_steps where organization_id = v_org;

    for v_step in select value from jsonb_array_elements(input->'steps')
    loop
      v_sort := v_sort + 1;
      v_kind := v_step->>'cadenceKind';
      v_offset := (v_step->>'offsetDays')::integer;
      v_action := v_step->>'action';
      v_template := nullif(btrim(coalesce(v_step->>'templateCode', '')), '');
      select coalesce(array_agg(distinct upper(value) order by upper(value)), '{}'::text[])
        into v_channels
      from jsonb_array_elements_text(coalesce(v_step->'channels', '[]'::jsonb));

      if v_kind not in ('INSTALLMENT', 'WEEKLY_RENTAL') then
        raise exception 'Tipo de régua inválido: %', v_kind;
      end if;
      if v_offset is null or v_offset < -30 or v_offset > 90 then
        raise exception 'Use entre 30 dias antes e 90 dias depois do vencimento';
      end if;
      if v_action not in ('NOTIFY', 'NOTIFY_AND_TASK', 'MANUAL_REVIEW') then
        raise exception 'Ação inválida: %', v_action;
      end if;
      if not (v_channels <@ array['WHATSAPP', 'EMAIL']::text[]) then
        raise exception 'Canal inválido';
      end if;

      if v_action = 'MANUAL_REVIEW' then
        v_channels := '{}'::text[];
        v_template := null;
      else
        if cardinality(v_channels) = 0 then
          raise exception 'Escolha pelo menos um canal para o aviso de % dias', v_offset;
        end if;
        if v_template is null then
          raise exception 'Escolha a mensagem do aviso de % dias', v_offset;
        end if;
        foreach v_channel in array v_channels
        loop
          if not exists (
            select 1 from gestor.notification_templates t
            where t.code = v_template
              and t.channel = v_channel
              and t.status = 'ACTIVE'
              and (t.organization_id = v_org or t.organization_id is null)
          ) then
            raise exception 'Mensagem % não existe para %', v_template, v_channel;
          end if;
        end loop;
      end if;

      v_code := upper(coalesce(
        nullif(btrim(coalesce(v_step->>'stepCode', '')), ''),
        case
          when v_offset = 0 then 'D_0'
          when v_offset < 0 then 'D_MINUS_' || (-v_offset)::text
          else 'D_PLUS_' || v_offset::text
        end
      ));
      if v_code !~ '^[A-Z0-9_]{2,40}$' then
        raise exception 'Código de passo inválido: %', v_code;
      end if;
      if exists (
        select 1 from gestor.collection_cadence_steps
        where organization_id = v_org and cadence_kind = v_kind and step_code = v_code
      ) then
        raise exception 'Passo repetido: %', v_code;
      end if;

      insert into gestor.collection_cadence_steps (
        organization_id, cadence_kind, step_code, offset_days, action,
        channels, template_code, enabled, sort_order
      ) values (
        v_org, v_kind, v_code, v_offset, v_action,
        v_channels, v_template, coalesce((v_step->>'enabled')::boolean, true), v_sort
      );
    end loop;
  end if;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, source, table_name, record_id, operation, new_data
  ) values (
    v_org, auth.uid(), 'COLLECTION_CADENCE', 'collection_cadence_settings', v_org::text, 'UPDATE',
    jsonb_build_object('settings', v_settings, 'steps', coalesce(input->'steps', 'null'::jsonb))
  );

  return gestor.collection_cadence_effective(v_org);
end;
$$;

-- Opt-in / opt-out de um cliente para a régua.
create or replace function gestor.command_set_collection_contact_preference(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  v_org uuid := nullif(input->>'organizationId', '')::uuid;
  v_counterparty_id uuid := nullif(input->>'counterpartyId', '')::uuid;
  v_channel text := upper(coalesce(input->>'channel', ''));
  v_enabled boolean := coalesce((input->>'enabled')::boolean, false);
  v_consent text := nullif(btrim(coalesce(input->>'consentReference', '')), '');
  v_id uuid;
begin
  if v_org is null or v_counterparty_id is null then
    raise exception 'organizationId and counterpartyId are required';
  end if;
  if coalesce(auth.role(), '') <> 'service_role'
     and not (
       gestor_private.has_permission(v_org, 'customers.write')
       or gestor_private.has_permission(v_org, 'receivables.write')
       or gestor_private.has_permission(v_org, 'settings.write')
     ) then
    raise exception 'Permissão para alterar contato de cobrança necessária' using errcode = '42501';
  end if;
  if v_channel not in ('WHATSAPP', 'EMAIL') then
    raise exception 'Canal inválido';
  end if;
  if not exists (
    select 1 from gestor.counterparties where id = v_counterparty_id and organization_id = v_org
  ) then
    raise exception 'Cliente não encontrado';
  end if;
  if v_enabled and v_channel = 'WHATSAPP' and v_consent is null then
    raise exception 'Informe a referência do consentimento do WhatsApp';
  end if;

  select id into v_id
  from gestor.notification_preferences
  where organization_id = v_org
    and counterparty_id = v_counterparty_id
    and channel = v_channel
    and category = 'COLLECTION'
  order by updated_at desc
  limit 1;

  if v_id is not null then
    update gestor.notification_preferences
    set enabled = v_enabled,
        consent_reference = coalesce(v_consent, consent_reference),
        updated_at = timezone('utc', now())
    where organization_id = v_org
      and counterparty_id = v_counterparty_id
      and channel = v_channel
      and category = 'COLLECTION';
  else
    insert into gestor.notification_preferences (
      organization_id, counterparty_id, channel, category, enabled, consent_reference
    ) values (
      v_org, v_counterparty_id, v_channel, 'COLLECTION', v_enabled, v_consent
    )
    returning id into v_id;
  end if;

  if not v_enabled then
    update gestor.notification_messages m
    set status = 'CANCELLED',
        metadata = m.metadata || jsonb_build_object('cancelReason', 'OPT_OUT')
    from gestor.receivable_installments i
    join gestor.receivable_plans p on p.id = i.receivable_plan_id
    where m.organization_id = v_org
      and m.aggregate_type = 'RECEIVABLE_INSTALLMENT'
      and m.aggregate_id = i.id
      and p.counterparty_id = v_counterparty_id
      and m.channel = v_channel
      and m.metadata->>'source' = 'COLLECTION_CADENCE'
      and m.status in ('QUEUED', 'FAILED');
  end if;

  return jsonb_build_object('preferenceId', v_id, 'channel', v_channel, 'enabled', v_enabled);
end;
$$;

-- Lista para a tela (dados mascarados; RLS das tabelas de origem vale).
create or replace view gestor.app_collection_dispatches
with (security_invoker = true)
as
select
  cd.id,
  cd.organization_id,
  cd.receivable_installment_id,
  cd.cadence_kind,
  cd.step_code,
  cd.action,
  cd.planned_date,
  cd.scheduled_at,
  cd.status,
  cd.status_reason,
  cd.dispatched_at,
  cd.send_messages,
  cd.customer_task_id,
  cd.operational_issue_id,
  i.sequence as installment_sequence,
  i.due_date,
  i.status as installment_status,
  ag.number as agreement_number,
  ag.agreement_type,
  cp.display_name as customer_name,
  cd.created_at
from gestor.collection_dispatches cd
join gestor.receivable_installments i on i.id = cd.receivable_installment_id
join gestor.receivable_plans p on p.id = i.receivable_plan_id
join gestor.asset_agreements ag on ag.id = p.agreement_id
join gestor.counterparties cp on cp.id = p.counterparty_id;

grant select on gestor.app_collection_dispatches to authenticated;

-- -----------------------------------------------------------------------------
-- 12. Job agendado para organizações com recebíveis de ativos
-- -----------------------------------------------------------------------------

create or replace function gestor_private.collection_seed_job()
returns trigger
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
begin
  insert into gestor.scheduled_jobs (
    organization_id, job_type, schedule_expression, timezone, enabled, configuration, next_run_at
  ) values (
    new.organization_id, 'RUN_COLLECTION_CADENCE', '*/15 * * * *', 'America/Sao_Paulo',
    true, '{"source":"collection_cadence"}'::jsonb, timezone('utc', now())
  )
  on conflict (organization_id, job_type) do nothing;
  return new;
end;
$$;

drop trigger if exists scheduled_jobs_collection_cadence_seed on gestor.scheduled_jobs;
create trigger scheduled_jobs_collection_cadence_seed
after insert on gestor.scheduled_jobs
for each row
when (new.job_type = 'GENERATE_ASSET_RECEIVABLES')
execute function gestor_private.collection_seed_job();

insert into gestor.scheduled_jobs (
  organization_id, job_type, schedule_expression, timezone, enabled, configuration, next_run_at
)
select distinct
  j.organization_id, 'RUN_COLLECTION_CADENCE', '*/15 * * * *', 'America/Sao_Paulo',
  true, '{"source":"collection_cadence"}'::jsonb, timezone('utc', now())
from gestor.scheduled_jobs j
where j.job_type = 'GENERATE_ASSET_RECEIVABLES'
on conflict (organization_id, job_type) do nothing;

-- -----------------------------------------------------------------------------
-- 13. Permissões
-- -----------------------------------------------------------------------------

revoke all on function gestor_private.collection_cadence_kind(text) from public, anon;
revoke all on function gestor_private.collection_installment_open(text, bigint, bigint) from public, anon;
revoke all on function gestor_private.collection_format_brl(bigint) from public, anon;
revoke all on function gestor_private.render_collection_template(text, jsonb) from public, anon;
revoke all on function gestor_private.collection_effective_settings(uuid) from public, anon, authenticated;
revoke all on function gestor_private.collection_configured_steps(uuid) from public, anon, authenticated;
revoke all on function gestor_private.collection_effective_steps(uuid, text) from public, anon, authenticated;
revoke all on function gestor_private.collection_channel_block_reason(uuid, uuid, uuid, uuid, text, boolean) from public, anon, authenticated;
revoke all on function gestor_private.collection_message_values(uuid, date) from public, anon, authenticated;
revoke all on function gestor_private.collection_workflow_version(uuid) from public, anon, authenticated;
revoke all on function gestor_private.collection_workflow_instance(uuid, uuid, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.stop_collection_cadence(uuid, text) from public, anon, authenticated;
revoke all on function gestor_private.collection_stop_on_settlement() from public, anon, authenticated;
revoke all on function gestor_private.collection_seed_job() from public, anon, authenticated;
revoke all on function gestor.command_queue_collection_messages(jsonb) from public, anon, authenticated;
revoke all on function gestor.command_create_collection_task(jsonb) from public, anon, authenticated;
revoke all on function gestor.command_run_collection_cadence(jsonb) from public, anon, authenticated;
revoke all on function gestor.collection_message_gate(jsonb) from public, anon, authenticated;
revoke all on function gestor.collection_cadence_effective(uuid) from public, anon;
revoke all on function gestor.command_save_collection_cadence(jsonb) from public, anon;
revoke all on function gestor.command_set_collection_contact_preference(jsonb) from public, anon;

grant execute on function gestor_private.collection_cadence_kind(text) to authenticated, service_role;
grant execute on function gestor_private.collection_installment_open(text, bigint, bigint) to authenticated, service_role;
grant execute on function gestor_private.collection_format_brl(bigint) to authenticated, service_role;
grant execute on function gestor_private.render_collection_template(text, jsonb) to authenticated, service_role;
grant execute on function gestor_private.collection_effective_settings(uuid) to service_role;
grant execute on function gestor_private.collection_configured_steps(uuid) to service_role;
grant execute on function gestor_private.collection_effective_steps(uuid, text) to service_role;
grant execute on function gestor_private.collection_channel_block_reason(uuid, uuid, uuid, uuid, text, boolean) to service_role;
grant execute on function gestor_private.collection_message_values(uuid, date) to service_role;
grant execute on function gestor_private.collection_workflow_version(uuid) to service_role;
grant execute on function gestor_private.collection_workflow_instance(uuid, uuid, jsonb) to service_role;
grant execute on function gestor_private.stop_collection_cadence(uuid, text) to service_role;
grant execute on function gestor.command_queue_collection_messages(jsonb) to service_role;
grant execute on function gestor.command_create_collection_task(jsonb) to service_role;
grant execute on function gestor.command_run_collection_cadence(jsonb) to service_role;
grant execute on function gestor.collection_message_gate(jsonb) to service_role;
grant execute on function gestor.collection_cadence_effective(uuid) to authenticated, service_role;
grant execute on function gestor.command_save_collection_cadence(jsonb) to authenticated, service_role;
grant execute on function gestor.command_set_collection_contact_preference(jsonb) to authenticated, service_role;

commit;

reset search_path;
