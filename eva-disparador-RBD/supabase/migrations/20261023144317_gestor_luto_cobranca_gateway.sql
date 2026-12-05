-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610200210_luto_cobranca_gateway.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente H19 / L19 (Cruzeiro do Sul): emissão no Asaas para a família e o
-- boleto/Pix do mês.
--
-- Problemas confirmados na base 22f3695f:
--   * a emissão no Asaas (_shared/payment-gateway.ts) só sabia criar o cliente
--     Asaas a partir de um cadastro de counterparties (veículos). A família da
--     Luto é households/people, sem counterparty, então a emissão parava em
--     "Cadastro do cliente incompleto";
--   * nada emitia sozinho o boleto/Pix da mensalidade: o Asaas só emitia quando
--     o cliente pedia a segunda via no portal.
--
-- O que esta migration cria:
--   1. gestor.person_gateway_customers: o cliente Asaas criado (ou achado pelo
--      CPF) para a pessoa titular, gravado por pessoa, por empresa e por
--      ambiente do Asaas (SANDBOX/PRODUCTION). Só o id do cliente no Asaas;
--      nenhum CPF, nome ou e-mail. Nada é apagado: id que o Asaas não reconhece
--      mais vira STALE e a próxima emissão cria/acha outro.
--   2. Tipo de rotina novo ISSUE_PLAN_GATEWAY_CHARGES (lista inteira repetida
--      na check constraint) e a lista padrão de rotinas de planos com ele
--      (lista inteira repetida, a partir da 202610200030). A rotina roda no
--      scheduled-jobs-worker, que chama funeral-billing-worker/issue.ts
--      (precisa da API do Asaas, então não é SQL). Em run_safe_job_handler o
--      tipo continua no "DELEGATED" de sempre; a função não muda.
--   3. gestor_private.plan_gateway_lead_days: X = planRules.pricing.dueDate.sendDaysBefore
--      (dias antes do vencimento). Pendente (PENDENTE_CLIENTE ou sem regra) =
--      5 dias, marcado como pendente no resultado (leadDaysPending).
--   4. gestor.plan_gateway_charge_candidates: o que a rotina deve emitir hoje.
--      Só empresa de planos com gateway ASAAS. Respeita a chave liga/desliga
--      billing.create_external_charges (system_switches, desligada por
--      padrão): desligada, só conta o que seria emitido (dryRun) e não muda
--      nada. Ligada, abre (PLANNED -> OPEN) as mensalidades que vencem dentro
--      de X dias e devolve as OPEN do motor universal (acordo SUBSCRIPTION) que
--      vencem de hoje até hoje + X e ainda não têm cobrança viva em gateway.
--      O valor não sai daqui: sai de command_create_universal_charge, chamado
--      pela rotina com chave de idempotência por mensalidade.
--   5. Divisão do pagamento (split): continua desligada (decisão do dono;
--      chave billing.split). O resultado só informa a chave; o ponto de
--      extensão fica em payment-gateway.ts (chargeSplitRules).
--
-- O webhook do Asaas (já endurecido na L21) não muda: a cobrança sai com o
-- externalReference flow:<organization_id>:<receivable_obligation_id> e
-- command_process_asaas_webhook_event (202610170021) já resolve a obrigação
-- universal e chama gestor.command_record_universal_payment.
--
-- Isolamento (regra do dono): só empresa de planos (gestor_private.tenant_uses_plan_jobs)
-- recebe a rotina e só ela tem candidatos. Celomar e demais empresas de
-- veículos não ganham rotina nova e a emissão deles (counterparty) não muda.

-- ---------------------------------------------------------------------------
-- 1. Cliente do gateway por pessoa
-- ---------------------------------------------------------------------------

create table if not exists gestor.person_gateway_customers (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  person_id uuid not null references gestor.people(id),
  provider text not null default 'ASAAS' check (provider in ('ASAAS')),
  environment text not null check (environment in ('SANDBOX', 'PRODUCTION')),
  external_customer_id text not null
    check (external_customer_id ~ '^[A-Za-z0-9_-]{1,100}$'),
  status text not null default 'ACTIVE' check (status in ('ACTIVE', 'STALE')),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, person_id, provider, environment)
);

comment on table gestor.person_gateway_customers is
  'Cliente no gateway (Asaas) da pessoa titular, por empresa e ambiente. Só o id externo; sem dado pessoal.';

create index if not exists person_gateway_customers_external_idx
  on gestor.person_gateway_customers(provider, environment, external_customer_id);

drop trigger if exists person_gateway_customers_touch_updated_at on gestor.person_gateway_customers;
create trigger person_gateway_customers_touch_updated_at
before update on gestor.person_gateway_customers
for each row execute function gestor_private.touch_updated_at();

-- Só o servidor (service_role) lê e grava. RLS ligada e sem política: nenhum
-- usuário do app enxerga a tabela.
alter table gestor.person_gateway_customers enable row level security;
revoke all on table gestor.person_gateway_customers from public, anon, authenticated;
grant all on table gestor.person_gateway_customers to service_role;

-- ---------------------------------------------------------------------------
-- 2. Tipo de rotina novo e lista padrão de rotinas
-- ---------------------------------------------------------------------------

-- Lista inteira: 202609200005 + 202609200020 + RUN_COLLECTION_CADENCE (0014)
-- + EXPIRE_VEHICLE_RESERVATIONS (0022) + ISSUE_PLAN_GATEWAY_CHARGES (esta).
-- Antes de trocar, confere que a constraint atual não tem tipo fora desta
-- lista (outra frente pode ter acrescentado um): nesse caso para com erro em
-- vez de apagar o tipo da outra frente.
do $$
declare
  v_definition text;
  v_current text[];
  v_full text[] := array[
    'GENERATE_INVOICES',
    'CREATE_EXTERNAL_CHARGES',
    'MARK_OVERDUE',
    'EMIT_DELINQUENCY_EVENTS',
    'SUSPEND_BENEFITS',
    'END_WAITING_PERIODS',
    'MAKE_COMMISSIONS_ELIGIBLE',
    'RECONCILE_MANUAL',
    'DELIVER_EVA_OUTBOX',
    'RETRY_INTEGRATIONS',
    'MONITOR_DEAD_LETTERS',
    'CHECK_PROVIDER_HEALTH',
    'PURGE_TEMPORARY_FILES',
    'GENERATE_ASSET_RECEIVABLES',
    'MARK_ASSET_RECEIVABLES_OVERDUE',
    'EXPIRE_PUBLIC_PAYMENT_SESSIONS',
    'RUN_COLLECTION_CADENCE',
    'EXPIRE_VEHICLE_RESERVATIONS',
    'ISSUE_PLAN_GATEWAY_CHARGES'
  ];
  v_unknown text[];
begin
  select pg_get_constraintdef(c.oid)
    into v_definition
  from pg_constraint c
  where c.conrelid = 'gestor.scheduled_jobs'::regclass
    and c.conname = 'scheduled_jobs_job_type_check';

  if v_definition is not null then
    select array_agg(distinct s.value order by s.value)
      into v_current
    from (
      select (regexp_matches(v_definition, '([A-Z][A-Z0-9_]{2,})', 'g'))[1] as value
    ) s
    where s.value not in ('ANY', 'ARRAY', 'TEXT', 'CHECK', 'JOB_TYPE');

    select array_agg(value) into v_unknown
    from unnest(coalesce(v_current, array[]::text[])) as value
    where value <> all (v_full);
    if v_unknown is not null then
      raise exception 'scheduled_jobs_job_type_check tem tipos fora da lista da H19: %', v_unknown;
    end if;

    alter table gestor.scheduled_jobs drop constraint scheduled_jobs_job_type_check;
  end if;

  alter table gestor.scheduled_jobs
    add constraint scheduled_jobs_job_type_check
    check (job_type in (
      'GENERATE_INVOICES',
      'CREATE_EXTERNAL_CHARGES',
      'MARK_OVERDUE',
      'EMIT_DELINQUENCY_EVENTS',
      'SUSPEND_BENEFITS',
      'END_WAITING_PERIODS',
      'MAKE_COMMISSIONS_ELIGIBLE',
      'RECONCILE_MANUAL',
      'DELIVER_EVA_OUTBOX',
      'RETRY_INTEGRATIONS',
      'MONITOR_DEAD_LETTERS',
      'CHECK_PROVIDER_HEALTH',
      'PURGE_TEMPORARY_FILES',
      'GENERATE_ASSET_RECEIVABLES',
      'MARK_ASSET_RECEIVABLES_OVERDUE',
      'EXPIRE_PUBLIC_PAYMENT_SESSIONS',
      'RUN_COLLECTION_CADENCE',
      'EXPIRE_VEHICLE_RESERVATIONS',
      'ISSUE_PLAN_GATEWAY_CHARGES'
    ));
end;
$$;

-- Lista inteira das rotinas padrão de planos (202610200030), mais
-- ISSUE_PLAN_GATEWAY_CHARGES às 08:00 (depois do GENERATE_INVOICES das 02:00,
-- que abre as mensalidades do mês, e do MARK_OVERDUE das 06:00).
create or replace function gestor_private.default_scheduled_jobs()
returns table (job_type text, schedule_expression text, configuration jsonb)
language sql
immutable
set search_path = ''
as $$
  values
    ('GENERATE_INVOICES', '0 2 * * *', '{}'::jsonb),
    ('MARK_OVERDUE', '0 6 * * *', '{}'::jsonb),
    ('EMIT_DELINQUENCY_EVENTS', '15 6 * * *', '{}'::jsonb),
    ('END_WAITING_PERIODS', '15 6 * * *', '{}'::jsonb),
    ('MAKE_COMMISSIONS_ELIGIBLE', '30 6 * * *', '{}'::jsonb),
    ('SUSPEND_BENEFITS', '0 7 * * *', '{}'::jsonb),
    ('ISSUE_PLAN_GATEWAY_CHARGES', '0 8 * * *', '{"requires_provider":"ASAAS"}'::jsonb),
    ('RETRY_INTEGRATIONS', '*/10 * * * *', '{}'::jsonb),
    ('MONITOR_DEAD_LETTERS', '*/15 * * * *', '{}'::jsonb),
    ('CHECK_PROVIDER_HEALTH', '*/5 * * * *', '{}'::jsonb),
    ('RECONCILE_MANUAL', '0 4 * * *', '{"requires_provider":"MANUAL"}'::jsonb),
    ('DELIVER_EVA_OUTBOX', '*/5 * * * *', '{"requires_provider":"EVA"}'::jsonb)
$$;

revoke all on function gestor_private.default_scheduled_jobs() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Dias antes do vencimento (planRules)
-- ---------------------------------------------------------------------------

-- planRules.pricing.dueDate.sendDaysBefore. Pendente do cliente
-- (PENDENTE_CLIENTE, texto, nulo, ausente ou fora de 0..60) = 5 dias, com
-- pending = true. O número 5 é padrão seguro, não valor do cliente.
create or replace function gestor_private.plan_gateway_lead_days(target_organization_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_days integer := gestor_private.plan_rule_int(
    gestor_private.plan_rules(target_organization_id), array['pricing','dueDate','sendDaysBefore']
  );
begin
  if v_days is null or v_days < 0 or v_days > 60 then
    return jsonb_build_object('days', 5, 'pending', true, 'source', 'PENDENTE_CLIENTE');
  end if;
  return jsonb_build_object('days', v_days, 'pending', false, 'source', 'planRules.pricing.dueDate.sendDaysBefore');
end;
$$;

revoke all on function gestor_private.plan_gateway_lead_days(uuid) from public, anon, authenticated;
grant execute on function gestor_private.plan_gateway_lead_days(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- 4. Mensalidades a emitir no gateway
-- ---------------------------------------------------------------------------

-- Devolve, sem dado pessoal (só ids, datas e a descrição da mensalidade):
--   planTenant, gateway, externalChargesEnabled (billing.create_external_charges),
--   splitEnabled (billing.split, só informativo), leadDays, leadDaysPending,
--   today, until, dryRun, opened (PLANNED -> OPEN agora), wouldIssue e
--   candidates: [{obligationId, billingAgreementId, agreementNumber,
--   description, sequence, dueDate, householdId, payerPersonId}].
-- Fica de fora a mensalidade que já tem cobrança viva (CREATED, REGISTERED ou
-- PENDING) com id externo em qualquer gateway: é o que torna a rotina
-- idempotente junto com a chave de idempotência da cobrança local.
create or replace function gestor.plan_gateway_charge_candidates(
  target_organization_id uuid,
  target_date date default null,
  max_items integer default 200
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_today date;
  v_lead jsonb;
  v_days integer;
  v_until date;
  v_gateway text;
  v_enabled boolean;
  v_split boolean;
  v_opened integer := 0;
  v_limit integer := least(greatest(coalesce(max_items, 200), 1), 1000);
  v_candidates jsonb;
  v_count integer;
begin
  if target_organization_id is null then
    raise exception using errcode = '22023', message = 'Empresa obrigatória.';
  end if;

  if not gestor_private.tenant_uses_plan_jobs(target_organization_id) then
    return jsonb_build_object('planTenant', false, 'skipped', 'NOT_PLAN_TENANT', 'candidates', '[]'::jsonb);
  end if;

  v_gateway := coalesce(gestor_private.payment_gateway_for(target_organization_id)->>'gateway', 'MANUAL');
  if v_gateway <> 'ASAAS' then
    return jsonb_build_object(
      'planTenant', true, 'gateway', v_gateway, 'skipped', 'GATEWAY_NOT_ASAAS', 'candidates', '[]'::jsonb
    );
  end if;

  v_today := coalesce(target_date, gestor_private.organization_today(target_organization_id));
  v_lead := gestor_private.plan_gateway_lead_days(target_organization_id);
  v_days := (v_lead->>'days')::integer;
  v_until := v_today + v_days;

  select coalesce(bool_or(s.enabled), false) into v_enabled
  from gestor.system_switches s
  where s.organization_id = target_organization_id
    and s.switch_key = 'billing.create_external_charges';
  select coalesce(bool_or(s.enabled), false) into v_split
  from gestor.system_switches s
  where s.organization_id = target_organization_id
    and s.switch_key = 'billing.split';

  -- Chave ligada: abre o que vence dentro de X dias (a abertura do
  -- GENERATE_INVOICES usa o mesmo campo, com padrão 0 = só o mês corrente).
  if v_enabled then
    update gestor.receivable_obligations ro
    set status = 'OPEN', updated_at = timezone('utc', now())
    from gestor.billing_agreements ba
    where ba.id = ro.billing_agreement_id
      and ba.organization_id = target_organization_id
      and ba.source_kind = 'SUBSCRIPTION'
      and ba.status in ('ACTIVE', 'SUSPENDED')
      and ro.organization_id = target_organization_id
      and ro.status = 'PLANNED'
      and ro.due_date <= v_until;
    get diagnostics v_opened = row_count;
  end if;

  with eligible as (
    select ro.id, ro.billing_agreement_id, ba.number, ro.description, ro.sequence, ro.due_date,
           coalesce(ba.household_id, ca.household_id) as household_id
    from gestor.receivable_obligations ro
    join gestor.billing_agreements ba
      on ba.id = ro.billing_agreement_id and ba.organization_id = ro.organization_id
    left join gestor.customer_accounts ca
      on ca.id = ba.customer_account_id and ca.organization_id = ba.organization_id
    where ro.organization_id = target_organization_id
      and ba.source_kind = 'SUBSCRIPTION'
      and ba.status in ('ACTIVE', 'SUSPENDED')
      and ro.status = 'OPEN'
      and ro.due_date between v_today and v_until
      and ro.original_amount_cents + ro.correction_cents - ro.paid_amount_cents - ro.waived_amount_cents > 0
      and not exists (
        select 1 from gestor.charges c
        where c.organization_id = ro.organization_id
          and c.invoice_id = ro.invoice_id
          and c.external_id is not null
          and c.status in ('CREATED', 'REGISTERED', 'PENDING')
      )
  )
  select count(*)::integer,
         coalesce(jsonb_agg(jsonb_build_object(
           'obligationId', e.id,
           'billingAgreementId', e.billing_agreement_id,
           'agreementNumber', e.number,
           'description', e.description,
           'sequence', e.sequence,
           'dueDate', e.due_date,
           'householdId', e.household_id,
           'payerPersonId', h.primary_person_id
         ) order by e.due_date, e.number, e.sequence) filter (where e.rn <= v_limit), '[]'::jsonb)
    into v_count, v_candidates
  from (
    select eligible.*, row_number() over (order by due_date, number, sequence) as rn
    from eligible
  ) e
  left join gestor.households h
    on h.id = e.household_id and h.organization_id = target_organization_id;

  return jsonb_build_object(
    'planTenant', true,
    'gateway', v_gateway,
    'externalChargesEnabled', v_enabled,
    'splitEnabled', v_split,
    'leadDays', v_days,
    'leadDaysPending', (v_lead->>'pending')::boolean,
    'today', v_today,
    'until', v_until,
    'dryRun', not v_enabled,
    'opened', v_opened,
    'wouldIssue', v_count,
    'candidates', case when v_enabled then v_candidates else '[]'::jsonb end
  );
end;
$$;

revoke all on function gestor.plan_gateway_charge_candidates(uuid, date, integer) from public, anon, authenticated;
grant execute on function gestor.plan_gateway_charge_candidates(uuid, date, integer) to service_role;

-- Empresas de planos que já existem ganham a rotina nova (idempotente: não
-- mexe em rotina existente).
select gestor_private.ensure_default_scheduled_jobs_all();

commit;

reset search_path;
