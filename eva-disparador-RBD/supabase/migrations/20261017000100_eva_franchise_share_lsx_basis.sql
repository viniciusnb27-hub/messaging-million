-- CANDIDATE ONLY. Do not apply to production without explicit owner approval.
-- Owner decisions 2026-10-15/16: franchise share = 30% of profit, where
--   profit = received - reference tax - (covered lives x LSX reference per life).
-- Tax and LSX are Eva REFERENCE parameters, not NF/LSX invoice reconciliation:
-- tax = the issuing company's effective rate (Simples Nacional for MobiMedical);
-- when that rate changes, a new effective-dated version moves the share with it.
-- The gap up to the LSX monthly minimum is a MobiMedical cost and is never
-- deducted from the 30%. Without an approved tax AND LSX reference the accrual
-- fails closed. The owner-approved initial values are seeded at the end of this
-- file for MobiMedical only; later versions are approved in /gestao/revendas.
-- Posting, month close, wallet credit and payout stay gated by
-- 20261015065849_eva_franchise_share_verified_basis_gate; re-enabling them is a
-- separate follow-up migration.
begin;

create table private.eva_franchise_lsx_cost_references (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  version text not null check (char_length(btrim(version)) between 3 and 80),
  tier_code text not null check (tier_code ~ '^[A-Z0-9_]{2,40}$'),
  min_lives integer not null check (min_lives >= 0),
  max_lives integer check (max_lives is null or max_lives >= min_lives),
  cost_per_life_cents bigint not null check (cost_per_life_cents > 0),
  effective_from date not null,
  effective_until date check (effective_until is null or effective_until > effective_from),
  reason text not null check (char_length(btrim(reason)) between 5 and 500),
  command_id uuid not null references public.eva_commands(id) on delete restrict,
  approved_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  unique (empresa_id, version, tier_code)
);
alter table private.eva_franchise_lsx_cost_references enable row level security;
revoke all on table private.eva_franchise_lsx_cost_references from public, anon, authenticated;

-- References are evidence: never edited or deleted, only superseded by a new version.
create function private.eva_franchise_lsx_reference_immutable() returns trigger
language plpgsql set search_path = pg_catalog as $$
begin
  raise exception 'lsx_reference_immutable' using errcode='42501';
end; $$;
create trigger trg_eva_franchise_lsx_reference_immutable
  before update or delete on private.eva_franchise_lsx_cost_references
  for each row execute function private.eva_franchise_lsx_reference_immutable();
revoke all on function private.eva_franchise_lsx_reference_immutable() from public,anon,authenticated,service_role;

-- Effective tax rate of the company that issues the invoice (MobiMedical today:
-- Simples Nacional, Anexo V, faixa 1). Versioned and effective-dated per company.
create table private.eva_franchise_tax_references (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  version text not null check (char_length(btrim(version)) between 3 and 80),
  tax_regime text not null check (tax_regime in ('SIMPLES_NACIONAL','LUCRO_PRESUMIDO','LUCRO_REAL')),
  regime_detail text check (regime_detail is null or char_length(regime_detail) <= 200),
  rate_bps integer not null check (rate_bps between 1 and 10000),
  effective_from date not null,
  reason text not null check (char_length(btrim(reason)) between 5 and 500),
  command_id uuid not null references public.eva_commands(id) on delete restrict,
  approved_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  unique (empresa_id, version),
  unique (empresa_id, effective_from)
);
alter table private.eva_franchise_tax_references enable row level security;
revoke all on table private.eva_franchise_tax_references from public, anon, authenticated;
create trigger trg_eva_franchise_tax_reference_immutable
  before update or delete on private.eva_franchise_tax_references
  for each row execute function private.eva_franchise_lsx_reference_immutable();

alter table private.eva_franchise_share_entries
  add column if not exists tax_reference_id uuid references private.eva_franchise_tax_references(id) on delete restrict,
  add column if not exists covered_lives integer,
  add column if not exists lsx_reference_id uuid references private.eva_franchise_lsx_cost_references(id) on delete restrict,
  add column if not exists lsx_cost_cents bigint,
  add column if not exists basis_snapshot jsonb;

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,
  requires_human_approval,external_effect
) values('finance.franchise.lsx-reference.register','FINANCE','BUSINESS_UNIT','CUSTOM',
  'org.manage','HIGH',true,false),
  ('finance.franchise.tax-reference.register','FINANCE','BUSINESS_UNIT','CUSTOM',
  'org.manage','HIGH',true,false)
on conflict(command_type) do nothing;

-- Owner-only: register one LSX reference tier version (e.g. R$ 6,90 below 500 lives).
create function public.eva_franchise_lsx_reference_register(
  p_empresa_id uuid,p_version text,p_tier_code text,p_min_lives integer,p_max_lives integer,
  p_cost_per_life_cents bigint,p_effective_from date,p_reason text,p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := private.eva_revenda_assert_owner(p_empresa_id);
  v_command public.eva_commands; v_payload jsonb; v_result jsonb;
  v_command_id uuid := gen_random_uuid(); v_id uuid := gen_random_uuid();
begin
  if char_length(btrim(coalesce(p_version,''))) not between 3 and 80
    or coalesce(p_tier_code,'') !~ '^[A-Z0-9_]{2,40}$'
    or p_min_lives is null or p_min_lives < 0
    or (p_max_lives is not null and p_max_lives < p_min_lives)
    or p_cost_per_life_cents is null or p_cost_per_life_cents <= 0
    or p_effective_from is null
    or char_length(btrim(coalesce(p_reason,''))) not between 5 and 500
    or char_length(btrim(coalesce(p_idempotency_key,''))) not between 8 and 200 then
    raise exception 'lsx_reference_invalid_input' using errcode='22023';
  end if;
  v_payload := jsonb_build_object('version',btrim(p_version),'tierCode',p_tier_code,
    'minLives',p_min_lives,'maxLives',p_max_lives,'costPerLifeCents',p_cost_per_life_cents,
    'effectiveFrom',p_effective_from,'reason',btrim(p_reason));
  perform pg_advisory_xact_lock(hashtextextended('franchise-lsx:'||p_empresa_id::text,0));
  select * into v_command from public.eva_commands where empresa_id=p_empresa_id
    and idempotency_key=btrim(p_idempotency_key);
  if found then
    if v_command.command_type is distinct from 'finance.franchise.lsx-reference.register'
      or v_command.actor_user_id is distinct from v_actor
      or v_command.payload is distinct from v_payload then
      raise exception 'lsx_reference_idempotency_conflict' using errcode='22023';
    end if;
    return v_command.result;
  end if;
  -- A tier may not overlap another open tier of the same effective date.
  if exists(select 1 from private.eva_franchise_lsx_cost_references r
    where r.empresa_id=p_empresa_id and r.effective_from=p_effective_from
      and int4range(r.min_lives,coalesce(r.max_lives,2147483646),'[]')
       && int4range(p_min_lives,coalesce(p_max_lives,2147483646),'[]')) then
    raise exception 'lsx_reference_tier_overlap' using errcode='23505';
  end if;
  v_result := jsonb_build_object('referenceId',v_id,'commandId',v_command_id,'externalEffects',false);
  insert into public.eva_commands(id,empresa_id,command_type,aggregate_type,aggregate_id,
    idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,
    reason_code,result,actor_user_id,approved_by,approved_at)
  values(v_command_id,p_empresa_id,'finance.franchise.lsx-reference.register',
    'finance.franchise_lsx_reference',v_id,btrim(p_idempotency_key),v_payload,'EXECUTED',
    'org.manage','HIGH',false,false,'CLEVEL_DECISION',v_result,v_actor,v_actor,now());
  insert into private.eva_franchise_lsx_cost_references(id,empresa_id,version,tier_code,min_lives,
    max_lives,cost_per_life_cents,effective_from,reason,command_id,approved_by)
  values(v_id,p_empresa_id,btrim(p_version),p_tier_code,p_min_lives,p_max_lives,
    p_cost_per_life_cents,p_effective_from,btrim(p_reason),v_command_id,v_actor);
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,
    reason_code,payload,causation_id,actor_user_id)
  values(p_empresa_id,'finance.franchise_lsx_reference',v_id,'finance.franchise.lsx_reference.registered',
    'CLEVEL_DECISION',v_payload||v_result,v_command_id,v_actor);
  return v_result;
end; $$;

create function public.eva_franchise_lsx_references(p_empresa_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_user uuid := auth.uid(); v_rows jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'franchise.read.all') then
    raise exception 'Sem acesso referencia LSX' using errcode='42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'version',r.version,'tierCode',r.tier_code,
    'minLives',r.min_lives,'maxLives',r.max_lives,'costPerLifeCents',r.cost_per_life_cents,
    'effectiveFrom',r.effective_from,'effectiveUntil',r.effective_until,'createdAt',r.created_at)
    order by r.effective_from desc,r.min_lives),'[]'::jsonb) into v_rows
  from private.eva_franchise_lsx_cost_references r where r.empresa_id=p_empresa_id;
  return jsonb_build_object('references',v_rows);
end; $$;

-- Owner-only: register the issuing company's reference tax rate from a date on.
create function public.eva_franchise_tax_reference_register(
  p_empresa_id uuid,p_version text,p_tax_regime text,p_regime_detail text,p_rate_bps integer,
  p_effective_from date,p_reason text,p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := private.eva_revenda_assert_owner(p_empresa_id);
  v_command public.eva_commands; v_payload jsonb; v_result jsonb;
  v_command_id uuid := gen_random_uuid(); v_id uuid := gen_random_uuid();
begin
  if char_length(btrim(coalesce(p_version,''))) not between 3 and 80
    or p_tax_regime is null or p_tax_regime not in ('SIMPLES_NACIONAL','LUCRO_PRESUMIDO','LUCRO_REAL')
    or char_length(coalesce(p_regime_detail,'')) > 200
    or p_rate_bps is null or p_rate_bps not between 1 and 10000
    or p_effective_from is null
    or char_length(btrim(coalesce(p_reason,''))) not between 5 and 500
    or char_length(btrim(coalesce(p_idempotency_key,''))) not between 8 and 200 then
    raise exception 'tax_reference_invalid_input' using errcode='22023';
  end if;
  v_payload := jsonb_build_object('version',btrim(p_version),'taxRegime',p_tax_regime,
    'regimeDetail',nullif(btrim(coalesce(p_regime_detail,'')),''),'rateBps',p_rate_bps,
    'effectiveFrom',p_effective_from,'reason',btrim(p_reason));
  perform pg_advisory_xact_lock(hashtextextended('franchise-tax:'||p_empresa_id::text,0));
  select * into v_command from public.eva_commands where empresa_id=p_empresa_id
    and idempotency_key=btrim(p_idempotency_key);
  if found then
    if v_command.command_type is distinct from 'finance.franchise.tax-reference.register'
      or v_command.actor_user_id is distinct from v_actor
      or v_command.payload is distinct from v_payload then
      raise exception 'tax_reference_idempotency_conflict' using errcode='22023';
    end if;
    return v_command.result;
  end if;
  if exists(select 1 from private.eva_franchise_tax_references r
    where r.empresa_id=p_empresa_id and (r.effective_from=p_effective_from or r.version=btrim(p_version))) then
    raise exception 'tax_reference_already_exists' using errcode='23505';
  end if;
  v_result := jsonb_build_object('referenceId',v_id,'commandId',v_command_id,'externalEffects',false);
  insert into public.eva_commands(id,empresa_id,command_type,aggregate_type,aggregate_id,
    idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,
    reason_code,result,actor_user_id,approved_by,approved_at)
  values(v_command_id,p_empresa_id,'finance.franchise.tax-reference.register',
    'finance.franchise_tax_reference',v_id,btrim(p_idempotency_key),v_payload,'EXECUTED',
    'org.manage','HIGH',false,false,'CLEVEL_DECISION',v_result,v_actor,v_actor,now());
  insert into private.eva_franchise_tax_references(id,empresa_id,version,tax_regime,regime_detail,
    rate_bps,effective_from,reason,command_id,approved_by)
  values(v_id,p_empresa_id,btrim(p_version),p_tax_regime,nullif(btrim(coalesce(p_regime_detail,'')),''),
    p_rate_bps,p_effective_from,btrim(p_reason),v_command_id,v_actor);
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,
    reason_code,payload,causation_id,actor_user_id)
  values(p_empresa_id,'finance.franchise_tax_reference',v_id,'finance.franchise.tax_reference.registered',
    'CLEVEL_DECISION',v_payload||v_result,v_command_id,v_actor);
  return v_result;
end; $$;

create function public.eva_franchise_tax_references(p_empresa_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_user uuid := auth.uid(); v_rows jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'franchise.read.all') then
    raise exception 'Sem acesso referencia de imposto' using errcode='42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'version',r.version,'taxRegime',r.tax_regime,
    'regimeDetail',r.regime_detail,'rateBps',r.rate_bps,'effectiveFrom',r.effective_from,
    'createdAt',r.created_at) order by r.effective_from desc),'[]'::jsonb) into v_rows
  from private.eva_franchise_tax_references r where r.empresa_id=p_empresa_id;
  return jsonb_build_object('references',v_rows);
end; $$;

-- Covered lives under active MobiMedical plans in the company: selects the LSX tier.
create function private.eva_franchise_company_covered_lives(p_empresa_id uuid) returns integer
language sql stable security definer set search_path = '' as $$
  select coalesce(sum((c.commercial_snapshot->'patientPlan'->>'totalLives')::integer),0)::integer
    from public.eva_finance_contracts c
   where c.empresa_id=p_empresa_id and c.status='active' and c.cancelled_at is null
     and jsonb_typeof(c.commercial_snapshot->'patientPlan'->'totalLives')='number';
$$;

create or replace function private.eva_franchise_accrue_share_for_payment(p_payment_id uuid)
returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_receivable public.eva_finance_receivables;
  v_payment public.eva_finance_payments;
  v_contract public.eva_finance_contracts;
  v_assignment private.eva_franchise_customer_assignments;
  v_unit private.eva_business_units;
  v_ref private.eva_franchise_lsx_cost_references;
  v_tax_ref private.eva_franchise_tax_references;
  v_tax bigint;
  v_lives integer;
  v_company_lives integer;
  v_on date;
  v_lsx bigint;
  v_base bigint;
  v_share bigint;
  v_id uuid;
begin
  select * into v_receivable from public.eva_finance_receivables
   where payment_id=p_payment_id and status='available' and reversed_at is null;
  if not found or v_receivable.source_contract_id is null then return null; end if;
  select * into v_payment from public.eva_finance_payments where id=p_payment_id;
  select * into v_contract from public.eva_finance_contracts where id=v_receivable.source_contract_id;
  if not found or v_contract.status not in ('active','completed') or v_contract.cancelled_at is not null then
    return null;
  end if;

  -- The server-stamped contract origin wins; the legacy assignment is a fallback.
  if v_contract.business_unit_id is not null then
    select * into v_unit from private.eva_business_units
     where id=v_contract.business_unit_id and empresa_id=v_contract.empresa_id and active;
  else
    select * into v_assignment from private.eva_franchise_customer_assignments
     where empresa_id=v_contract.empresa_id and customer_id=v_contract.customer_id and active
       and (contract_id is null or contract_id=v_contract.id)
     order by (contract_id=v_contract.id) desc,assigned_at desc limit 1;
    if not found then return null; end if;
    select * into v_unit from private.eva_business_units where id=v_assignment.business_unit_id and active;
  end if;
  if not found or v_unit.unit_type<>'franchise_external' or v_unit.external_share_bps<>3000 then
    return null;
  end if;

  -- Fail closed: no covered-lives evidence or no approved LSX reference means no entry.
  if jsonb_typeof(v_contract.commercial_snapshot->'patientPlan'->'totalLives') is distinct from 'number' then
    return null;
  end if;
  v_lives := (v_contract.commercial_snapshot->'patientPlan'->>'totalLives')::integer;
  if v_lives is null or v_lives <= 0 then return null; end if;

  v_on := (coalesce(v_payment.paid_at,v_receivable.available_at,now()) at time zone 'America/Sao_Paulo')::date;
  v_company_lives := private.eva_franchise_company_covered_lives(v_contract.empresa_id);
  select * into v_ref from private.eva_franchise_lsx_cost_references r
   where r.empresa_id=v_contract.empresa_id
     and r.effective_from<=v_on and (r.effective_until is null or r.effective_until>v_on)
     and r.min_lives<=v_company_lives and (r.max_lives is null or v_company_lives<=r.max_lives)
   order by r.effective_from desc,r.created_at desc limit 1;
  if not found then return null; end if;
  -- Reference tax of the issuing company in force on the payment date.
  select * into v_tax_ref from private.eva_franchise_tax_references t
   where t.empresa_id=v_contract.empresa_id and t.effective_from<=v_on
   order by t.effective_from desc limit 1;
  if not found then return null; end if;

  v_tax := round(v_receivable.gross_amount_cents*v_tax_ref.rate_bps/10000.0)::bigint;
  v_lsx := v_lives::bigint*v_ref.cost_per_life_cents;
  v_base := greatest(v_receivable.gross_amount_cents-v_tax-v_lsx,0);
  v_share := round(v_base*3000/10000.0)::bigint;

  -- First calculation is frozen; a replay never rewrites the snapshot.
  insert into private.eva_franchise_share_entries(
    empresa_id,business_unit_id,payment_id,gross_received_cents,tax_cents,eligible_base_cents,
    share_bps,share_cents,status,covered_lives,lsx_reference_id,lsx_cost_cents,tax_reference_id,basis_snapshot
  ) values(
    v_contract.empresa_id,v_unit.id,p_payment_id,v_receivable.gross_amount_cents,
    v_tax,v_base,3000,v_share,'accrued',v_lives,v_ref.id,v_lsx,v_tax_ref.id,
    jsonb_build_object(
      'policyVersion','franchise-share-20261016',
      'formula','30% x max(0, received - received x taxReferenceRate - lives x lsxReferencePerLife)',
      'receivedCents',v_receivable.gross_amount_cents,
      'taxCents',v_tax,
      'taxReference',jsonb_build_object('id',v_tax_ref.id,'version',v_tax_ref.version,
        'taxRegime',v_tax_ref.tax_regime,'regimeDetail',v_tax_ref.regime_detail,
        'rateBps',v_tax_ref.rate_bps,'effectiveFrom',v_tax_ref.effective_from),
      'receivableTaxCents',v_receivable.tax_amount_cents,
      'coveredLives',v_lives,
      'companyCoveredLives',v_company_lives,
      'lsxReference',jsonb_build_object('id',v_ref.id,'version',v_ref.version,
        'tierCode',v_ref.tier_code,'costPerLifeCents',v_ref.cost_per_life_cents,
        'effectiveFrom',v_ref.effective_from),
      'lsxCostCents',v_lsx,
      'eligibleBaseCents',v_base,
      'shareBps',3000,
      'shareCents',v_share,
      'lsxMinimumGap','mobimedical_cost_not_deducted',
      'contractId',v_contract.id,
      'businessUnitId',v_unit.id,
      'calculatedOn',v_on
    )
  ) on conflict(business_unit_id,payment_id) do nothing
  returning id into v_id;
  if v_id is null then
    select id into v_id from private.eva_franchise_share_entries
     where business_unit_id=v_unit.id and payment_id=p_payment_id;
  end if;
  return v_id;
end;
$$;

revoke all on function private.eva_franchise_accrue_share_for_payment(uuid) from public,anon,authenticated;
revoke all on function private.eva_franchise_company_covered_lives(uuid) from public,anon,authenticated,service_role;
revoke all on function public.eva_franchise_lsx_reference_register(uuid,text,text,integer,integer,bigint,date,text,text) from public,anon,service_role;
revoke all on function public.eva_franchise_lsx_references(uuid) from public,anon,service_role;
grant execute on function public.eva_franchise_lsx_reference_register(uuid,text,text,integer,integer,bigint,date,text,text) to authenticated;
grant execute on function public.eva_franchise_lsx_references(uuid) to authenticated;
revoke all on function public.eva_franchise_tax_reference_register(uuid,text,text,text,integer,date,text,text) from public,anon,service_role;
revoke all on function public.eva_franchise_tax_references(uuid) from public,anon,service_role;
grant execute on function public.eva_franchise_tax_reference_register(uuid,text,text,text,integer,date,text,text) to authenticated;
grant execute on function public.eva_franchise_tax_references(uuid) to authenticated;

-- Owner approval given directly by Ederson on 2026-10-16: "Sim, eu aprovo: 15,5% de
-- imposto (Simples Anexo V) e R$ 6,90 por vida LSX como referências iniciais da
-- franquia, vigentes a partir de 16/10/2026, só para a empresa MobiMedical."
-- MobiMedical is resolved as the single company holding the approved MobiMedical
-- catalogue; the approval is attributed to the appointed C-Level owner. If either is
-- not unique, nothing is seeded and the accrual stays fail-closed. Any other company
-- and the 500+ lives tier stay unset until a new owner-approved version exists.
do $$
declare
  v_empresa uuid;
  v_owner uuid;
  v_count integer;
  v_tax_command uuid := gen_random_uuid();
  v_lsx_command uuid := gen_random_uuid();
  v_tax_id uuid := gen_random_uuid();
  v_lsx_id uuid := gen_random_uuid();
  v_from date := date '2026-10-16';
  v_reason text := 'Aprovação do dono em 2026-10-16: 15,5% de imposto (Simples Anexo V) e R$ 6,90 por vida LSX, só MobiMedical';
begin
  select count(distinct t.empresa_id) into v_count
    from private.eva_patient_plan_offer_terms t
   where t.catalog_version='mobimedical-20261007-v2';
  if v_count<>1 then return; end if;
  select distinct t.empresa_id into v_empresa
    from private.eva_patient_plan_offer_terms t
   where t.catalog_version='mobimedical-20261007-v2';
  select o.user_id into v_owner from private.eva_c_level_owner o where o.active;
  if v_owner is null then return; end if;

  insert into public.eva_commands(id,empresa_id,command_type,aggregate_type,aggregate_id,
    idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,
    reason_code,result,actor_user_id,approved_by,approved_at)
  values
    (v_tax_command,v_empresa,'finance.franchise.tax-reference.register','finance.franchise_tax_reference',v_tax_id,
     'seed-franchise-tax-reference-20261016',
     jsonb_build_object('version','simples-anexo-v-20261016','taxRegime','SIMPLES_NACIONAL',
       'regimeDetail','Anexo V, faixa 1','rateBps',1550,'effectiveFrom',v_from,'reason',v_reason),
     'EXECUTED','org.manage','HIGH',false,false,'CLEVEL_DECISION',
     jsonb_build_object('referenceId',v_tax_id,'commandId',v_tax_command,'externalEffects',false),
     v_owner,v_owner,now()),
    (v_lsx_command,v_empresa,'finance.franchise.lsx-reference.register','finance.franchise_lsx_reference',v_lsx_id,
     'seed-franchise-lsx-reference-20261016',
     jsonb_build_object('version','lsx-20261016-v1','tierCode','UNDER_500','minLives',0,'maxLives',499,
       'costPerLifeCents',690,'effectiveFrom',v_from,'reason',v_reason),
     'EXECUTED','org.manage','HIGH',false,false,'CLEVEL_DECISION',
     jsonb_build_object('referenceId',v_lsx_id,'commandId',v_lsx_command,'externalEffects',false),
     v_owner,v_owner,now());

  insert into private.eva_franchise_tax_references(id,empresa_id,version,tax_regime,regime_detail,
    rate_bps,effective_from,reason,command_id,approved_by)
  values(v_tax_id,v_empresa,'simples-anexo-v-20261016','SIMPLES_NACIONAL','Anexo V, faixa 1',
    1550,v_from,v_reason,v_tax_command,v_owner);
  insert into private.eva_franchise_lsx_cost_references(id,empresa_id,version,tier_code,min_lives,
    max_lives,cost_per_life_cents,effective_from,reason,command_id,approved_by)
  values(v_lsx_id,v_empresa,'lsx-20261016-v1','UNDER_500',0,499,690,v_from,v_reason,v_lsx_command,v_owner);

  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,
    reason_code,payload,causation_id,actor_user_id)
  values
    (v_empresa,'finance.franchise_tax_reference',v_tax_id,'finance.franchise.tax_reference.registered',
     'CLEVEL_DECISION',jsonb_build_object('rateBps',1550,'effectiveFrom',v_from,'source','owner_approval_20261016'),
     v_tax_command,v_owner),
    (v_empresa,'finance.franchise_lsx_reference',v_lsx_id,'finance.franchise.lsx_reference.registered',
     'CLEVEL_DECISION',jsonb_build_object('costPerLifeCents',690,'effectiveFrom',v_from,'source','owner_approval_20261016'),
     v_lsx_command,v_owner);
end $$;

commit;
