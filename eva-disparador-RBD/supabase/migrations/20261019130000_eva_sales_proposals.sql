-- Seller proposal pre-assembly ("pré-montagem"), owner decision 2026-10-16.
--
-- The seller never issues a charge or sends a payment link. On a lead assigned to
-- them, the seller assembles a proposal (PF plan or Empresa + lives, NR-1 only as
-- interest, PREPAID PIX or POSTPAID invoice for companies). The customer sees it in
-- the patient portal Financeiro tab and accepts and pays there. The plan is confirmed
-- only by the first payment (prepaid) or the billing acceptance (post-paid).
--
-- This migration owns the proposal entity only. It never creates eva_finance_contracts
-- rows: the contract session converts an accepted proposal through the private hooks
-- below. Prices come from a server-side tier table (Éden 02/03); the browser never
-- sends a price. Tables are private with RLS on and no grants; every RPC is SECURITY
-- DEFINER because of that, and each one checks its actor explicitly.

begin;

create table if not exists private.eva_sales_proposal_price_tiers (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  customer_kind text not null check (customer_kind in ('PERSON', 'COMPANY')),
  plan_code text not null check (plan_code in ('INDIVIDUAL', 'DUAL', 'FAMILY', 'COMPANY_LIVES')),
  min_lives integer not null check (min_lives >= 1),
  max_lives integer check (max_lives is null or max_lives >= min_lives),
  unit_amount_cents integer not null check (unit_amount_cents > 0),
  source text not null check (length(btrim(source)) between 1 and 200),
  effective_from date not null,
  created_at timestamptz not null default now(),
  constraint eva_sales_proposal_price_tiers_kind_plan check (
    (customer_kind = 'PERSON' and plan_code in ('INDIVIDUAL', 'DUAL', 'FAMILY'))
    or (customer_kind = 'COMPANY' and plan_code = 'COMPANY_LIVES')
  ),
  unique (empresa_id, customer_kind, plan_code, min_lives, effective_from)
);
alter table private.eva_sales_proposal_price_tiers enable row level security;
revoke all on table private.eva_sales_proposal_price_tiers from public, anon, authenticated;

create table if not exists private.eva_sales_proposals (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  seller_user_id uuid not null,
  customer_kind text not null check (customer_kind in ('PERSON', 'COMPANY')),
  plan_code text not null check (plan_code in ('INDIVIDUAL', 'DUAL', 'FAMILY', 'COMPANY_LIVES')),
  lives integer not null check (lives between 1 and 100000),
  unit_amount_cents integer not null check (unit_amount_cents > 0),
  monthly_amount_cents bigint not null check (monthly_amount_cents > 0),
  price_tier jsonb not null,
  billing_mode text not null default 'PREPAID' check (billing_mode in ('PREPAID', 'POSTPAID')),
  nr1_interest boolean not null default false,
  holder_cpf_digits text not null check (holder_cpf_digits ~ '^[0-9]{11}$'),
  company_cnpj_digits text check (company_cnpj_digits is null or company_cnpj_digits ~ '^[0-9]{14}$'),
  company_legal_name text check (company_legal_name is null or length(btrim(company_legal_name)) between 2 and 200),
  status text not null default 'DRAFT'
    check (status in ('DRAFT', 'SENT', 'ACCEPTED', 'CONFIRMED', 'CANCELLED')),
  valid_until date,
  contract_id uuid references public.eva_finance_contracts(id),
  sent_at timestamptz,
  accepted_at timestamptz,
  confirmed_at timestamptz,
  cancelled_at timestamptz,
  revision integer not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint eva_sales_proposals_kind_plan check (
    (customer_kind = 'PERSON' and plan_code in ('INDIVIDUAL', 'DUAL', 'FAMILY')
      and company_cnpj_digits is null and billing_mode = 'PREPAID')
    or (customer_kind = 'COMPANY' and plan_code = 'COMPANY_LIVES'
      and company_cnpj_digits is not null and company_legal_name is not null)
  ),
  constraint eva_sales_proposals_sent_validity check (status = 'DRAFT' or (sent_at is not null and valid_until is not null)),
  constraint eva_sales_proposals_contract_link check (status not in ('ACCEPTED', 'CONFIRMED') or contract_id is not null)
);
alter table private.eva_sales_proposals enable row level security;
revoke all on table private.eva_sales_proposals from public, anon, authenticated;

-- One open proposal per lead.
create unique index if not exists eva_sales_proposals_one_open_per_lead
  on private.eva_sales_proposals (lead_id)
  where status in ('DRAFT', 'SENT', 'ACCEPTED');
create index if not exists eva_sales_proposals_holder_idx
  on private.eva_sales_proposals (empresa_id, holder_cpf_digits)
  where status in ('SENT', 'ACCEPTED');
create unique index if not exists eva_sales_proposals_contract_idx
  on private.eva_sales_proposals (contract_id)
  where contract_id is not null;

-- Éden 02 (PF) and 03 (Empresa) prices, approved by the owner, vigentes desde 2026-10-15,
-- for the MobiMedical tenant only.
insert into private.eva_sales_proposal_price_tiers
  (empresa_id, customer_kind, plan_code, min_lives, max_lives, unit_amount_cents, source, effective_from)
select cfg.empresa_id, tier.customer_kind, tier.plan_code, tier.min_lives, tier.max_lives,
       tier.unit_amount_cents, tier.source, date '2026-10-15'
from public.eva_clinic_product_config cfg
join public.eva_products product on product.id = cfg.product_id and product.code = 'MOBIMEDICAL'
cross join (values
  ('PERSON', 'INDIVIDUAL', 1, 1, 3990, 'eden/02-planos-b2c.md'),
  ('PERSON', 'DUAL', 2, 2, 5990, 'eden/02-planos-b2c.md'),
  ('PERSON', 'FAMILY', 3, 3, 8990, 'eden/02-planos-b2c.md'),
  ('COMPANY', 'COMPANY_LIVES', 1, 4, 3990, 'eden/03-empresas-b2b.md'),
  ('COMPANY', 'COMPANY_LIVES', 5, 25, 2490, 'eden/03-empresas-b2b.md'),
  ('COMPANY', 'COMPANY_LIVES', 26, 50, 2190, 'eden/03-empresas-b2b.md'),
  ('COMPANY', 'COMPANY_LIVES', 51, 500, 1990, 'eden/03-empresas-b2b.md'),
  ('COMPANY', 'COMPANY_LIVES', 501, 1000, 1290, 'eden/03-empresas-b2b.md'),
  ('COMPANY', 'COMPANY_LIVES', 1001, null, 990, 'eden/03-empresas-b2b.md')
) as tier(customer_kind, plan_code, min_lives, max_lives, unit_amount_cents, source)
where cfg.provider_key = 'MOBIMEDICAL'
on conflict do nothing;

-- Price for a plan: the most recent effective tier that covers the lives.
create or replace function private.eva_sales_proposal_price(
  p_empresa_id uuid,
  p_customer_kind text,
  p_plan_code text,
  p_lives integer
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_tier private.eva_sales_proposal_price_tiers;
  v_lives integer := p_lives;
begin
  if p_customer_kind = 'PERSON' then
    v_lives := case p_plan_code when 'INDIVIDUAL' then 1 when 'DUAL' then 2 when 'FAMILY' then 3 end;
  elsif p_customer_kind <> 'COMPANY' or p_plan_code is distinct from 'COMPANY_LIVES' then
    v_lives := null;
  end if;
  if v_lives is null or v_lives < 1 or v_lives > 100000 then
    raise exception 'sales_proposal_plan_invalid' using errcode = '22023';
  end if;

  select tier.* into v_tier
  from private.eva_sales_proposal_price_tiers tier
  where tier.empresa_id = p_empresa_id
    and tier.customer_kind = p_customer_kind
    and tier.plan_code = p_plan_code
    and tier.effective_from <= current_date
    and (p_customer_kind = 'PERSON'
      or (v_lives >= tier.min_lives and (tier.max_lives is null or v_lives <= tier.max_lives)))
  order by tier.effective_from desc, tier.min_lives desc
  limit 1;
  if not found then
    raise exception 'sales_proposal_price_unavailable' using errcode = '22023';
  end if;

  return jsonb_build_object(
    'lives', v_lives,
    'unitAmountCents', v_tier.unit_amount_cents,
    'monthlyAmountCents',
      case when p_customer_kind = 'COMPANY' then v_tier.unit_amount_cents::bigint * v_lives
           else v_tier.unit_amount_cents::bigint end,
    'tier', jsonb_build_object(
      'minLives', v_tier.min_lives,
      'maxLives', v_tier.max_lives,
      'unitAmountCents', v_tier.unit_amount_cents,
      'source', v_tier.source,
      'effectiveFrom', v_tier.effective_from
    )
  );
end;
$function$;
revoke all on function private.eva_sales_proposal_price(uuid, text, text, integer)
  from public, anon, authenticated, service_role;

-- A seller may act on a lead only when it is assigned to them and they hold the
-- existing sales.proposal.manage capability in that company. The single owner may act
-- on any lead of the company. No new capability, no wider visibility.
create or replace function private.eva_sales_proposal_actor_lead(p_empresa_id uuid, p_lead_id uuid)
returns public.crm_leads
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_user uuid := auth.uid();
  v_lead public.crm_leads;
  v_owner boolean;
begin
  if v_user is null then
    raise exception 'sales_proposal_session_required' using errcode = '42501';
  end if;
  v_owner := coalesce(private.eva_is_active_single_owner(v_user), false);
  if not v_owner and not exists (
    select 1
    from public.crm_empresa_members member
    join public.crm_empresas empresa on empresa.id = member.empresa_id and empresa.active
    where member.empresa_id = p_empresa_id and member.user_id = v_user and member.active
  ) then
    raise exception 'sales_proposal_not_allowed' using errcode = '42501';
  end if;
  if not v_owner
    and not ('sales.proposal.manage' = any(private.eva_effective_capabilities(p_empresa_id, v_user))) then
    raise exception 'sales_proposal_not_allowed' using errcode = '42501';
  end if;

  select lead.* into v_lead
  from public.crm_leads lead
  where lead.id = p_lead_id
    and lead.empresa_id = p_empresa_id
    and lead.lifecycle_status = 'active'
    and (v_owner or lead.assigned_seller_id = v_user);
  if not found then
    raise exception 'sales_proposal_lead_not_found' using errcode = '42501';
  end if;
  return v_lead;
end;
$function$;
revoke all on function private.eva_sales_proposal_actor_lead(uuid, uuid)
  from public, anon, authenticated, service_role;

create or replace function private.eva_sales_proposal_mask(p_digits text)
returns text
language sql
immutable
set search_path = ''
as $function$
  select case
    when p_digits is null then null
    when length(p_digits) = 11 then '***.' || substr(p_digits, 4, 3) || '.***-' || substr(p_digits, 10, 2)
    else '**.' || substr(p_digits, 3, 3) || '.***/' || substr(p_digits, 9, 4) || '-**'
  end;
$function$;
revoke all on function private.eva_sales_proposal_mask(text) from public, anon, authenticated, service_role;

create or replace function private.eva_sales_proposal_json(p private.eva_sales_proposals)
returns jsonb
language sql
stable
set search_path = ''
as $function$
  select jsonb_build_object(
    'proposalId', p.id,
    'leadId', p.lead_id,
    'customerKind', p.customer_kind,
    'planCode', p.plan_code,
    'lives', p.lives,
    'unitAmountCents', p.unit_amount_cents,
    'monthlyAmountCents', p.monthly_amount_cents,
    'billingMode', p.billing_mode,
    'nr1Interest', p.nr1_interest,
    'holderCpfMasked', private.eva_sales_proposal_mask(p.holder_cpf_digits),
    'companyCnpjMasked', private.eva_sales_proposal_mask(p.company_cnpj_digits),
    'companyLegalName', p.company_legal_name,
    'status', case when p.status = 'SENT' and p.valid_until < current_date then 'EXPIRED' else p.status end,
    'validUntil', p.valid_until,
    'sentAt', p.sent_at,
    'acceptedAt', p.accepted_at,
    'confirmedAt', p.confirmed_at,
    'cancelledAt', p.cancelled_at,
    'revision', p.revision,
    'updatedAt', p.updated_at
  );
$function$;
revoke all on function private.eva_sales_proposal_json(private.eva_sales_proposals)
  from public, anon, authenticated, service_role;

create or replace function public.eva_seller_proposal_quote(
  p_empresa_id uuid,
  p_customer_kind text,
  p_plan_code text,
  p_lives integer
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or not (
    coalesce(private.eva_is_active_single_owner(v_user), false)
    or 'sales.proposal.manage' = any(private.eva_effective_capabilities(p_empresa_id, v_user))
  ) then
    raise exception 'sales_proposal_not_allowed' using errcode = '42501';
  end if;
  return private.eva_sales_proposal_price(p_empresa_id, p_customer_kind, p_plan_code, p_lives);
end;
$function$;
revoke all on function public.eva_seller_proposal_quote(uuid, text, text, integer) from public, anon, service_role;
grant execute on function public.eva_seller_proposal_quote(uuid, text, text, integer) to authenticated;

create or replace function public.eva_seller_proposal_save(p_empresa_id uuid, p_input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user uuid := auth.uid();
  v_lead public.crm_leads;
  v_kind text := upper(coalesce(p_input->>'customerKind', ''));
  v_plan text := upper(coalesce(p_input->>'planCode', ''));
  v_billing text := upper(coalesce(nullif(p_input->>'billingMode', ''), 'PREPAID'));
  v_cpf text := regexp_replace(coalesce(p_input->>'holderCpf', ''), '[^0-9]', '', 'g');
  v_cnpj text := nullif(regexp_replace(coalesce(p_input->>'companyCnpj', ''), '[^0-9]', '', 'g'), '');
  v_company text := nullif(btrim(coalesce(p_input->>'companyLegalName', '')), '');
  v_send boolean := coalesce((p_input->>'send')::boolean, false);
  v_nr1 boolean := coalesce((p_input->>'nr1Interest')::boolean, false);
  v_lives_input integer;
  v_price jsonb;
  v_existing private.eva_sales_proposals;
  v_saved private.eva_sales_proposals;
begin
  if jsonb_typeof(p_input) is distinct from 'object'
    or p_input - array['leadId', 'customerKind', 'planCode', 'lives', 'billingMode', 'nr1Interest',
      'holderCpf', 'companyCnpj', 'companyLegalName', 'send'] <> '{}'::jsonb then
    raise exception 'sales_proposal_unknown_fields' using errcode = '22023';
  end if;
  v_lead := private.eva_sales_proposal_actor_lead(p_empresa_id, (p_input->>'leadId')::uuid);

  if p_input ? 'lives' and jsonb_typeof(p_input->'lives') = 'number' then
    v_lives_input := (p_input->>'lives')::integer;
  end if;
  v_price := private.eva_sales_proposal_price(p_empresa_id, v_kind, v_plan, v_lives_input);

  if v_billing not in ('PREPAID', 'POSTPAID') or (v_billing = 'POSTPAID' and v_kind <> 'COMPANY') then
    raise exception 'sales_proposal_billing_mode_invalid' using errcode = '22023';
  end if;
  if not private.eva_clinic_valid_cpf(v_cpf) then
    raise exception 'sales_proposal_holder_cpf_invalid' using errcode = '22023';
  end if;
  if v_kind = 'COMPANY' then
    if v_cnpj is null or not private.eva_cnpj_checksum_valid(v_cnpj) then
      raise exception 'sales_proposal_company_cnpj_invalid' using errcode = '22023';
    end if;
    if v_company is null or length(v_company) < 2 or length(v_company) > 200 then
      raise exception 'sales_proposal_company_name_required' using errcode = '22023';
    end if;
  else
    v_cnpj := null;
    v_company := null;
  end if;

  perform pg_advisory_xact_lock(hashtextextended('sales.proposal:' || v_lead.id::text, 0));
  select proposal.* into v_existing
  from private.eva_sales_proposals proposal
  where proposal.lead_id = v_lead.id and proposal.status in ('DRAFT', 'SENT', 'ACCEPTED')
  for update;

  if found and v_existing.status = 'ACCEPTED' then
    raise exception 'sales_proposal_already_accepted' using errcode = '55000';
  end if;

  if found then
    update private.eva_sales_proposals
    set seller_user_id = v_user,
        customer_kind = v_kind,
        plan_code = v_plan,
        lives = (v_price->>'lives')::integer,
        unit_amount_cents = (v_price->>'unitAmountCents')::integer,
        monthly_amount_cents = (v_price->>'monthlyAmountCents')::bigint,
        price_tier = v_price->'tier',
        billing_mode = v_billing,
        nr1_interest = v_nr1,
        holder_cpf_digits = v_cpf,
        company_cnpj_digits = v_cnpj,
        company_legal_name = v_company,
        status = case when v_send then 'SENT' else 'DRAFT' end,
        sent_at = case when v_send then now() else null end,
        valid_until = case when v_send then current_date + 7 else null end,
        revision = revision + 1,
        updated_at = now()
    where id = v_existing.id
    returning * into v_saved;
  else
    insert into private.eva_sales_proposals (
      empresa_id, lead_id, seller_user_id, customer_kind, plan_code, lives, unit_amount_cents,
      monthly_amount_cents, price_tier, billing_mode, nr1_interest, holder_cpf_digits,
      company_cnpj_digits, company_legal_name, status, sent_at, valid_until
    ) values (
      p_empresa_id, v_lead.id, v_user, v_kind, v_plan, (v_price->>'lives')::integer,
      (v_price->>'unitAmountCents')::integer, (v_price->>'monthlyAmountCents')::bigint,
      v_price->'tier', v_billing, v_nr1, v_cpf, v_cnpj, v_company,
      case when v_send then 'SENT' else 'DRAFT' end,
      case when v_send then now() else null end,
      case when v_send then current_date + 7 else null end
    )
    returning * into v_saved;
  end if;

  insert into public.crm_lead_audit_events (empresa_id, lead_id, actor_user_id, source, action, metadata)
  values (p_empresa_id, v_lead.id, v_user, 'eva_v11',
    case when v_send then 'lead_proposal_sent' else 'lead_proposal_saved' end,
    jsonb_build_object('proposalId', v_saved.id, 'revision', v_saved.revision,
      'customerKind', v_saved.customer_kind, 'planCode', v_saved.plan_code, 'lives', v_saved.lives,
      'monthlyAmountCents', v_saved.monthly_amount_cents, 'billingMode', v_saved.billing_mode,
      'nr1Interest', v_saved.nr1_interest));

  return private.eva_sales_proposal_json(v_saved);
end;
$function$;
revoke all on function public.eva_seller_proposal_save(uuid, jsonb) from public, anon, service_role;
grant execute on function public.eva_seller_proposal_save(uuid, jsonb) to authenticated;

create or replace function public.eva_seller_proposal_cancel(p_empresa_id uuid, p_proposal_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_proposal private.eva_sales_proposals;
  v_lead public.crm_leads;
begin
  select proposal.* into v_proposal
  from private.eva_sales_proposals proposal
  where proposal.id = p_proposal_id and proposal.empresa_id = p_empresa_id;
  if not found then
    raise exception 'sales_proposal_not_found' using errcode = '42501';
  end if;
  v_lead := private.eva_sales_proposal_actor_lead(p_empresa_id, v_proposal.lead_id);

  update private.eva_sales_proposals
  set status = 'CANCELLED', cancelled_at = now(), revision = revision + 1, updated_at = now()
  where id = v_proposal.id and status in ('DRAFT', 'SENT')
  returning * into v_proposal;
  if not found then
    raise exception 'sales_proposal_not_cancellable' using errcode = '55000';
  end if;

  insert into public.crm_lead_audit_events (empresa_id, lead_id, actor_user_id, source, action, metadata)
  values (p_empresa_id, v_lead.id, auth.uid(), 'eva_v11', 'lead_proposal_cancelled',
    jsonb_build_object('proposalId', v_proposal.id, 'revision', v_proposal.revision));
  return private.eva_sales_proposal_json(v_proposal);
end;
$function$;
revoke all on function public.eva_seller_proposal_cancel(uuid, uuid) from public, anon, service_role;
grant execute on function public.eva_seller_proposal_cancel(uuid, uuid) to authenticated;

create or replace function public.eva_seller_proposals_for_lead(p_empresa_id uuid, p_lead_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_lead public.crm_leads;
begin
  v_lead := private.eva_sales_proposal_actor_lead(p_empresa_id, p_lead_id);
  return coalesce((
    select jsonb_agg(private.eva_sales_proposal_json(proposal) order by proposal.created_at desc, proposal.id)
    from private.eva_sales_proposals proposal
    where proposal.lead_id = v_lead.id and proposal.empresa_id = p_empresa_id
  ), '[]'::jsonb);
end;
$function$;
revoke all on function public.eva_seller_proposals_for_lead(uuid, uuid) from public, anon, service_role;
grant execute on function public.eva_seller_proposals_for_lead(uuid, uuid) to authenticated;

-- "Minhas vendas": the caller's own proposals, newest first.
create or replace function public.eva_seller_my_proposals(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or not exists (
    select 1 from public.crm_empresa_members member
    where member.empresa_id = p_empresa_id and member.user_id = v_user and member.active
  ) then
    raise exception 'sales_proposal_not_allowed' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(private.eva_sales_proposal_json(proposal)
      || jsonb_build_object('contactName', lead.contact_name)
      order by proposal.updated_at desc, proposal.id)
    from private.eva_sales_proposals proposal
    join public.crm_leads lead on lead.id = proposal.lead_id
    where proposal.id in (
      select p.id from private.eva_sales_proposals p
      where p.empresa_id = p_empresa_id and p.seller_user_id = v_user
      order by p.updated_at desc, p.id
      limit 100
    )
  ), '[]'::jsonb);
end;
$function$;
revoke all on function public.eva_seller_my_proposals(uuid) from public, anon, service_role;
grant execute on function public.eva_seller_my_proposals(uuid) to authenticated;

-- Patient read for the portal Financeiro tab: same native-session guard as
-- eva_patient_plan_financial_context; only proposals addressed to the patient's CPF.
create or replace function public.eva_patient_sales_proposals()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_scope jsonb;
  v_cpf text;
begin
  if not coalesce(private.eva_patient_auth_session_allowed(), false)
    or not private.eva_patient_plan_native_actor(auth.uid(), jsonb_build_object(
      'nativeSessionId', auth.jwt()->>'session_id',
      'nativeProof', coalesce(nullif(current_setting('request.headers', true), '')::jsonb->>'x-eva-patient-proof', ''))) then
    raise exception 'patient_plan_access_denied' using errcode = '42501';
  end if;
  v_scope := private.eva_patient_plan_scope(auth.uid(), false);
  select profile.cpf_digits into v_cpf
  from public.eva_identity_profiles profile
  where profile.user_id = auth.uid();

  return jsonb_build_object(
    'proposals', coalesce((
      select jsonb_agg(jsonb_build_object(
        'proposalId', proposal.id,
        'customerKind', proposal.customer_kind,
        'planCode', proposal.plan_code,
        'lives', proposal.lives,
        'unitAmountCents', proposal.unit_amount_cents,
        'monthlyAmountCents', proposal.monthly_amount_cents,
        'billingMode', proposal.billing_mode,
        'nr1Interest', proposal.nr1_interest,
        'companyLegalName', proposal.company_legal_name,
        'companyCnpjMasked', private.eva_sales_proposal_mask(proposal.company_cnpj_digits),
        'status', proposal.status,
        'validUntil', proposal.valid_until,
        'createdAt', proposal.created_at,
        -- First name only, so the patient recognises who prepared the proposal.
        'sellerFirstName', nullif(split_part(btrim(coalesce(seller.name, '')), ' ', 1), '')
      ) order by proposal.sent_at desc, proposal.id)
      from private.eva_sales_proposals proposal
      left join public.profiles seller on seller.id = proposal.seller_user_id
      -- Expired proposals (SENT past valid_until) are never returned: the portal can
      -- not offer to accept them.
      where v_cpf is not null
        and proposal.empresa_id = (v_scope->>'empresaId')::uuid
        and proposal.holder_cpf_digits = v_cpf
        and ((proposal.status = 'SENT' and proposal.valid_until >= current_date)
          or proposal.status = 'ACCEPTED')
    ), '[]'::jsonb),
    'externalEffects', false
  );
end;
$function$;
revoke all on function public.eva_patient_sales_proposals() from public, anon, service_role;
grant execute on function public.eva_patient_sales_proposals() to authenticated;

-- Hooks for the contract session's conversion RPC and activation trigger. Private, no
-- browser grant: callers are other SECURITY DEFINER functions.
create or replace function private.eva_sales_proposal_for_patient(p_user uuid, p_proposal_id uuid)
returns private.eva_sales_proposals
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_proposal private.eva_sales_proposals;
begin
  select proposal.* into v_proposal
  from private.eva_sales_proposals proposal
  join public.eva_identity_profiles profile
    on profile.user_id = p_user and profile.cpf_digits = proposal.holder_cpf_digits
  where proposal.id = p_proposal_id
    and proposal.status = 'SENT'
    and proposal.valid_until >= current_date;
  if not found then
    raise exception 'sales_proposal_unavailable' using errcode = '42501';
  end if;
  return v_proposal;
end;
$function$;
revoke all on function private.eva_sales_proposal_for_patient(uuid, uuid)
  from public, anon, authenticated, service_role;

create or replace function private.eva_sales_proposal_mark_accepted(p_proposal_id uuid, p_contract_id uuid)
returns private.eva_sales_proposals
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_proposal private.eva_sales_proposals;
begin
  if p_contract_id is null then
    raise exception 'sales_proposal_contract_required' using errcode = '22023';
  end if;
  update private.eva_sales_proposals
  set status = 'ACCEPTED', contract_id = p_contract_id, accepted_at = now(),
      revision = revision + 1, updated_at = now()
  where id = p_proposal_id and status = 'SENT' and valid_until >= current_date
    and exists (
      select 1 from public.eva_finance_contracts contract
      where contract.id = p_contract_id
        and contract.empresa_id = private.eva_sales_proposals.empresa_id
    )
  returning * into v_proposal;
  if not found then
    raise exception 'sales_proposal_unavailable' using errcode = '42501';
  end if;
  return v_proposal;
end;
$function$;
revoke all on function private.eva_sales_proposal_mark_accepted(uuid, uuid)
  from public, anon, authenticated, service_role;

create or replace function private.eva_sales_proposal_mark_confirmed(p_contract_id uuid)
returns private.eva_sales_proposals
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_proposal private.eva_sales_proposals;
begin
  update private.eva_sales_proposals
  set status = 'CONFIRMED', confirmed_at = now(), revision = revision + 1, updated_at = now()
  where contract_id = p_contract_id and status = 'ACCEPTED'
  returning * into v_proposal;
  -- A contract without a seller proposal (portal self-service) is a normal no-op.
  return v_proposal;
end;
$function$;
revoke all on function private.eva_sales_proposal_mark_confirmed(uuid)
  from public, anon, authenticated, service_role;

comment on table private.eva_sales_proposals is
  'Seller proposal pre-assembly (owner 2026-10-16). Customer accepts and pays in the portal; never a charge by itself.';

commit;
