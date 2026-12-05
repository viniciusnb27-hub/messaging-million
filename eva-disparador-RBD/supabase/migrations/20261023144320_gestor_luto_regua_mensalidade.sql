-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610200240_luto_regua_mensalidade.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- =============================================================================
-- Frente H31 / L31 (Cruzeiro do Sul): régua de cobrança das mensalidades do
-- plano.
--
-- A régua do Flow (202610170014) só olhava parcelas de veículos
-- (receivable_installments). Agora ela também cobra as mensalidades do plano
-- (receivable_obligations dos acordos SUBSCRIPTION da 202610200010).
--
-- Mensalidade = tudo do plano da família (customer_accounts) que vence no
-- mesmo dia, somando os acordos dela (plano funerário, telemedicina). Assim a
-- família recebe um aviso por vencimento, não um por componente.
--
-- Passos, dias e textos vêm do planRules (bloco collectionCadence, gravado
-- pelo command_set_plan_billing_rules). Nada sai enquanto:
--   - o dono não aprovar (collectionCadence.approvedByOwner = true);
--   - o passo não estiver ligado (steps[].enabled = true);
--   - os dias não forem respondidos (steps[].offsetDays; PENDENTE_CLIENTE = sem dia).
-- Texto pendente, vazio ou com "parcela", "veículo", "aluguel" ou "placa" não
-- é enviado (canal SUPPRESSED com SEM_TEXTO). Os templates globais de
-- veículos (COLLECTION_*) nunca são usados para a mensalidade.
--
-- Igual à régua do Flow: horário comercial e fuso de
-- collection_cadence_settings; opt-out (notification_preferences.enabled =
-- false) e opt-in do WhatsApp; aviso só no próprio dia (fora da janela é
-- pulado, nunca reenviado); tarefa e revisão manual com até 30 dias de atraso;
-- parada quando a mensalidade é paga (gatilho em receivable_obligations e
-- portão do envio). As mensagens saem pela EVA com metadata.source =
-- COLLECTION_CADENCE (categoria COLLECTION do G20) e passam pelo
-- collection_message_gate.
--
-- Garantias para o Celomar (veículos):
--   - collection_dispatches, collection_cadence_steps, os templates e os
--     passos globais não mudam;
--   - command_run_collection_cadence, collection_message_gate e
--     collection_cadence_effective são os da 202610170014, com só três
--     acréscimos: empresa só de planos (sem vehicle_sales/vehicle_rentals) não
--     roda a parte de parcelas nem vê os passos padrão de veículos; a parte do
--     plano só roda para empresa de planos; o portão desvia só mensagens com
--     metadata.planDispatchId.
--   - a rotina RUN_COLLECTION_CADENCE da empresa de planos só nasce quando o
--     dono aprova a régua (gatilho em plan_billing_rules); a lista padrão de
--     rotinas (gestor_private.default_scheduled_jobs) não muda.
--
-- Espelho TypeScript: packages/domain/src/collection-cadence.ts (fim do arquivo).
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Agendamento da mensalidade (uma linha por família, vencimento e passo)
-- -----------------------------------------------------------------------------

create table if not exists gestor.plan_collection_dispatches (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  customer_account_id uuid not null references gestor.customer_accounts(id),
  household_id uuid references gestor.households(id),
  due_date date not null,
  step_code text not null check (step_code ~ '^[A-Z0-9_]{2,40}$'),
  offset_days integer not null check (offset_days between -30 and 90),
  action text not null check (action in ('NOTIFY', 'NOTIFY_AND_TASK', 'MANUAL_REVIEW')),
  channels text[] not null default '{}'::text[]
    check (channels <@ array['WHATSAPP', 'EMAIL']::text[]),
  template_code text,
  planned_date date not null,
  scheduled_at timestamptz not null,
  status text not null default 'SCHEDULED'
    check (status in ('SCHEDULED', 'DISPATCHED', 'SKIPPED', 'CANCELLED', 'FAILED')),
  status_reason text,
  send_messages boolean not null default false,
  obligation_ids uuid[] not null default '{}'::uuid[],
  notification_message_ids uuid[] not null default '{}'::uuid[],
  customer_task_id uuid references gestor.customer_tasks(id),
  operational_issue_id uuid references gestor.operational_issues(id),
  outcome jsonb not null default '{}'::jsonb,
  dispatched_at timestamptz,
  messages_queued_at timestamptz,
  task_created_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (customer_account_id, due_date, step_code)
);

create index if not exists plan_collection_dispatches_due_idx
  on gestor.plan_collection_dispatches(organization_id, status, scheduled_at);

drop trigger if exists plan_collection_dispatches_touch_updated_at on gestor.plan_collection_dispatches;
create trigger plan_collection_dispatches_touch_updated_at
before update on gestor.plan_collection_dispatches
for each row execute function gestor_private.touch_updated_at();

alter table gestor.plan_collection_dispatches enable row level security;

drop policy if exists plan_collection_dispatches_read on gestor.plan_collection_dispatches;
create policy plan_collection_dispatches_read on gestor.plan_collection_dispatches
for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));

-- Escrita só pelos comandos abaixo.
revoke all on table gestor.plan_collection_dispatches from public, anon, authenticated;
grant select on table gestor.plan_collection_dispatches to authenticated;
grant all on table gestor.plan_collection_dispatches to service_role;

-- -----------------------------------------------------------------------------
-- 2. Quem é quem
-- -----------------------------------------------------------------------------

-- Empresa só de planos: tem planos e não tem veículos. Os passos e textos
-- padrão de veículos não valem para ela, e o robô das parcelas não roda.
create or replace function gestor_private.collection_plan_only_tenant(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select gestor_private.tenant_uses_plan_jobs(target_organization_id)
    and not gestor_private.tenant_has_module(target_organization_id, 'vehicle_sales')
    and not gestor_private.tenant_has_module(target_organization_id, 'vehicle_rentals');
$$;

-- -----------------------------------------------------------------------------
-- 3. Passos e textos do planRules (mesmas regras de resolvePlanCollectionCadence)
-- -----------------------------------------------------------------------------

create or replace function gestor_private.plan_collection_approved(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when jsonb_typeof(gestor_private.plan_rules(target_organization_id) #> '{collectionCadence,approvedByOwner}') = 'boolean'
      then (gestor_private.plan_rules(target_organization_id) #>> '{collectionCadence,approvedByOwner}')::boolean
    else false
  end;
$$;

-- Todos os passos do planRules, inclusive os desligados. enabled = o passo
-- sai de verdade (dono aprovou, passo ligado, dias respondidos, canal e texto
-- escolhidos). pending lista o que falta.
create or replace function gestor_private.plan_collection_steps(target_organization_id uuid)
returns table (
  step_code text,
  offset_days integer,
  action text,
  channels text[],
  template_code text,
  enabled boolean,
  configured_enabled boolean,
  pending text[],
  sort_order integer
)
language sql
stable
security definer
set search_path = ''
as $$
  with cfg as (
    select
      gestor_private.plan_rules(target_organization_id) #> '{collectionCadence,steps}' as steps,
      gestor_private.plan_collection_approved(target_organization_id) as approved
  ),
  raw as (
    select s.value as step, s.ordinality::integer as sort_order, cfg.approved
    from cfg
    cross join lateral jsonb_array_elements(
      case when jsonb_typeof(cfg.steps) = 'array' then cfg.steps else '[]'::jsonb end
    ) with ordinality as s(value, ordinality)
    where jsonb_typeof(s.value) = 'object'
  ),
  parsed as (
    select
      upper(btrim(coalesce(r.step->>'code', ''))) as step_code,
      case
        when jsonb_typeof(r.step->'offsetDays') = 'number'
          and (r.step->>'offsetDays') ~ '^-?[0-9]{1,3}$'
          and (r.step->>'offsetDays')::integer between -30 and 90
          then (r.step->>'offsetDays')::integer
      end as offset_days,
      r.step->>'action' as action,
      case
        when r.step->>'action' = 'MANUAL_REVIEW' or jsonb_typeof(r.step->'channels') <> 'array'
          then '{}'::text[]
        else coalesce((
          select array_agg(distinct c.value order by c.value)
          from jsonb_array_elements_text(r.step->'channels') as c(value)
          where c.value in ('WHATSAPP', 'EMAIL')
        ), '{}'::text[])
      end as channels,
      case
        when r.step->>'action' = 'MANUAL_REVIEW' or jsonb_typeof(r.step->'template') <> 'string'
          then null
        else r.step->>'template'
      end as template_code,
      case when jsonb_typeof(r.step->'enabled') = 'boolean' then (r.step->>'enabled')::boolean else false end
        as configured_enabled,
      r.approved,
      r.sort_order
    from raw r
  ),
  valid as (
    select distinct on (p.step_code) p.*
    from parsed p
    where p.step_code ~ '^[A-Z0-9_]{2,40}$'
      and p.action in ('NOTIFY', 'NOTIFY_AND_TASK', 'MANUAL_REVIEW')
    order by p.step_code, p.sort_order
  ),
  checked as (
    select
      v.*,
      array_remove(array[
        case when v.offset_days is null then 'offsetDays' end,
        case when not v.configured_enabled then 'enabled' end,
        case when not v.approved then 'approvedByOwner' end,
        case
          when v.action <> 'MANUAL_REVIEW' and (cardinality(v.channels) = 0 or v.template_code is null)
            then 'channels'
        end
      ], null) as pending
    from valid v
  )
  select
    c.step_code, c.offset_days, c.action, c.channels, c.template_code,
    cardinality(c.pending) = 0, c.configured_enabled, c.pending, c.sort_order
  from checked c
  order by c.sort_order;
$$;

-- Palavras de outros negócios: texto com elas não sai na mensalidade.
create or replace function gestor_private.plan_collection_text_allowed(target_text text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select nullif(btrim(coalesce(target_text, '')), '') is not null
    and target_text !~* '(parcela|ve[ií]culo|aluguel|placa)';
$$;

-- Texto de um passo: o do planRules (messages.<código>.<subject|whatsapp|email>)
-- ou, sem ele, o template próprio da empresa com o mesmo código. Nunca o
-- template global (os globais COLLECTION_* são de veículos).
create or replace function gestor_private.plan_collection_text(
  target_organization_id uuid,
  target_template_code text,
  target_channel text,
  target_part text
)
returns table (body text, template_id uuid)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_key text := case
    when target_part = 'subject' then 'subject'
    when target_channel = 'WHATSAPP' then 'whatsapp'
    else 'email'
  end;
  v_text text;
  v_template gestor.notification_templates%rowtype;
begin
  if target_template_code is null or target_template_code !~ '^PLAN_[A-Z0-9_]{2,40}$' then
    return;
  end if;
  v_text := gestor_private.plan_rule_text(
    gestor_private.plan_rules(target_organization_id),
    array['collectionCadence', 'messages', target_template_code, v_key]
  );
  if gestor_private.plan_collection_text_allowed(v_text) then
    body := btrim(v_text);
    template_id := null;
    return next;
    return;
  end if;

  select * into v_template
  from gestor.notification_templates t
  where t.organization_id = target_organization_id
    and t.code::text = target_template_code
    and t.channel = target_channel
    and t.locale = 'pt-BR'
    and t.status = 'ACTIVE'
  order by t.created_at desc
  limit 1;
  if v_template.id is null then
    return;
  end if;
  v_text := case when target_part = 'subject' then v_template.subject_template else v_template.body_text_template end;
  if gestor_private.plan_collection_text_allowed(v_text) then
    body := v_text;
    template_id := v_template.id;
    return next;
  end if;
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. A mensalidade da família numa data
-- -----------------------------------------------------------------------------

-- Saldo, multa e juros somados das obrigações do plano da família que vencem
-- em target_due_date (cálculo de gestor_private.plan_obligation_charges, G15/L29).
create or replace function gestor_private.plan_collection_monthly(
  target_organization_id uuid,
  target_customer_account_id uuid,
  target_due_date date,
  target_as_of date
)
returns table (
  open boolean,
  paid boolean,
  principal_cents bigint,
  late_fee_cents bigint,
  interest_cents bigint,
  total_cents bigint,
  obligation_ids uuid[],
  plan_name text,
  household_id uuid
)
language sql
stable
security definer
set search_path = ''
as $$
  with obligations as (
    select
      ro.id,
      ro.status,
      ba.household_id,
      coalesce(nullif(ba.terms_snapshot->>'displayName', ''), 'plano') as display_name,
      greatest(
        ro.original_amount_cents + ro.correction_cents
        + coalesce((select sum(a.amount_cents) from gestor.receivable_adjustments a
                    where a.receivable_obligation_id = ro.id), 0)
        - ro.paid_amount_cents - ro.waived_amount_cents,
        0
      )::bigint as outstanding
    from gestor.receivable_obligations ro
    join gestor.billing_agreements ba on ba.id = ro.billing_agreement_id
    where ba.organization_id = target_organization_id
      and ba.customer_account_id = target_customer_account_id
      and ba.source_kind = 'SUBSCRIPTION'
      and ro.organization_id = target_organization_id
      and ro.due_date = target_due_date
      and ro.status <> 'RENEGOTIATED'
  ),
  open_rows as (
    select o.*, gestor_private.plan_obligation_charges(o.id, target_as_of) as charges
    from obligations o
    where o.status in ('PLANNED', 'OPEN', 'PARTIALLY_PAID', 'OVERDUE') and o.outstanding > 0
  )
  select
    exists (select 1 from open_rows),
    not exists (select 1 from open_rows) and exists (select 1 from obligations where status = 'PAID'),
    coalesce((select sum((r.charges->>'principalCents')::bigint) from open_rows r), 0)::bigint,
    coalesce((select sum((r.charges->>'lateFeeCents')::bigint) from open_rows r), 0)::bigint,
    coalesce((select sum((r.charges->>'interestCents')::bigint) from open_rows r), 0)::bigint,
    coalesce((select sum((r.charges->>'totalCents')::bigint) from open_rows r), 0)::bigint,
    coalesce((select array_agg(r.id order by r.id) from open_rows r), '{}'::uuid[]),
    coalesce(
      (select string_agg(d.display_name, ' e ' order by d.display_name)
       from (select distinct o.display_name from obligations o) d),
      'plano'
    ),
    (select o.household_id from obligations o where o.household_id is not null limit 1);
$$;

-- Valores dos textos (mesmas chaves de planCollectionMessageValues).
create or replace function gestor_private.plan_collection_message_values(
  target_dispatch_id uuid,
  target_as_of date
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'customer.firstName', coalesce(
      nullif(split_part(btrim(coalesce(nullif(pe.preferred_name, ''), pe.full_name, '')), ' ', 1), ''),
      'cliente'
    ),
    'organization.name', coalesce(nullif(b.short_name, ''), o.trade_name),
    'plan.name', m.plan_name,
    'monthly.dueDate', to_char(d.due_date, 'DD/MM/YYYY'),
    'monthly.daysLate', greatest(target_as_of - d.due_date, 0)::text,
    'amount.original', gestor_private.collection_format_brl(m.principal_cents),
    'amount.lateFee', gestor_private.collection_format_brl(m.late_fee_cents),
    'amount.interest', gestor_private.collection_format_brl(m.interest_cents),
    'amount.updated', gestor_private.collection_format_brl(m.total_cents),
    'links.secondCopy', coalesce(rtrim(st.portal_base_url, '/'), '') || '/segunda-via'
  )
  from gestor.plan_collection_dispatches d
  join gestor.organizations o on o.id = d.organization_id
  left join gestor.tenant_branding b on b.organization_id = o.id
  left join gestor.households h on h.id = d.household_id
  left join gestor.people pe on pe.id = h.primary_person_id
  cross join lateral gestor_private.plan_collection_monthly(d.organization_id, d.customer_account_id, d.due_date, target_as_of) m
  cross join lateral gestor_private.collection_effective_settings(d.organization_id) st
  where d.id = target_dispatch_id;
$$;

-- Destino do canal: o contato de cobrança do cadastro (counterparty) da
-- família ou, sem ele, o contato principal do titular (WhatsApp, depois
-- telefone; e-mail para EMAIL).
create or replace function gestor_private.plan_collection_destination(
  target_customer_account_id uuid,
  target_household_id uuid,
  target_channel text
)
returns table (ciphertext text, hash text, masked text, person_id uuid, counterparty_id uuid)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_counterparty gestor.counterparties%rowtype;
  v_person_id uuid;
begin
  select cp.* into v_counterparty
  from gestor.customer_accounts ca
  join gestor.counterparties cp on cp.id = ca.counterparty_id
  where ca.id = target_customer_account_id;

  select h.primary_person_id into v_person_id
  from gestor.households h
  where h.id = coalesce(
    target_household_id,
    (select ca.household_id from gestor.customer_accounts ca where ca.id = target_customer_account_id)
  );

  person_id := v_person_id;
  counterparty_id := v_counterparty.id;
  if target_channel = 'WHATSAPP' and nullif(v_counterparty.billing_contact_ciphertext, '') is not null then
    ciphertext := v_counterparty.billing_contact_ciphertext;
    hash := v_counterparty.billing_contact_hash;
    masked := v_counterparty.billing_contact_masked;
    return next;
    return;
  end if;
  if target_channel = 'EMAIL' and nullif(v_counterparty.billing_email_ciphertext, '') is not null then
    ciphertext := v_counterparty.billing_email_ciphertext;
    hash := null;
    masked := v_counterparty.billing_email_masked;
    return next;
    return;
  end if;

  select c.value_ciphertext, c.value_hash, c.value_masked
    into ciphertext, hash, masked
  from gestor.person_contacts c
  where c.person_id = v_person_id
    and (
      (target_channel = 'WHATSAPP' and c.kind in ('WHATSAPP', 'PHONE'))
      or (target_channel = 'EMAIL' and c.kind = 'EMAIL')
    )
  order by case c.kind when 'WHATSAPP' then 0 else 1 end, c.is_primary desc, c.created_at
  limit 1;
  if target_channel = 'EMAIL' then
    hash := null;
  end if;
  return next;
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Ações de um passo (idempotentes)
-- -----------------------------------------------------------------------------

create or replace function gestor.command_queue_plan_collection_messages(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_dispatch gestor.plan_collection_dispatches%rowtype;
  v_settings record;
  v_monthly record;
  v_now timestamptz := coalesce(nullif(input->>'now', '')::timestamptz, timezone('utc', now()));
  v_as_of date;
  v_values jsonb;
  v_channel text;
  v_reason text;
  v_destination record;
  v_body text;
  v_subject text;
  v_template_id uuid;
  v_key text;
  v_message_id uuid;
  v_outcome jsonb := '{}'::jsonb;
  v_message_ids uuid[] := '{}'::uuid[];
begin
  select * into v_dispatch
  from gestor.plan_collection_dispatches
  where id = nullif(input->>'dispatchId', '')::uuid
  for update;
  if not found then
    raise exception 'plan collection dispatch not found';
  end if;

  if v_dispatch.messages_queued_at is not null then
    return jsonb_build_object('dispatchId', v_dispatch.id, 'duplicate', true, 'outcome', v_dispatch.outcome);
  end if;
  if not v_dispatch.send_messages or v_dispatch.status <> 'DISPATCHED' then
    return jsonb_build_object('dispatchId', v_dispatch.id, 'queued', 0, 'reason', 'SEM_ENVIO');
  end if;

  select * into v_settings from gestor_private.collection_effective_settings(v_dispatch.organization_id);
  v_as_of := (v_now at time zone v_settings.timezone)::date;
  select * into v_monthly
  from gestor_private.plan_collection_monthly(v_dispatch.organization_id, v_dispatch.customer_account_id, v_dispatch.due_date, v_as_of);
  if not v_monthly.open then
    update gestor.plan_collection_dispatches
    set outcome = outcome || jsonb_build_object('messages', 'MENSALIDADE_ENCERRADA'),
        messages_queued_at = v_now
    where id = v_dispatch.id;
    return jsonb_build_object('dispatchId', v_dispatch.id, 'queued', 0, 'reason', 'MENSALIDADE_ENCERRADA');
  end if;

  v_values := gestor_private.plan_collection_message_values(v_dispatch.id, v_as_of);

  foreach v_channel in array v_dispatch.channels
  loop
    select * into v_destination
    from gestor_private.plan_collection_destination(v_dispatch.customer_account_id, v_dispatch.household_id, v_channel);

    v_reason := gestor_private.collection_channel_block_reason(
      v_dispatch.organization_id, v_destination.counterparty_id, v_destination.person_id,
      v_dispatch.customer_account_id, v_channel, v_settings.require_whatsapp_opt_in
    );
    if v_reason is null and nullif(v_destination.ciphertext, '') is null then
      v_reason := 'SEM_CONTATO';
    end if;

    v_body := null;
    v_subject := null;
    v_template_id := null;
    if v_reason is null then
      select t.body, t.template_id into v_body, v_template_id
      from gestor_private.plan_collection_text(v_dispatch.organization_id, v_dispatch.template_code, v_channel, 'body') t;
      if v_channel = 'EMAIL' then
        select t.body into v_subject
        from gestor_private.plan_collection_text(v_dispatch.organization_id, v_dispatch.template_code, v_channel, 'subject') t;
      end if;
      if v_body is null or (v_channel = 'EMAIL' and v_subject is null) then
        v_reason := 'SEM_TEXTO';
      end if;
    end if;

    if v_reason is not null then
      v_outcome := v_outcome || jsonb_build_object(
        v_channel, jsonb_build_object('status', 'SUPPRESSED', 'reason', v_reason)
      );
      continue;
    end if;

    v_key := 'plan-collection:' || v_dispatch.customer_account_id::text || ':' || v_dispatch.due_date::text
      || ':' || v_dispatch.step_code || ':' || v_channel;
    v_message_id := null;
    insert into gestor.notification_messages (
      organization_id, template_id, idempotency_key, event_type,
      aggregate_type, aggregate_id, customer_account_id, channel,
      destination_ciphertext, destination_hash, destination_masked,
      subject, body_text, status, scheduled_at, metadata
    ) values (
      v_dispatch.organization_id,
      v_template_id,
      v_key,
      'collection.cadence.step',
      'CUSTOMER_ACCOUNT',
      v_dispatch.customer_account_id,
      v_dispatch.customer_account_id,
      v_channel,
      v_destination.ciphertext,
      v_destination.hash,
      coalesce(nullif(v_destination.masked, ''), '***'),
      nullif(gestor_private.render_collection_template(v_subject, v_values), ''),
      gestor_private.render_collection_template(v_body, v_values),
      'QUEUED',
      greatest(v_dispatch.scheduled_at, v_now),
      jsonb_build_object(
        'source', 'COLLECTION_CADENCE',
        'cadenceKind', 'PLAN_MONTHLY',
        'planDispatchId', v_dispatch.id,
        'customerAccountId', v_dispatch.customer_account_id,
        'dueDate', v_dispatch.due_date,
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
      where organization_id = v_dispatch.organization_id and idempotency_key = v_key;
    end if;

    v_message_ids := v_message_ids || v_message_id;
    v_outcome := v_outcome || jsonb_build_object(
      v_channel, jsonb_build_object('status', 'QUEUED', 'messageId', v_message_id)
    );
  end loop;

  update gestor.plan_collection_dispatches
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

create or replace function gestor.command_create_plan_collection_task(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_dispatch gestor.plan_collection_dispatches%rowtype;
  v_settings record;
  v_monthly record;
  v_now timestamptz := coalesce(nullif(input->>'now', '')::timestamptz, timezone('utc', now()));
  v_family text;
  v_title text;
  v_description text;
  v_task_id uuid;
  v_issue_id uuid;
begin
  select * into v_dispatch
  from gestor.plan_collection_dispatches
  where id = nullif(input->>'dispatchId', '')::uuid
  for update;
  if not found then
    raise exception 'plan collection dispatch not found';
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

  select * into v_settings from gestor_private.collection_effective_settings(v_dispatch.organization_id);
  select * into v_monthly
  from gestor_private.plan_collection_monthly(
    v_dispatch.organization_id, v_dispatch.customer_account_id, v_dispatch.due_date,
    (v_now at time zone v_settings.timezone)::date
  );
  if not v_monthly.open then
    update gestor.plan_collection_dispatches
    set outcome = outcome || jsonb_build_object('task', 'MENSALIDADE_ENCERRADA'),
        task_created_at = v_now
    where id = v_dispatch.id;
    return jsonb_build_object('dispatchId', v_dispatch.id, 'created', false, 'reason', 'MENSALIDADE_ENCERRADA');
  end if;

  select coalesce(nullif(ca.display_name, ''), 'Família') into v_family
  from gestor.customer_accounts ca
  where ca.id = v_dispatch.customer_account_id;

  v_title := case v_dispatch.action
    when 'MANUAL_REVIEW' then 'Revisão manual da mensalidade'
    else 'Cobrar mensalidade em atraso'
  end || ' — ' || v_family;
  v_description := 'Mensalidade do plano (' || v_monthly.plan_name || ') da família '
    || v_family || ' venceu em ' || to_char(v_dispatch.due_date, 'DD/MM/YYYY')
    || '. Valor atualizado: ' || gestor_private.collection_format_brl(v_monthly.total_cents)
    || '. Passo ' || v_dispatch.step_code || ' da régua de cobrança.';

  insert into gestor.customer_tasks (
    organization_id, customer_account_id, title, description, task_type, priority, status, due_at
  ) values (
    v_dispatch.organization_id, v_dispatch.customer_account_id, v_title, v_description,
    case v_dispatch.action when 'MANUAL_REVIEW' then 'MANUAL_REVIEW' else 'COLLECTION' end,
    case v_dispatch.action when 'MANUAL_REVIEW' then 'URGENT' else 'HIGH' end,
    'OPEN',
    v_now + interval '1 day'
  )
  returning id into v_task_id;

  if v_dispatch.action = 'MANUAL_REVIEW' then
    insert into gestor.operational_issues (
      organization_id, issue_type, severity, entity_type, entity_id,
      title, description, metadata
    ) values (
      v_dispatch.organization_id,
      'MANUAL_REVIEW_REQUIRED',
      'HIGH',
      'CUSTOMER_ACCOUNT',
      v_dispatch.customer_account_id,
      v_title,
      v_description,
      jsonb_build_object(
        'source', 'COLLECTION_CADENCE',
        'cadenceKind', 'PLAN_MONTHLY',
        'planDispatchId', v_dispatch.id,
        'dueDate', v_dispatch.due_date,
        'stepCode', v_dispatch.step_code,
        'customerTaskId', v_task_id
      )
    )
    returning id into v_issue_id;
  end if;

  update gestor.plan_collection_dispatches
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
-- 6. Execução da parte do plano (chamada por command_run_collection_cadence)
-- -----------------------------------------------------------------------------

create or replace function gestor_private.run_plan_collection_cadence(
  target_organization_id uuid,
  target_now timestamptz,
  target_batch integer
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid := target_organization_id;
  v_now timestamptz := target_now;
  v_settings record;
  v_local timestamp;
  v_today date;
  v_hour integer;
  v_row record;
  v_dispatch gestor.plan_collection_dispatches%rowtype;
  v_monthly record;
  v_planned_date date;
  v_window_start timestamptz;
  v_before_end boolean;
  v_sends boolean;
  v_send boolean;
  v_status text;
  v_reason text;
  v_scheduled_at timestamptz;
  v_planned integer := 0;
  v_skipped integer := 0;
  v_dispatched integer := 0;
  v_cancelled integer := 0;
begin
  if not gestor_private.tenant_uses_plan_jobs(v_org) then
    return jsonb_build_object('skipped', 'NOT_PLAN_TENANT');
  end if;

  select * into v_settings from gestor_private.collection_effective_settings(v_org);
  v_local := v_now at time zone v_settings.timezone;
  v_today := v_local::date;
  v_hour := extract(hour from v_local)::integer;

  -- Planejamento: mensalidades em aberto x passos ligados cuja data chegou.
  for v_row in
    with fees as (
      select
        ba.customer_account_id,
        ro.due_date,
        (array_agg(ba.household_id) filter (where ba.household_id is not null))[1] as household_id
      from gestor.receivable_obligations ro
      join gestor.billing_agreements ba on ba.id = ro.billing_agreement_id
      where ba.organization_id = v_org
        and ba.source_kind = 'SUBSCRIPTION'
        and ba.status in ('ACTIVE', 'SUSPENDED')
        and ba.customer_account_id is not null
        and ro.organization_id = v_org
        and ro.status in ('PLANNED', 'OPEN', 'PARTIALLY_PAID', 'OVERDUE')
        and ro.due_date >= v_today - 120
        and ro.original_amount_cents + ro.correction_cents
          + coalesce((select sum(a.amount_cents) from gestor.receivable_adjustments a
                      where a.receivable_obligation_id = ro.id), 0)
          - ro.paid_amount_cents - ro.waived_amount_cents > 0
      group by ba.customer_account_id, ro.due_date
    )
    select f.customer_account_id, f.due_date, f.household_id,
      s.step_code, s.offset_days, s.action, s.channels, s.template_code
    from fees f
    cross join gestor_private.plan_collection_steps(v_org) s
    where s.enabled
      and f.due_date + s.offset_days <= v_today
      and not exists (
        select 1 from gestor.plan_collection_dispatches d
        where d.customer_account_id = f.customer_account_id
          and d.due_date = f.due_date
          and d.step_code = s.step_code
      )
    order by f.due_date, s.offset_days, s.sort_order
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

    insert into gestor.plan_collection_dispatches (
      organization_id, customer_account_id, household_id, due_date, step_code, offset_days,
      action, channels, template_code, planned_date, scheduled_at, status, status_reason
    ) values (
      v_org, v_row.customer_account_id, v_row.household_id, v_row.due_date, v_row.step_code, v_row.offset_days,
      v_row.action, v_row.channels, v_row.template_code, v_planned_date, v_scheduled_at, v_status, v_reason
    )
    on conflict (customer_account_id, due_date, step_code) do nothing;

    if found then
      if v_status = 'SKIPPED' then v_skipped := v_skipped + 1; else v_planned := v_planned + 1; end if;
    end if;
  end loop;

  -- Execução dos passos vencidos.
  for v_dispatch in
    select d.*
    from gestor.plan_collection_dispatches d
    where d.organization_id = v_org
      and d.status = 'SCHEDULED'
      and d.scheduled_at <= v_now
    order by d.scheduled_at, d.planned_date, d.offset_days, d.created_at
    limit target_batch
    for update skip locked
  loop
    select * into v_monthly
    from gestor_private.plan_collection_monthly(v_org, v_dispatch.customer_account_id, v_dispatch.due_date, v_today);

    if not v_monthly.open then
      update gestor.plan_collection_dispatches
      set status = 'CANCELLED',
          status_reason = case when v_monthly.paid then 'MENSALIDADE_PAGA' else 'MENSALIDADE_ENCERRADA' end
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
      update gestor.plan_collection_dispatches
      set status = 'SKIPPED', status_reason = 'JANELA_PERDIDA'
      where id = v_dispatch.id;
      v_skipped := v_skipped + 1;
      continue;
    end if;

    -- Revisão manual já aberta para a mesma mensalidade suspende os passos automáticos.
    if exists (
      select 1 from gestor.plan_collection_dispatches r
      where r.customer_account_id = v_dispatch.customer_account_id
        and r.due_date = v_dispatch.due_date
        and r.action = 'MANUAL_REVIEW'
        and r.status = 'DISPATCHED'
        and r.id <> v_dispatch.id
    ) then
      update gestor.plan_collection_dispatches
      set status = 'SKIPPED',
          status_reason = case when v_dispatch.action = 'MANUAL_REVIEW' then 'JA_EM_REVISAO' else 'EM_REVISAO_MANUAL' end
      where id = v_dispatch.id;
      v_skipped := v_skipped + 1;
      continue;
    end if;

    update gestor.plan_collection_dispatches
    set status = 'DISPATCHED',
        send_messages = v_send,
        dispatched_at = v_now,
        obligation_ids = v_monthly.obligation_ids,
        outcome = outcome || case
          when v_dispatch.action = 'NOTIFY_AND_TASK' and not v_send
            then jsonb_build_object('messages', 'JANELA_PERDIDA')
          else '{}'::jsonb
        end
    where id = v_dispatch.id;
    v_dispatched := v_dispatched + 1;

    if v_dispatch.action in ('NOTIFY', 'NOTIFY_AND_TASK') and v_send then
      perform gestor.command_queue_plan_collection_messages(
        jsonb_build_object('dispatchId', v_dispatch.id, 'now', v_now)
      );
    end if;
    if v_dispatch.action in ('NOTIFY_AND_TASK', 'MANUAL_REVIEW') then
      perform gestor.command_create_plan_collection_task(
        jsonb_build_object('dispatchId', v_dispatch.id, 'now', v_now)
      );
    end if;
  end loop;

  return jsonb_build_object(
    'approvedByOwner', gestor_private.plan_collection_approved(v_org),
    'enabledSteps', (select count(*)::integer from gestor_private.plan_collection_steps(v_org) s where s.enabled),
    'planned', v_planned,
    'skipped', v_skipped,
    'dispatched', v_dispatched,
    'cancelled', v_cancelled
  );
end;
$$;

-- -----------------------------------------------------------------------------
-- 7. Execução da régua (mesma da 202610170014, com dois acréscimos marcados)
-- -----------------------------------------------------------------------------

create or replace function gestor.command_run_collection_cadence(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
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
  -- H31: empresa só de planos não roda a parte das parcelas (veículos).
  v_plan_only boolean;
  v_plan_result jsonb;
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

  v_plan_only := gestor_private.collection_plan_only_tenant(v_org);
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
    where not v_plan_only
      and i.organization_id = v_org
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
    where not v_plan_only
      and cd.organization_id = v_org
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

  -- H31: mensalidades do plano (só empresa de planos; as demais não mudam).
  if gestor_private.tenant_uses_plan_jobs(v_org) then
    v_plan_result := gestor_private.run_plan_collection_cadence(v_org, v_now, v_batch);
  end if;

  return jsonb_build_object(
    'organizationId', v_org,
    'enabled', true,
    'localDate', v_today,
    'planned', v_planned,
    'skipped', v_skipped,
    'dispatched', v_dispatched,
    'cancelled', v_cancelled
  ) || case
    when v_plan_result is not null then jsonb_build_object('planMonthly', v_plan_result)
    else '{}'::jsonb
  end;
end;
$$;

-- -----------------------------------------------------------------------------
-- 8. Portão do envio: mensalidade (planDispatchId) e parcelas (como antes)
-- -----------------------------------------------------------------------------

create or replace function gestor_private.plan_collection_message_gate(
  target_message_id uuid,
  target_now timestamptz
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_message gestor.notification_messages%rowtype;
  v_dispatch gestor.plan_collection_dispatches%rowtype;
  v_settings record;
  v_monthly record;
  v_destination record;
  v_local timestamp;
  v_reason text;
  v_defer_until timestamptz;
begin
  select * into v_message from gestor.notification_messages where id = target_message_id;
  select * into v_dispatch
  from gestor.plan_collection_dispatches
  where id = nullif(v_message.metadata->>'planDispatchId', '')::uuid
    and organization_id = v_message.organization_id;
  select * into v_settings from gestor_private.collection_effective_settings(v_message.organization_id);
  v_local := target_now at time zone v_settings.timezone;

  if v_dispatch.id is null then
    v_reason := 'PASSO_INEXISTENTE';
  else
    select * into v_monthly
    from gestor_private.plan_collection_monthly(v_dispatch.organization_id, v_dispatch.customer_account_id, v_dispatch.due_date, v_local::date);
    if not v_monthly.open then
      v_reason := case when v_monthly.paid then 'MENSALIDADE_PAGA' else 'MENSALIDADE_ENCERRADA' end;
    elsif v_dispatch.status = 'CANCELLED' then
      v_reason := coalesce(v_dispatch.status_reason, 'PASSO_CANCELADO');
    elsif not v_settings.enabled then
      v_reason := 'REGUA_DESLIGADA';
    elsif not gestor_private.plan_collection_approved(v_message.organization_id) then
      v_reason := 'REGUA_NAO_APROVADA';
    elsif v_local::date <> v_dispatch.planned_date
       or extract(hour from v_local)::integer >= v_settings.send_window_end_hour then
      v_reason := 'JANELA_PERDIDA';
    else
      select * into v_destination
      from gestor_private.plan_collection_destination(v_dispatch.customer_account_id, v_dispatch.household_id, v_message.channel);
      v_reason := gestor_private.collection_channel_block_reason(
        v_message.organization_id, v_destination.counterparty_id, v_destination.person_id,
        v_dispatch.customer_account_id, v_message.channel, v_settings.require_whatsapp_opt_in
      );
    end if;
  end if;

  if v_reason is not null then
    update gestor.notification_messages
    set status = 'CANCELLED',
        metadata = metadata || jsonb_build_object('cancelReason', v_reason, 'cancelledAt', target_now)
    where id = v_message.id;
    return jsonb_build_object('decision', 'CANCEL', 'reason', v_reason);
  end if;

  if extract(hour from v_local)::integer < v_settings.send_window_start_hour then
    v_defer_until := (v_local::date + make_time(v_settings.send_window_start_hour, 0, 0))
      at time zone v_settings.timezone;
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

-- Mesma da 202610170014, mais o desvio da mensalidade logo depois da trava.
create or replace function gestor.collection_message_gate(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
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
  -- H31: mensalidade do plano.
  if v_message.metadata ? 'planDispatchId' then
    return gestor_private.plan_collection_message_gate(v_message.id, v_now);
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
-- 9. Parada quando a mensalidade é paga
-- -----------------------------------------------------------------------------

create or replace function gestor_private.stop_plan_collection(
  target_customer_account_id uuid,
  target_due_date date,
  target_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_dispatches integer;
  v_messages integer;
begin
  update gestor.plan_collection_dispatches
  set status = 'CANCELLED', status_reason = target_reason
  where customer_account_id = target_customer_account_id
    and due_date = target_due_date
    and status = 'SCHEDULED';
  get diagnostics v_dispatches = row_count;

  update gestor.notification_messages
  set status = 'CANCELLED',
      metadata = metadata || jsonb_build_object('cancelReason', target_reason)
  where aggregate_type = 'CUSTOMER_ACCOUNT'
    and aggregate_id = target_customer_account_id
    and metadata->>'source' = 'COLLECTION_CADENCE'
    and metadata ? 'planDispatchId'
    and metadata->>'dueDate' = target_due_date::text
    and status in ('QUEUED', 'FAILED');
  get diagnostics v_messages = row_count;

  return jsonb_build_object('dispatchesCancelled', v_dispatches, 'messagesCancelled', v_messages);
end;
$$;

create or replace function gestor_private.plan_collection_stop_on_settlement()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_agreement gestor.billing_agreements%rowtype;
  v_monthly record;
begin
  if old.status in ('PLANNED', 'OPEN', 'PARTIALLY_PAID', 'OVERDUE')
     and (
       new.status not in ('PLANNED', 'OPEN', 'PARTIALLY_PAID', 'OVERDUE')
       or new.paid_amount_cents + new.waived_amount_cents >= new.original_amount_cents + new.correction_cents
     )
  then
    begin
      select * into v_agreement from gestor.billing_agreements ba where ba.id = new.billing_agreement_id;
      if v_agreement.source_kind = 'SUBSCRIPTION' and v_agreement.customer_account_id is not null then
        select * into v_monthly
        from gestor_private.plan_collection_monthly(
          v_agreement.organization_id, v_agreement.customer_account_id, new.due_date,
          gestor_private.organization_today(v_agreement.organization_id)
        );
        if not v_monthly.open then
          perform gestor_private.stop_plan_collection(
            v_agreement.customer_account_id,
            new.due_date,
            case when v_monthly.paid then 'MENSALIDADE_PAGA' else 'MENSALIDADE_ENCERRADA' end
          );
        end if;
      end if;
    exception when others then
      -- A baixa nunca falha por causa da régua; o portão e as ações revalidam.
      raise warning 'plan collection stop failed for obligation %: %', new.id, sqlerrm;
    end;
  end if;
  return new;
end;
$$;

drop trigger if exists receivable_obligations_plan_collection_stop on gestor.receivable_obligations;
create trigger receivable_obligations_plan_collection_stop
after update of status, paid_amount_cents, waived_amount_cents on gestor.receivable_obligations
for each row execute function gestor_private.plan_collection_stop_on_settlement();

-- -----------------------------------------------------------------------------
-- 10. Tela: régua efetiva (mesma da 202610170014, mais o bloco planCadence)
-- -----------------------------------------------------------------------------

create or replace function gestor.collection_cadence_effective(target_organization_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_settings record;
  v_steps jsonb;
  v_plan_only boolean;
  v_plan jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role'
     and not (gestor_private.is_active_member(target_organization_id) or gestor_private.is_platform_member(null)) then
    raise exception 'Acesso negado à régua de cobrança' using errcode = '42501';
  end if;

  select * into v_settings from gestor_private.collection_effective_settings(target_organization_id);
  if not found then
    raise exception 'Organização não encontrada';
  end if;

  -- H31: empresa só de planos não vê os passos padrão de veículos.
  v_plan_only := gestor_private.collection_plan_only_tenant(target_organization_id);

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
  from gestor_private.collection_configured_steps(target_organization_id) s
  where not (v_plan_only and s.organization_id is null);

  -- H31: passos e textos da mensalidade (planRules.collectionCadence).
  if gestor_private.tenant_uses_plan_jobs(target_organization_id) then
    select jsonb_build_object(
      'kind', 'PLAN_MONTHLY',
      'approvedByOwner', gestor_private.plan_collection_approved(target_organization_id),
      'steps', coalesce((
        select jsonb_agg(jsonb_build_object(
          'stepCode', s.step_code,
          'offsetDays', s.offset_days,
          'action', s.action,
          'channels', to_jsonb(s.channels),
          'templateCode', s.template_code,
          'enabled', s.enabled,
          'configuredEnabled', s.configured_enabled,
          'pending', to_jsonb(s.pending),
          'sortOrder', s.sort_order
        ) order by s.sort_order)
        from gestor_private.plan_collection_steps(target_organization_id) s
      ), '[]'::jsonb),
      'messages', coalesce((
        select jsonb_object_agg(c.code, jsonb_build_object(
          'subject', (select t.body from gestor_private.plan_collection_text(target_organization_id, c.code, 'EMAIL', 'subject') t),
          'whatsapp', (select t.body from gestor_private.plan_collection_text(target_organization_id, c.code, 'WHATSAPP', 'body') t),
          'email', (select t.body from gestor_private.plan_collection_text(target_organization_id, c.code, 'EMAIL', 'body') t)
        ))
        from unnest(array[
          'PLAN_REMINDER_BEFORE_DUE', 'PLAN_DUE_TODAY', 'PLAN_OVERDUE_FIRST', 'PLAN_OVERDUE_FOLLOW_UP'
        ]) as c(code)
      ), '{}'::jsonb)
    ) into v_plan;
  end if;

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
  ) || case when v_plan is not null then jsonb_build_object('planCadence', v_plan) else '{}'::jsonb end;
end;
$$;

-- -----------------------------------------------------------------------------
-- 11. Pedido de não receber (ou opt-in do WhatsApp) da família
-- -----------------------------------------------------------------------------

create or replace function gestor.command_set_plan_collection_preference(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_account_id uuid;
  v_channel text := upper(coalesce(input->>'channel', ''));
  v_enabled boolean;
  v_consent text := nullif(btrim(coalesce(input->>'consentReference', '')), '');
  v_id uuid;
  v_cancelled integer := 0;
begin
  begin
    v_org := nullif(input->>'organizationId', '')::uuid;
    v_account_id := nullif(input->>'customerAccountId', '')::uuid;
    v_enabled := coalesce((input->>'enabled')::boolean, false);
  exception when invalid_text_representation then
    raise exception 'campos inválidos.' using errcode = '22023';
  end;
  if v_org is null or v_account_id is null then
    raise exception 'organizationId e customerAccountId são obrigatórios.' using errcode = '22023';
  end if;
  if coalesce(auth.role(), '') <> 'service_role'
     and not (
       gestor_private.has_permission(v_org, 'customers.write')
       or gestor_private.has_permission(v_org, 'receivables.write')
       or gestor_private.has_permission(v_org, 'settings.write')
     ) then
    raise exception 'Permissão para alterar contato de cobrança necessária' using errcode = '42501';
  end if;
  if not gestor_private.tenant_uses_plan_jobs(v_org) then
    raise exception 'permissão negada: módulo de planos não habilitado.' using errcode = '42501';
  end if;
  if v_channel not in ('WHATSAPP', 'EMAIL') then
    raise exception 'Canal inválido';
  end if;
  if not exists (
    select 1 from gestor.customer_accounts where id = v_account_id and organization_id = v_org
  ) then
    raise exception 'Família não encontrada';
  end if;
  if v_enabled and v_channel = 'WHATSAPP' and v_consent is null then
    raise exception 'Informe a referência do consentimento do WhatsApp';
  end if;

  select id into v_id
  from gestor.notification_preferences
  where organization_id = v_org
    and customer_account_id = v_account_id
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
      and customer_account_id = v_account_id
      and channel = v_channel
      and category = 'COLLECTION';
  else
    insert into gestor.notification_preferences (
      organization_id, customer_account_id, channel, category, enabled, consent_reference
    ) values (
      v_org, v_account_id, v_channel, 'COLLECTION', v_enabled, v_consent
    )
    returning id into v_id;
  end if;

  if not v_enabled then
    update gestor.notification_messages m
    set status = 'CANCELLED',
        metadata = m.metadata || jsonb_build_object('cancelReason', 'OPT_OUT')
    where m.organization_id = v_org
      and m.aggregate_type = 'CUSTOMER_ACCOUNT'
      and m.aggregate_id = v_account_id
      and m.channel = v_channel
      and m.metadata->>'source' = 'COLLECTION_CADENCE'
      and m.status in ('QUEUED', 'FAILED');
    get diagnostics v_cancelled = row_count;
  end if;

  return jsonb_build_object(
    'preferenceId', v_id, 'channel', v_channel, 'enabled', v_enabled, 'messagesCancelled', v_cancelled
  );
end;
$$;

-- -----------------------------------------------------------------------------
-- 12. Rotina da régua para a empresa de planos: só depois da aprovação do dono
-- -----------------------------------------------------------------------------

create or replace function gestor_private.ensure_plan_collection_job(target_organization_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_timezone text;
  v_count integer := 0;
begin
  if target_organization_id is null
     or not gestor_private.tenant_uses_plan_jobs(target_organization_id)
     or not gestor_private.plan_collection_approved(target_organization_id) then
    return 0;
  end if;
  select coalesce(nullif(o.timezone, ''), 'America/Sao_Paulo') into v_timezone
  from gestor.organizations o
  where o.id = target_organization_id;

  insert into gestor.scheduled_jobs (
    organization_id, job_type, schedule_expression, timezone, enabled, configuration, next_run_at
  ) values (
    target_organization_id, 'RUN_COLLECTION_CADENCE', '*/15 * * * *', coalesce(v_timezone, 'America/Sao_Paulo'),
    true, '{"source":"plan_collection_cadence"}'::jsonb, timezone('utc', now())
  )
  on conflict (organization_id, job_type) do nothing;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

create or replace function gestor_private.plan_billing_rules_collection_job()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform gestor_private.ensure_plan_collection_job(new.organization_id);
  return new;
end;
$$;

drop trigger if exists plan_billing_rules_collection_job on gestor.plan_billing_rules;
create trigger plan_billing_rules_collection_job
after insert or update of rules on gestor.plan_billing_rules
for each row
when (new.rules #>> '{collectionCadence,approvedByOwner}' = 'true')
execute function gestor_private.plan_billing_rules_collection_job();

-- Empresas que já aprovaram (nenhuma hoje: o bloco nasce com approvedByOwner false).
select gestor_private.ensure_plan_collection_job(r.organization_id)
from gestor.plan_billing_rules r
where r.rules #>> '{collectionCadence,approvedByOwner}' = 'true';

-- -----------------------------------------------------------------------------
-- 13. Permissões
-- -----------------------------------------------------------------------------

revoke all on function gestor_private.collection_plan_only_tenant(uuid) from public, anon, authenticated;
revoke all on function gestor_private.plan_collection_approved(uuid) from public, anon, authenticated;
revoke all on function gestor_private.plan_collection_steps(uuid) from public, anon, authenticated;
revoke all on function gestor_private.plan_collection_text_allowed(text) from public, anon;
revoke all on function gestor_private.plan_collection_text(uuid, text, text, text) from public, anon, authenticated;
revoke all on function gestor_private.plan_collection_monthly(uuid, uuid, date, date) from public, anon, authenticated;
revoke all on function gestor_private.plan_collection_message_values(uuid, date) from public, anon, authenticated;
revoke all on function gestor_private.plan_collection_destination(uuid, uuid, text) from public, anon, authenticated;
revoke all on function gestor_private.run_plan_collection_cadence(uuid, timestamptz, integer) from public, anon, authenticated;
revoke all on function gestor_private.plan_collection_message_gate(uuid, timestamptz) from public, anon, authenticated;
revoke all on function gestor_private.stop_plan_collection(uuid, date, text) from public, anon, authenticated;
revoke all on function gestor_private.plan_collection_stop_on_settlement() from public, anon, authenticated;
revoke all on function gestor_private.ensure_plan_collection_job(uuid) from public, anon, authenticated;
revoke all on function gestor_private.plan_billing_rules_collection_job() from public, anon, authenticated;
revoke all on function gestor.command_queue_plan_collection_messages(jsonb) from public, anon, authenticated;
revoke all on function gestor.command_create_plan_collection_task(jsonb) from public, anon, authenticated;
revoke all on function gestor.command_run_collection_cadence(jsonb) from public, anon, authenticated;
revoke all on function gestor.collection_message_gate(jsonb) from public, anon, authenticated;
revoke all on function gestor.collection_cadence_effective(uuid) from public, anon;
revoke all on function gestor.command_set_plan_collection_preference(jsonb) from public, anon;

grant execute on function gestor_private.collection_plan_only_tenant(uuid) to service_role;
grant execute on function gestor_private.plan_collection_approved(uuid) to service_role;
grant execute on function gestor_private.plan_collection_steps(uuid) to service_role;
grant execute on function gestor_private.plan_collection_text_allowed(text) to authenticated, service_role;
grant execute on function gestor_private.plan_collection_text(uuid, text, text, text) to service_role;
grant execute on function gestor_private.plan_collection_monthly(uuid, uuid, date, date) to service_role;
grant execute on function gestor_private.plan_collection_message_values(uuid, date) to service_role;
grant execute on function gestor_private.plan_collection_destination(uuid, uuid, text) to service_role;
grant execute on function gestor_private.run_plan_collection_cadence(uuid, timestamptz, integer) to service_role;
grant execute on function gestor_private.plan_collection_message_gate(uuid, timestamptz) to service_role;
grant execute on function gestor_private.stop_plan_collection(uuid, date, text) to service_role;
grant execute on function gestor_private.ensure_plan_collection_job(uuid) to service_role;
grant execute on function gestor.command_queue_plan_collection_messages(jsonb) to service_role;
grant execute on function gestor.command_create_plan_collection_task(jsonb) to service_role;
grant execute on function gestor.command_run_collection_cadence(jsonb) to service_role;
grant execute on function gestor.collection_message_gate(jsonb) to service_role;
grant execute on function gestor.collection_cadence_effective(uuid) to authenticated, service_role;
grant execute on function gestor.command_set_plan_collection_preference(jsonb) to authenticated, service_role;

commit;

reset search_path;
