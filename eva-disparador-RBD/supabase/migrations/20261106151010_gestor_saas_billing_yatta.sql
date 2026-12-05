-- Trem GestorFlow multi-cliente (eva_trem_gf_20261103), frente gf-cobranca, parte 1:
-- a Yatta cobra o cliente pelo SaaS.
--
-- O que já existia e é reaproveitado (sem duplicar):
--   * gestor.platform_plans (preço base nullable = vazio por padrão; os planos da
--     semente estão com "commercial_price_pending"), platform_plan_metric_prices,
--     platform_tenant_subscriptions (vínculo plano <-> tenant), platform_usage_events
--     (metering), platform_billing_periods e platform_tenant_invoices(+items);
--   * private.eva_billing_accounts (conta Asaas da Yatta, owner_kind = 'platform').
-- O que esta migration acrescenta:
--   * comandos para o dono (PLATFORM_OWNER/ADMIN) definir o preço do plano e vincular
--     plano ao tenant; nenhum preço é inventado aqui;
--   * geração da fatura mensal a partir do metering, idempotente por competência
--     (tenant + mês); sem preço definido não gera nada;
--   * fila de emissão pela conta Asaas da Yatta (Edge Function gestor-saas-billing-worker);
--   * baixa pelo webhook da conta Yatta (asaas-webhook, referência gf-saas:), sem passar
--     pelo financeiro da EVA, e o link de pagamento na fatura;
--   * só cliente ativo e com a instância aberta no registro central é faturado;
--   * perfil de cobrança do tenant (CNPJ da empresa pagadora, sem dado de pessoa física);
--   * job mensal só registrado (job_enabled = false), sem pg_cron.
-- Tudo atrás da flag eva.gestor_saas_billing (nasce OFF).
-- dono: Ederson (Diretoria Yatta) liga e desliga eva.gestor_saas_billing e o job_enabled.
-- padrao-eva: nome-livre schema gestor segue o padrão do GestorFlow (gestor.command_*, gestor_private.*)
-- SECURITY DEFINER (justificativa): os comandos checam o papel na plataforma (ou o
-- service_role) antes de tocar em tabelas sem grant de escrita para authenticated; as
-- funções de serviço só têm EXECUTE para service_role; o resumo da tela filtra os tenants
-- pelo vínculo do usuário (membro ativo da organização ou equipe da plataforma).
set search_path = gestor, gestor_private, extensions;

begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.gestor_saas_billing', false)
on conflict (flag_key) do nothing;

-- ---------------------------------------------------------------------------
-- Configuração da cobrança SaaS (linha única) e registro do job (desligado)
-- ---------------------------------------------------------------------------
create table if not exists gestor.platform_saas_billing_settings (
  id boolean primary key default true check (id),
  -- Conta Asaas da Yatta em private.eva_billing_accounts (owner_kind = 'platform').
  billing_account_id uuid references private.eva_billing_accounts(id),
  billing_environment text not null default 'sandbox'
    check (billing_environment in ('sandbox', 'production')),
  -- Dia do vencimento no mês seguinte à competência.
  due_day smallint not null default 10 check (due_day between 1 and 28),
  billing_type text not null default 'BOLETO' check (billing_type in ('BOLETO', 'PIX', 'UNDEFINED')),
  job_name text not null default 'gestor-saas-billing-worker',
  job_schedule text not null default '0 9 2 * *',
  job_timezone text not null default 'America/Sao_Paulo',
  job_enabled boolean not null default false,
  updated_at timestamptz not null default timezone('utc', now()),
  updated_by uuid
);

comment on table gestor.platform_saas_billing_settings is
  'Cobrança SaaS da Yatta: conta Asaas emissora, vencimento e o job mensal (registrado, desligado).';

insert into gestor.platform_saas_billing_settings (id) values (true)
on conflict (id) do nothing;

alter table gestor.platform_saas_billing_settings enable row level security;
create policy platform_saas_billing_settings_platform_read
on gestor.platform_saas_billing_settings for select to authenticated
using (gestor_private.is_platform_member(null));
revoke all on table gestor.platform_saas_billing_settings from public, anon, authenticated;
grant select on table gestor.platform_saas_billing_settings to authenticated;
grant all on table gestor.platform_saas_billing_settings to service_role;

-- Perfil de cobrança do tenant (empresa pagadora). CNPJ de empresa, não de pessoa.
create table if not exists gestor.platform_tenant_billing_profiles (
  tenant_id uuid primary key references gestor.platform_tenants(id) on delete cascade,
  legal_name text not null check (char_length(btrim(legal_name)) between 2 and 200),
  legal_document text not null check (legal_document ~ '^[0-9]{14}$'),
  billing_email text check (billing_email is null or billing_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  asaas_customer_id text check (asaas_customer_id is null or asaas_customer_id ~ '^[A-Za-z0-9_-]{1,100}$'),
  -- O id só vale na conta e no ambiente em que foi criado; outra conta cria outro cliente.
  asaas_customer_account_id uuid references private.eva_billing_accounts(id),
  asaas_customer_environment text check (asaas_customer_environment in ('sandbox', 'production')),
  updated_at timestamptz not null default timezone('utc', now()),
  updated_by uuid
);

alter table gestor.platform_tenant_billing_profiles enable row level security;
create policy platform_tenant_billing_profiles_platform_read
on gestor.platform_tenant_billing_profiles for select to authenticated
using (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']));
revoke all on table gestor.platform_tenant_billing_profiles from public, anon, authenticated;
grant select on table gestor.platform_tenant_billing_profiles to authenticated;
grant all on table gestor.platform_tenant_billing_profiles to service_role;

-- ---------------------------------------------------------------------------
-- Faturas: competência, emissão e idempotência (colunas novas, aditivas)
-- ---------------------------------------------------------------------------
alter table gestor.platform_tenant_invoices
  add column if not exists competence date,
  add column if not exists billing_account_id uuid references private.eva_billing_accounts(id),
  add column if not exists emission_status text not null default 'PENDING',
  add column if not exists emission_attempts integer not null default 0,
  add column if not exists emission_error_code text,
  add column if not exists emission_reserved_at timestamptz,
  add column if not exists emitted_at timestamptz,
  add column if not exists payment_url text;

alter table gestor.platform_tenant_invoices
  drop constraint if exists platform_tenant_invoices_emission_status_check;
alter table gestor.platform_tenant_invoices
  add constraint platform_tenant_invoices_emission_status_check
  check (emission_status in ('PENDING', 'EMITTING', 'EMITTED', 'FAILED', 'SKIPPED'));
alter table gestor.platform_tenant_invoices
  drop constraint if exists platform_tenant_invoices_emission_error_code_check;
alter table gestor.platform_tenant_invoices
  add constraint platform_tenant_invoices_emission_error_code_check
  check (emission_error_code is null or emission_error_code ~ '^[a-z0-9_]{1,80}$');
alter table gestor.platform_tenant_invoices
  drop constraint if exists platform_tenant_invoices_payment_url_check;
alter table gestor.platform_tenant_invoices
  add constraint platform_tenant_invoices_payment_url_check
  check (payment_url is null or (payment_url ~ '^https://[^[:space:]]+$' and length(payment_url) <= 2048));

-- Uma fatura por período de cobrança (o período já é único por tenant e datas).
create unique index if not exists platform_tenant_invoices_billing_period_uidx
  on gestor.platform_tenant_invoices(billing_period_id);
create index if not exists platform_tenant_invoices_emission_idx
  on gestor.platform_tenant_invoices(emission_status, status)
  where emission_status in ('PENDING', 'FAILED', 'EMITTING');

-- Eventos do Asaas da conta Yatta sobre as faturas: idempotência e rastro da baixa.
-- Só ids, situação e valor; nada do pagador.
create table if not exists gestor.platform_saas_payment_events (
  event_id text primary key check (char_length(event_id) between 1 and 255),
  invoice_id uuid not null references gestor.platform_tenant_invoices(id) on delete cascade,
  event_type text not null,
  payment_id text not null,
  payment_status text not null,
  value_cents bigint not null,
  outcome text not null,
  received_at timestamptz not null default timezone('utc', now())
);
create index if not exists platform_saas_payment_events_invoice_idx
  on gestor.platform_saas_payment_events(invoice_id);

alter table gestor.platform_saas_payment_events enable row level security;
create policy platform_saas_payment_events_platform_read
on gestor.platform_saas_payment_events for select to authenticated
using (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']));
revoke all on table gestor.platform_saas_payment_events from public, anon, authenticated;
grant select on table gestor.platform_saas_payment_events to authenticated;
grant all on table gestor.platform_saas_payment_events to service_role;

-- ---------------------------------------------------------------------------
-- Helpers internos
-- ---------------------------------------------------------------------------
create or replace function gestor_private.saas_billing_enabled()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.eva_flag_enabled_anywhere('eva.gestor_saas_billing');
$$;

create or replace function gestor_private.saas_assert_platform_admin()
returns void
language plpgsql
stable
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
begin
  if coalesce(auth.role(), '') = 'service_role' then
    return;
  end if;
  if not gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) then
    raise exception 'Platform owner or admin required' using errcode = '42501';
  end if;
end;
$$;

-- Por que o tenant não pode ser cobrado agora (null = pode). Cliente suspenso, cancelado ou em
-- teste e instância desligada ou sem registro não geram nem emitem fatura.
create or replace function gestor_private.saas_not_billable_reason(target_tenant_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when t.status <> 'ACTIVE' or o.status <> 'ACTIVE' then 'tenant_not_billable'
    when o.registry_tenant_id is null
      or not private.eva_product_tenant_is_open(o.registry_tenant_id) then 'tenant_closed'
  end
  from gestor.platform_tenants t
  join gestor.organizations o on o.id = t.organization_id
  where t.id = target_tenant_id;
$$;

-- Primeiro dia do mês da competência ('2026-10' ou '2026-10-15' viram 2026-10-01).
create or replace function gestor_private.saas_competence(value text)
returns date
language plpgsql
immutable
set search_path = ''
as $$
begin
  if value is null or value !~ '^[0-9]{4}-[0-9]{2}(-[0-9]{2})?$' then
    raise exception 'competence must be YYYY-MM' using errcode = '22023';
  end if;
  return date_trunc('month', (case when length(value) = 7 then value || '-01' else value end)::date)::date;
exception
  when datetime_field_overflow or invalid_datetime_format then
    raise exception 'competence must be YYYY-MM' using errcode = '22023';
end;
$$;

-- ---------------------------------------------------------------------------
-- Comandos do dono (PLATFORM_OWNER / PLATFORM_ADMIN)
-- ---------------------------------------------------------------------------

-- input: {planId, basePriceCents|null}. null limpa o preço (volta a "não definido").
create or replace function gestor.command_set_platform_plan_price(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  v_plan_id uuid;
  v_price bigint;
  v_row gestor.platform_plans%rowtype;
begin
  perform gestor_private.saas_assert_platform_admin();
  if input is null or jsonb_typeof(input) <> 'object' or not (input ? 'basePriceCents') then
    raise exception 'planId and basePriceCents are required' using errcode = '22023';
  end if;
  begin
    v_plan_id := (input->>'planId')::uuid;
    v_price := (input->>'basePriceCents')::bigint;
  exception when others then
    raise exception 'planId must be uuid and basePriceCents an integer' using errcode = '22023';
  end;
  if v_plan_id is null then
    raise exception 'planId is required' using errcode = '22023';
  end if;
  if v_price is not null and v_price < 0 then
    raise exception 'basePriceCents must be >= 0' using errcode = '22023';
  end if;

  update gestor.platform_plans
  set base_price_cents = v_price,
      metadata = case when v_price is null then metadata
                      else metadata - 'commercial_price_pending' end,
      updated_at = timezone('utc', now())
  where id = v_plan_id
  returning * into v_row;
  if v_row.id is null then
    raise exception 'plan not found' using errcode = 'P0002';
  end if;

  return jsonb_build_object('planId', v_row.id, 'code', v_row.code,
    'basePriceCents', v_row.base_price_cents, 'billingCycle', v_row.billing_cycle);
end;
$$;

-- input: {tenantId, planId, startsAt?(YYYY-MM-DD, padrão hoje em São Paulo)}.
-- Idempotente: repetir o mesmo plano e data não cria outra assinatura.
create or replace function gestor.command_assign_tenant_plan(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  v_tenant_id uuid;
  v_plan gestor.platform_plans%rowtype;
  v_starts date;
  v_sub_id uuid;
begin
  perform gestor_private.saas_assert_platform_admin();
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'input must be a json object' using errcode = '22023';
  end if;
  begin
    v_tenant_id := (input->>'tenantId')::uuid;
    select * into v_plan from gestor.platform_plans where id = (input->>'planId')::uuid;
    v_starts := coalesce(nullif(input->>'startsAt', '')::date,
                         (timezone('America/Sao_Paulo', now()))::date);
  exception when others then
    raise exception 'tenantId, planId and startsAt are invalid' using errcode = '22023';
  end;
  if v_tenant_id is null or not exists (select 1 from gestor.platform_tenants where id = v_tenant_id) then
    raise exception 'tenant not found' using errcode = 'P0002';
  end if;
  if v_plan.id is null or v_plan.status <> 'ACTIVE' then
    raise exception 'active plan not found' using errcode = 'P0002';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('saas_plan:' || v_tenant_id::text, 0));

  -- Encerra a assinatura anterior no dia anterior ao início da nova.
  update gestor.platform_tenant_subscriptions
  set ends_at = v_starts - 1,
      status = 'CANCELLED',
      updated_at = timezone('utc', now())
  where tenant_id = v_tenant_id
    and plan_id <> v_plan.id
    and status in ('TRIAL', 'ACTIVE', 'PAST_DUE')
    and (ends_at is null or ends_at >= v_starts);

  insert into gestor.platform_tenant_subscriptions (
    tenant_id, plan_id, status, starts_at, billing_cycle, snapshot
  ) values (
    v_tenant_id, v_plan.id, 'ACTIVE', v_starts, v_plan.billing_cycle,
    jsonb_build_object('planCode', v_plan.code, 'assignedBy', auth.uid())
  )
  on conflict (tenant_id, plan_id, starts_at) do update
  set status = 'ACTIVE', ends_at = null, updated_at = timezone('utc', now())
  returning id into v_sub_id;

  update gestor.platform_tenants
  set plan_id = v_plan.id, updated_at = timezone('utc', now())
  where id = v_tenant_id and plan_id is distinct from v_plan.id;

  return jsonb_build_object('tenantId', v_tenant_id, 'planId', v_plan.id,
    'subscriptionId', v_sub_id, 'startsAt', v_starts);
end;
$$;

-- input: {tenantId, legalName, legalDocument(14 dígitos), billingEmail?}
create or replace function gestor.command_set_tenant_billing_profile(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  v_tenant_id uuid;
  v_document text := regexp_replace(coalesce(input->>'legalDocument', ''), '\D', '', 'g');
begin
  perform gestor_private.saas_assert_platform_admin();
  begin
    v_tenant_id := (input->>'tenantId')::uuid;
  exception when others then
    raise exception 'tenantId must be a uuid' using errcode = '22023';
  end;
  if v_tenant_id is null or not exists (select 1 from gestor.platform_tenants where id = v_tenant_id) then
    raise exception 'tenant not found' using errcode = 'P0002';
  end if;
  if v_document !~ '^[0-9]{14}$' then
    raise exception 'legalDocument must be a CNPJ' using errcode = '22023';
  end if;

  insert into gestor.platform_tenant_billing_profiles (
    tenant_id, legal_name, legal_document, billing_email, updated_by
  ) values (
    v_tenant_id, btrim(input->>'legalName'), v_document, nullif(btrim(input->>'billingEmail'), ''), auth.uid()
  )
  on conflict (tenant_id) do update
  set legal_name = excluded.legal_name,
      -- Outro CNPJ = outro cliente no Asaas.
      asaas_customer_id = case when gestor.platform_tenant_billing_profiles.legal_document = excluded.legal_document
                               then gestor.platform_tenant_billing_profiles.asaas_customer_id end,
      legal_document = excluded.legal_document,
      billing_email = excluded.billing_email,
      updated_by = excluded.updated_by,
      updated_at = timezone('utc', now());

  return jsonb_build_object('tenantId', v_tenant_id, 'configured', true);
end;
$$;

-- input: {billingAccountId?, billingEnvironment?, dueDay?, billingType?}
-- O job continua desligado: job_enabled só muda por comando explícito do dono (jobEnabled).
create or replace function gestor.command_set_saas_billing_settings(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  v_account_id uuid;
  v_row gestor.platform_saas_billing_settings%rowtype;
begin
  perform gestor_private.saas_assert_platform_admin();
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'input must be a json object' using errcode = '22023';
  end if;
  begin
    v_account_id := nullif(input->>'billingAccountId', '')::uuid;
  exception when others then
    raise exception 'billingAccountId must be a uuid' using errcode = '22023';
  end;
  if v_account_id is not null and not exists (
    select 1 from private.eva_billing_accounts a
    where a.id = v_account_id and a.owner_kind = 'platform' and a.gateway = 'asaas'
  ) then
    raise exception 'billing account must be a Yatta platform Asaas account' using errcode = '22023';
  end if;

  update gestor.platform_saas_billing_settings
  set billing_account_id = coalesce(v_account_id, billing_account_id),
      billing_environment = coalesce(nullif(input->>'billingEnvironment', ''), billing_environment),
      due_day = coalesce(nullif(input->>'dueDay', '')::smallint, due_day),
      billing_type = coalesce(nullif(input->>'billingType', ''), billing_type),
      job_enabled = coalesce((input->>'jobEnabled')::boolean, job_enabled),
      updated_by = auth.uid(),
      updated_at = timezone('utc', now())
  where id
  returning * into v_row;

  return jsonb_build_object('billingAccountId', v_row.billing_account_id,
    'billingEnvironment', v_row.billing_environment, 'dueDay', v_row.due_day,
    'billingType', v_row.billing_type, 'jobEnabled', v_row.job_enabled);
end;
$$;

-- ---------------------------------------------------------------------------
-- Geração da fatura mensal (idempotente por tenant + competência)
-- ---------------------------------------------------------------------------
-- Devolve {status: DISABLED | SKIPPED | CREATED | EXISTING, reason?, invoiceId?}.
-- SKIPPED não grava nada, então a mesma competência pode ser gerada depois que o
-- dono definir o preço. Só PER_UNIT é calculado; outro modelo com excedente é SKIPPED.
create or replace function gestor_private.saas_generate_invoice(
  target_tenant_id uuid,
  target_competence date
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_competence date := date_trunc('month', target_competence)::date;
  v_period_end date := (date_trunc('month', target_competence) + interval '1 month - 1 day')::date;
  v_from timestamptz;
  v_until timestamptz;
  v_tenant gestor.platform_tenants%rowtype;
  v_sub gestor.platform_tenant_subscriptions%rowtype;
  v_plan gestor.platform_plans%rowtype;
  v_settings gestor.platform_saas_billing_settings%rowtype;
  v_base bigint;
  v_period_id uuid;
  v_invoice_id uuid;
  v_existing record;
  v_usage jsonb := '[]'::jsonb;
  v_metric record;
  v_overage bigint;
  v_subtotal bigint;
  v_items jsonb := '[]'::jsonb;
  v_item jsonb;
  v_not_billable text;
begin
  if target_tenant_id is null or target_competence is null then
    raise exception 'tenant and competence are required' using errcode = '22023';
  end if;
  if not gestor_private.saas_billing_enabled() then
    return jsonb_build_object('status', 'DISABLED', 'reason', 'flag_off');
  end if;
  -- Mês em aberto ainda não tem o metering completo.
  if v_competence >= date_trunc('month', timezone('America/Sao_Paulo', now()))::date then
    raise exception 'competence must be a closed month' using errcode = '22023';
  end if;

  select * into v_tenant from gestor.platform_tenants where id = target_tenant_id;
  if v_tenant.id is null then
    raise exception 'tenant not found' using errcode = 'P0002';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('saas_invoice:' || target_tenant_id::text || ':' || v_competence::text, 0));

  select bp.id as period_id, i.id as invoice_id, i.total_cents, i.status
  into v_existing
  from gestor.platform_billing_periods bp
  left join gestor.platform_tenant_invoices i on i.billing_period_id = bp.id
  where bp.tenant_id = target_tenant_id
    and bp.period_start = v_competence
    and bp.period_end = v_period_end;
  if v_existing.invoice_id is not null then
    return jsonb_build_object('status', 'EXISTING', 'invoiceId', v_existing.invoice_id,
      'totalCents', v_existing.total_cents, 'competence', to_char(v_competence, 'YYYY-MM'));
  end if;

  v_not_billable := gestor_private.saas_not_billable_reason(target_tenant_id);
  if v_not_billable is not null then
    return jsonb_build_object('status', 'SKIPPED', 'reason', v_not_billable);
  end if;

  -- Assinatura em vigor no fim da competência (TRIAL não é cobrado).
  select * into v_sub
  from gestor.platform_tenant_subscriptions s
  where s.tenant_id = target_tenant_id
    and s.status in ('ACTIVE', 'PAST_DUE')
    and s.starts_at <= v_period_end
    and (s.ends_at is null or s.ends_at >= v_period_end)
  order by s.starts_at desc
  limit 1;
  if v_sub.id is null then
    return jsonb_build_object('status', 'SKIPPED', 'reason', 'no_active_subscription');
  end if;

  select * into v_plan from gestor.platform_plans where id = v_sub.plan_id;
  -- Só competência mensal: preço anual/custom faturado todo mês cobraria 12x.
  if v_plan.billing_cycle <> 'MONTHLY' then
    return jsonb_build_object('status', 'SKIPPED', 'reason', 'billing_cycle_not_monthly');
  end if;
  v_base := coalesce(v_sub.price_cents, v_plan.base_price_cents);
  if v_base is null then
    return jsonb_build_object('status', 'SKIPPED', 'reason', 'price_not_defined');
  end if;

  v_from := v_competence::timestamp at time zone 'America/Sao_Paulo';
  v_until := (v_period_end + 1)::timestamp at time zone 'America/Sao_Paulo';

  v_items := v_items || jsonb_build_array(jsonb_build_object(
    'type', 'BASE_PLAN', 'code', v_plan.code::text, 'description', 'Mensalidade ' || v_plan.name,
    'quantity', 1, 'unit', v_base, 'total', v_base));
  v_subtotal := v_base;

  for v_metric in
    select c.metric_key, c.name, c.unit, c.aggregation, c.billable,
           pmp.included_quantity, pmp.pricing_model, pmp.unit_price_cents,
           case c.aggregation
             when 'SUM' then coalesce(sum(e.quantity), 0)
             when 'MAX' then coalesce(max(e.quantity), 0)
             when 'LAST' then coalesce((array_agg(e.quantity order by e.occurred_at desc))[1], 0)
             else count(distinct e.event_id)
           end::bigint as quantity
    from gestor.platform_metric_catalog c
    join gestor.platform_usage_events e
      on e.metric_key = c.metric_key
     and e.tenant_id = target_tenant_id
     and e.occurred_at >= v_from and e.occurred_at < v_until
    left join gestor.platform_plan_metric_prices pmp
      on pmp.plan_id = v_plan.id and pmp.metric_key = c.metric_key
    group by c.metric_key, c.name, c.unit, c.aggregation, c.billable,
             pmp.included_quantity, pmp.pricing_model, pmp.unit_price_cents
    order by c.metric_key
  loop
    v_usage := v_usage || jsonb_build_array(jsonb_build_object(
      'metricKey', v_metric.metric_key::text, 'quantity', v_metric.quantity,
      'billable', v_metric.billable));
    continue when not v_metric.billable or v_metric.pricing_model is null;
    v_overage := greatest(v_metric.quantity - coalesce(v_metric.included_quantity, 0), 0);
    continue when v_overage = 0;
    if v_metric.pricing_model <> 'PER_UNIT' then
      return jsonb_build_object('status', 'SKIPPED', 'reason', 'pricing_model_unsupported',
        'metricKey', v_metric.metric_key::text);
    end if;
    if v_metric.unit_price_cents is null then
      return jsonb_build_object('status', 'SKIPPED', 'reason', 'price_not_defined',
        'metricKey', v_metric.metric_key::text);
    end if;
    v_items := v_items || jsonb_build_array(jsonb_build_object(
      'type', 'USAGE', 'code', v_metric.metric_key::text,
      'description', v_metric.name || ' excedente (' || v_metric.unit || ')',
      'quantity', v_overage, 'unit', v_metric.unit_price_cents,
      'total', v_overage * v_metric.unit_price_cents));
    v_subtotal := v_subtotal + v_overage * v_metric.unit_price_cents;
  end loop;

  select * into v_settings from gestor.platform_saas_billing_settings where id;

  insert into gestor.platform_billing_periods (
    tenant_id, subscription_id, period_start, period_end, status,
    usage_snapshot, subtotal_cents, total_cents, calculated_at
  ) values (
    target_tenant_id, v_sub.id, v_competence, v_period_end, 'INVOICED',
    jsonb_build_object('metrics', v_usage, 'planCode', v_plan.code::text, 'basePriceCents', v_base),
    v_subtotal, v_subtotal, timezone('utc', now())
  )
  on conflict (tenant_id, period_start, period_end) do update
  set subscription_id = excluded.subscription_id,
      status = 'INVOICED',
      usage_snapshot = excluded.usage_snapshot,
      subtotal_cents = excluded.subtotal_cents,
      total_cents = excluded.total_cents,
      calculated_at = excluded.calculated_at
  returning id into v_period_id;

  insert into gestor.platform_tenant_invoices (
    tenant_id, billing_period_id, number, issue_date, due_date, status,
    subtotal_cents, total_cents, competence, billing_account_id, emission_status
  ) values (
    target_tenant_id, v_period_id,
    'GF-' || to_char(v_competence, 'YYYYMM') || '-' || upper(substr(replace(target_tenant_id::text, '-', ''), 1, 12)),
    (timezone('America/Sao_Paulo', now()))::date,
    (v_period_end + coalesce(v_settings.due_day, 10))::date,
    'DRAFT', v_subtotal, v_subtotal, v_competence, v_settings.billing_account_id,
    case when v_subtotal = 0 then 'SKIPPED' else 'PENDING' end
  )
  returning id into v_invoice_id;

  for v_item in select value from jsonb_array_elements(v_items)
  loop
    insert into gestor.platform_tenant_invoice_items (
      tenant_invoice_id, item_type, code, description, quantity,
      unit_amount_cents, total_amount_cents, snapshot
    ) values (
      v_invoice_id, v_item->>'type', v_item->>'code', v_item->>'description',
      (v_item->>'quantity')::numeric, (v_item->>'unit')::bigint, (v_item->>'total')::bigint, v_item
    );
  end loop;

  return jsonb_build_object('status', 'CREATED', 'invoiceId', v_invoice_id,
    'totalCents', v_subtotal, 'competence', to_char(v_competence, 'YYYY-MM'));
end;
$$;

-- Comando manual do dono. input: {tenantId, competence: 'YYYY-MM'}
create or replace function gestor.command_generate_saas_invoice(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  v_tenant_id uuid;
begin
  perform gestor_private.saas_assert_platform_admin();
  begin
    v_tenant_id := (input->>'tenantId')::uuid;
  exception when others then
    raise exception 'tenantId must be a uuid' using errcode = '22023';
  end;
  return gestor_private.saas_generate_invoice(v_tenant_id, gestor_private.saas_competence(input->>'competence'));
end;
$$;

-- ---------------------------------------------------------------------------
-- Funções de serviço (somente service_role), usadas pelo gestor-saas-billing-worker
-- ---------------------------------------------------------------------------
create or replace function gestor.saas_billing_runtime()
returns jsonb
language sql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select jsonb_build_object(
    'enabled', gestor_private.saas_billing_enabled(),
    'jobEnabled', s.job_enabled,
    'jobSchedule', s.job_schedule,
    'billingAccountId', s.billing_account_id,
    'billingEnvironment', s.billing_environment,
    'billingType', s.billing_type,
    'dueDay', s.due_day,
    -- Competência fechada mais recente (mês anterior em São Paulo).
    'previousCompetence', to_char(date_trunc('month', timezone('America/Sao_Paulo', now())) - interval '1 month', 'YYYY-MM')
  )
  from gestor.platform_saas_billing_settings s
  where s.id;
$$;

-- Gera a competência para todos os tenants com assinatura ativa. Resumo sem dado sensível.
create or replace function gestor.saas_generate_due_invoices(competence text)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_competence date := gestor_private.saas_competence(competence);
  v_tenant record;
  v_result jsonb;
  v_summary jsonb := '{}'::jsonb;
  v_key text;
begin
  if not gestor_private.saas_billing_enabled() then
    return jsonb_build_object('status', 'DISABLED');
  end if;
  for v_tenant in
    select distinct s.tenant_id
    from gestor.platform_tenant_subscriptions s
    where s.status in ('ACTIVE', 'PAST_DUE')
  loop
    v_result := gestor_private.saas_generate_invoice(v_tenant.tenant_id, v_competence);
    v_key := lower(v_result->>'status') || coalesce(':' || (v_result->>'reason'), '');
    v_summary := jsonb_set(v_summary, array[v_key], to_jsonb(coalesce((v_summary->>v_key)::integer, 0) + 1));
  end loop;
  return jsonb_build_object('status', 'DONE', 'competence', to_char(v_competence, 'YYYY-MM'), 'counts', v_summary);
end;
$$;

-- Faturas prontas para emitir: com total, conta Yatta e perfil de cobrança.
-- Reserva cada fatura (EMITTING, for update skip locked): dois workers ou um retry
-- depois de timeout não emitem a mesma cobrança duas vezes. Fatura presa em
-- EMITTING há mais de 30 minutos (worker caiu no meio) volta para a fila: a emissão
-- procura antes pelo externalReference gf-saas:<invoiceId>, então não duplica.
-- exclude_ids: faturas já tratadas nesta rodada, para o worker repetir até esvaziar.
-- Cliente que deixou de ser faturável sai da fila como SKIPPED, com o motivo.
-- Vencimento já passado (ou quase) é recalculado para hoje + 3 dias em São Paulo.
create or replace function gestor.saas_invoices_to_emit(
  max_rows integer default 20,
  exclude_ids uuid[] default '{}'
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_account uuid;
  v_environment text;
  v_min_due date := (timezone('America/Sao_Paulo', now()))::date + 3;
  v_result jsonb;
begin
  select s.billing_account_id, s.billing_environment into v_account, v_environment
  from gestor.platform_saas_billing_settings s limit 1;

  update gestor.platform_tenant_invoices i
  set emission_status = 'SKIPPED',
      emission_error_code = gestor_private.saas_not_billable_reason(i.tenant_id)
  where i.status = 'DRAFT'
    and i.emission_status in ('PENDING', 'FAILED')
    and gestor_private.saas_not_billable_reason(i.tenant_id) is not null;

  with picked as (
    select i.id
    from gestor.platform_tenant_invoices i
    join gestor.platform_tenant_billing_profiles p on p.tenant_id = i.tenant_id
    where i.status = 'DRAFT'
      and (i.emission_status in ('PENDING', 'FAILED')
           or (i.emission_status = 'EMITTING'
               and i.emission_reserved_at < timezone('utc', now()) - interval '30 minutes'))
      and i.emission_attempts < 5
      and i.total_cents > 0
      and coalesce(i.billing_account_id, v_account) is not null
      and not (i.id = any(coalesce(exclude_ids, '{}')))
    order by i.due_date, i.id
    limit least(greatest(coalesce(max_rows, 20), 1), 100)
    for update of i skip locked
  ), reserved as (
    update gestor.platform_tenant_invoices i
    set emission_attempts = i.emission_attempts + case when i.emission_status = 'EMITTING' then 1 else 0 end,
        emission_status = 'EMITTING',
        emission_reserved_at = timezone('utc', now()),
        due_date = greatest(i.due_date, v_min_due),
        billing_account_id = coalesce(i.billing_account_id, v_account)
    from picked
    where i.id = picked.id
    returning i.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'invoiceId', r.id, 'tenantId', r.tenant_id, 'number', r.number,
    'competence', to_char(r.competence, 'YYYY-MM'), 'dueDate', r.due_date,
    'totalCents', r.total_cents, 'billingAccountId', r.billing_account_id,
    'payer', jsonb_build_object(
      'legalName', p.legal_name, 'legalDocument', p.legal_document,
      'billingEmail', p.billing_email,
      'asaasCustomerId', case when p.asaas_customer_account_id = r.billing_account_id
                               and p.asaas_customer_environment = v_environment
                              then p.asaas_customer_id end)
  ) order by r.due_date, r.id), '[]'::jsonb)
  into v_result
  from reserved r
  join gestor.platform_tenant_billing_profiles p on p.tenant_id = r.tenant_id;

  return v_result;
end;
$$;

-- Devolve a fatura reservada à fila depois de erro que não é do provedor. Conta a tentativa,
-- para um erro permanente não voltar para sempre.
create or replace function gestor.saas_release_invoice_emission(
  target_invoice_id uuid,
  target_error_code text default null
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_changed boolean;
begin
  update gestor.platform_tenant_invoices
  set emission_status = 'PENDING',
      emission_attempts = emission_attempts + 1,
      emission_error_code = case when target_error_code ~ '^[a-z0-9_]{1,80}$'
                                 then target_error_code else 'emission_interrupted' end
  where id = target_invoice_id and emission_status = 'EMITTING';
  v_changed := found;
  return jsonb_build_object('invoiceId', target_invoice_id, 'changed', v_changed);
end;
$$;

-- Resultado da emissão. EMITTED abre a fatura (OPEN) com o id da cobrança no Asaas e o link
-- de pagamento (link fora do formato não derruba a emissão: a cobrança já existe).
create or replace function gestor.saas_record_invoice_emission(
  target_invoice_id uuid,
  target_status text,
  target_external_id text default null,
  target_error_code text default null,
  target_asaas_customer_id text default null,
  target_payment_url text default null
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_invoice gestor.platform_tenant_invoices%rowtype;
  v_payment_url text := case when target_payment_url ~ '^https://[^[:space:]]+$' and length(target_payment_url) <= 2048
                             then target_payment_url end;
begin
  if target_status not in ('EMITTED', 'FAILED') then
    raise exception 'status must be EMITTED or FAILED' using errcode = '22023';
  end if;
  if target_status = 'EMITTED' and coalesce(target_external_id, '') !~ '^[A-Za-z0-9_-]{1,100}$' then
    raise exception 'external id is invalid' using errcode = '22023';
  end if;

  select * into v_invoice from gestor.platform_tenant_invoices where id = target_invoice_id for update;
  if v_invoice.id is null then
    raise exception 'invoice not found' using errcode = 'P0002';
  end if;
  -- Já emitida: não reabre nem troca o id externo. O webhook pode ter chegado antes,
  -- então o link ainda pode faltar.
  if v_invoice.emission_status = 'EMITTED' then
    update gestor.platform_tenant_invoices
    set payment_url = coalesce(payment_url, v_payment_url)
    where id = v_invoice.id and payment_url is null and v_payment_url is not null;
    return jsonb_build_object('invoiceId', v_invoice.id, 'emissionStatus', 'EMITTED', 'changed', false);
  end if;

  if target_status = 'EMITTED' then
    update gestor.platform_tenant_invoices
    set emission_status = 'EMITTED', status = 'OPEN', external_billing_reference = target_external_id,
        emission_attempts = emission_attempts + 1, emission_error_code = null,
        emitted_at = timezone('utc', now()), payment_url = v_payment_url
    where id = v_invoice.id;
  else
    update gestor.platform_tenant_invoices
    set emission_status = 'FAILED', emission_attempts = emission_attempts + 1,
        emission_error_code = coalesce(target_error_code, 'emission_failed')
    where id = v_invoice.id;
  end if;

  if target_asaas_customer_id is not null and target_asaas_customer_id ~ '^[A-Za-z0-9_-]{1,100}$' then
    update gestor.platform_tenant_billing_profiles p
    set asaas_customer_id = target_asaas_customer_id,
        asaas_customer_account_id = v_invoice.billing_account_id,
        asaas_customer_environment = (select s.billing_environment
                                      from gestor.platform_saas_billing_settings s limit 1),
        updated_at = timezone('utc', now())
    where p.tenant_id = v_invoice.tenant_id;
  end if;

  return jsonb_build_object('invoiceId', v_invoice.id, 'emissionStatus', target_status, 'changed', true);
end;
$$;

-- Baixa pelo webhook da conta Yatta (asaas-webhook, referência gf-saas:<invoiceId>). Não toca
-- em nada do financeiro da EVA. target_account_ref vem da autenticação do webhook, não do corpo.
-- target_event: {eventId, eventType, paymentId, paymentStatus, valueCents, paymentDate?,
-- externalReference, category}. Evento repetido, fora de ordem ou de outra cobrança não muda
-- a fatura; PAID só com o mesmo id de cobrança e o mesmo valor.
create or replace function gestor.saas_apply_payment_event(
  target_account_ref text,
  target_event jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_event_id text := target_event->>'eventId';
  v_event_type text := target_event->>'eventType';
  v_payment_id text := target_event->>'paymentId';
  v_payment_status text := target_event->>'paymentStatus';
  v_category text := target_event->>'category';
  v_reference text := target_event->>'externalReference';
  v_value bigint := (target_event->>'valueCents')::bigint;
  v_paid_on date := nullif(target_event->>'paymentDate', '')::date;
  v_invoice gestor.platform_tenant_invoices%rowtype;
  v_outcome text := 'NO_CHANGE';
begin
  if coalesce(v_event_id, '') = '' or coalesce(v_event_type, '') = '' or v_value is null
     or coalesce(v_payment_status, '') = '' or coalesce(v_category, '') = ''
     or coalesce(v_payment_id, '') !~ '^[A-Za-z0-9_-]{1,100}$'
     or coalesce(v_reference, '') !~ '^gf-saas:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'saas payment event is invalid' using errcode = '22023';
  end if;

  select * into v_invoice from gestor.platform_tenant_invoices
  where id = substr(v_reference, 9)::uuid
  for update;
  if v_invoice.id is null then
    return jsonb_build_object('status', 'IGNORED', 'reason', 'invoice_not_found');
  end if;
  if not exists (
    select 1 from private.eva_billing_accounts a
    where a.id = v_invoice.billing_account_id and a.account_ref = target_account_ref
  ) then
    return jsonb_build_object('status', 'IGNORED', 'reason', 'account_mismatch');
  end if;
  if exists (select 1 from gestor.platform_saas_payment_events e where e.event_id = v_event_id) then
    return jsonb_build_object('status', 'DUPLICATE');
  end if;

  if v_invoice.external_billing_reference is distinct from v_payment_id
     and v_invoice.external_billing_reference is not null then
    v_outcome := 'PAYMENT_MISMATCH';
  elsif v_category = 'PAYMENT' and v_value <> v_invoice.total_cents then
    v_outcome := 'AMOUNT_MISMATCH';
  elsif v_category = 'PAYMENT' and v_invoice.status in ('DRAFT', 'OPEN', 'OVERDUE') then
    -- DRAFT: o pagamento chegou antes de o worker gravar a emissão.
    update gestor.platform_tenant_invoices
    set status = 'PAID',
        paid_at = coalesce(v_paid_on::timestamp at time zone 'America/Sao_Paulo', timezone('utc', now())),
        emission_status = 'EMITTED', emission_error_code = null,
        external_billing_reference = v_payment_id,
        emitted_at = coalesce(emitted_at, timezone('utc', now()))
    where id = v_invoice.id;
    v_outcome := 'PAID';
  elsif v_invoice.external_billing_reference is null then
    v_outcome := 'NO_CHANGE';
  elsif v_category = 'OVERDUE' and v_invoice.status = 'OPEN' then
    update gestor.platform_tenant_invoices set status = 'OVERDUE' where id = v_invoice.id;
    v_outcome := 'OVERDUE';
  elsif v_category = 'CANCELLED' and v_invoice.status in ('OPEN', 'OVERDUE') then
    update gestor.platform_tenant_invoices set status = 'CANCELLED' where id = v_invoice.id;
    v_outcome := 'CANCELLED';
  elsif v_category = 'RESTORED' and v_invoice.status = 'CANCELLED' then
    update gestor.platform_tenant_invoices set status = 'OPEN' where id = v_invoice.id;
    v_outcome := 'OPEN';
  elsif v_category = 'REVERSAL' and v_invoice.status = 'PAID' then
    if v_event_type = 'PAYMENT_REFUNDED' then
      update gestor.platform_tenant_invoices set status = 'REFUNDED' where id = v_invoice.id;
      v_outcome := 'REFUNDED';
    else
      update gestor.platform_tenant_invoices set status = 'OPEN', paid_at = null where id = v_invoice.id;
      v_outcome := 'OPEN';
    end if;
  elsif v_category = 'CHARGEBACK' then
    -- A fatura não tem situação de chargeback: fica o registro para a conferência da Yatta.
    v_outcome := 'REVIEW';
  end if;

  insert into gestor.platform_saas_payment_events (
    event_id, invoice_id, event_type, payment_id, payment_status, value_cents, outcome
  ) values (
    v_event_id, v_invoice.id, v_event_type, v_payment_id, v_payment_status, v_value, v_outcome
  );

  return jsonb_build_object('status', 'APPLIED', 'outcome', v_outcome);
end;
$$;

-- ---------------------------------------------------------------------------
-- Leitura da tela (SaaSBillingPage)
-- ---------------------------------------------------------------------------
-- input: {tenantId?}. Equipe da plataforma vê todos os tenants; membro ativo de
-- uma organização vê só o tenant dela. Nunca devolve CNPJ, chave ou token.
create or replace function gestor.saas_billing_overview(input jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  v_platform boolean := gestor_private.is_platform_member(null);
  v_tenant_filter uuid;
  v_from timestamptz := date_trunc('month', timezone('America/Sao_Paulo', now())) at time zone 'America/Sao_Paulo';
  v_tenants jsonb;
  v_plans jsonb;
begin
  if auth.uid() is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  begin
    v_tenant_filter := nullif(coalesce(input, '{}'::jsonb)->>'tenantId', '')::uuid;
  exception when others then
    raise exception 'tenantId must be a uuid' using errcode = '22023';
  end;

  select coalesce(jsonb_agg(jsonb_build_object(
    'tenantId', t.id,
    'organizationId', t.organization_id,
    'name', o.trade_name,
    'slug', t.slug::text,
    'status', t.status,
    'plan', case when p.id is null then null else jsonb_build_object(
      'id', p.id, 'code', p.code::text, 'name', p.name,
      'basePriceCents', coalesce(s.price_cents, p.base_price_cents), 'billingCycle', p.billing_cycle) end,
    'subscription', case when s.id is null then null else jsonb_build_object(
      'status', s.status, 'startsAt', s.starts_at) end,
    'usage', coalesce((
      select jsonb_agg(jsonb_build_object('metricKey', u.metric_key::text, 'name', c.name,
        'unit', c.unit, 'quantity', u.quantity, 'billable', c.billable) order by u.metric_key)
      from (
        select e.metric_key, sum(e.quantity)::bigint as quantity
        from gestor.platform_usage_events e
        where e.tenant_id = t.id and e.occurred_at >= v_from
        group by e.metric_key
      ) u join gestor.platform_metric_catalog c on c.metric_key = u.metric_key
    ), '[]'::jsonb),
    'invoices', coalesce((
      select jsonb_agg(jsonb_build_object('id', i.id, 'number', i.number,
        'competence', to_char(i.competence, 'YYYY-MM'), 'dueDate', i.due_date, 'status', i.status,
        'totalCents', i.total_cents, 'emissionStatus', i.emission_status,
        'paymentUrl', case when i.status in ('OPEN', 'OVERDUE') then i.payment_url end)
        order by i.competence desc nulls last)
      from (
        select * from gestor.platform_tenant_invoices i2
        where i2.tenant_id = t.id order by i2.competence desc nulls last, i2.created_at desc limit 12
      ) i
    ), '[]'::jsonb)
  ) order by o.trade_name), '[]'::jsonb)
  into v_tenants
  from gestor.platform_tenants t
  join gestor.organizations o on o.id = t.organization_id
  left join lateral (
    select * from gestor.platform_tenant_subscriptions s2
    where s2.tenant_id = t.id and s2.status in ('TRIAL', 'ACTIVE', 'PAST_DUE')
    order by s2.starts_at desc limit 1
  ) s on true
  left join gestor.platform_plans p on p.id = coalesce(s.plan_id, t.plan_id)
  where (v_tenant_filter is null or t.id = v_tenant_filter)
    and (v_platform or gestor_private.is_active_member(t.organization_id));

  if v_platform then
    select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'code', p.code::text, 'name', p.name,
      'billingCycle', p.billing_cycle, 'basePriceCents', p.base_price_cents, 'status', p.status)
      order by p.code), '[]'::jsonb)
    into v_plans
    from gestor.platform_plans p where p.status <> 'RETIRED';
  end if;

  return jsonb_build_object(
    'scope', case when v_platform then 'PLATFORM' else 'TENANT' end,
    'billingEnabled', gestor_private.saas_billing_enabled(),
    'jobEnabled', case when v_platform then (select job_enabled from gestor.platform_saas_billing_settings where id) end,
    'plans', coalesce(v_plans, '[]'::jsonb),
    'tenants', v_tenants
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- Privilégios
-- ---------------------------------------------------------------------------
revoke all on function gestor_private.saas_billing_enabled() from public, anon, authenticated;
revoke all on function gestor_private.saas_assert_platform_admin() from public, anon, authenticated;
revoke all on function gestor_private.saas_not_billable_reason(uuid) from public, anon, authenticated;
revoke all on function gestor_private.saas_competence(text) from public, anon, authenticated;
revoke all on function gestor_private.saas_generate_invoice(uuid, date) from public, anon, authenticated;
revoke all on function gestor.command_set_platform_plan_price(jsonb) from public, anon;
revoke all on function gestor.command_assign_tenant_plan(jsonb) from public, anon;
revoke all on function gestor.command_set_tenant_billing_profile(jsonb) from public, anon;
revoke all on function gestor.command_set_saas_billing_settings(jsonb) from public, anon;
revoke all on function gestor.command_generate_saas_invoice(jsonb) from public, anon;
revoke all on function gestor.saas_billing_runtime() from public, anon, authenticated;
revoke all on function gestor.saas_generate_due_invoices(text) from public, anon, authenticated;
revoke all on function gestor.saas_invoices_to_emit(integer, uuid[]) from public, anon, authenticated;
revoke all on function gestor.saas_release_invoice_emission(uuid, text) from public, anon, authenticated;
revoke all on function gestor.saas_record_invoice_emission(uuid, text, text, text, text, text) from public, anon, authenticated;
revoke all on function gestor.saas_apply_payment_event(text, jsonb) from public, anon, authenticated;
revoke all on function gestor.saas_billing_overview(jsonb) from public, anon;

grant execute on function gestor_private.saas_billing_enabled() to authenticated, service_role;
grant execute on function gestor_private.saas_assert_platform_admin() to authenticated, service_role;
grant execute on function gestor_private.saas_not_billable_reason(uuid) to service_role;
grant execute on function gestor_private.saas_competence(text) to authenticated, service_role;
grant execute on function gestor_private.saas_generate_invoice(uuid, date) to service_role;
grant execute on function gestor.command_set_platform_plan_price(jsonb) to authenticated, service_role;
grant execute on function gestor.command_assign_tenant_plan(jsonb) to authenticated, service_role;
grant execute on function gestor.command_set_tenant_billing_profile(jsonb) to authenticated, service_role;
grant execute on function gestor.command_set_saas_billing_settings(jsonb) to authenticated, service_role;
grant execute on function gestor.command_generate_saas_invoice(jsonb) to authenticated, service_role;
grant execute on function gestor.saas_billing_runtime() to service_role;
grant execute on function gestor.saas_generate_due_invoices(text) to service_role;
grant execute on function gestor.saas_invoices_to_emit(integer, uuid[]) to service_role;
grant execute on function gestor.saas_release_invoice_emission(uuid, text) to service_role;
grant execute on function gestor.saas_record_invoice_emission(uuid, text, text, text, text, text) to service_role;
grant execute on function gestor.saas_apply_payment_event(text, jsonb) to service_role;
grant execute on function gestor.saas_billing_overview(jsonb) to authenticated, service_role;

commit;

reset search_path;
