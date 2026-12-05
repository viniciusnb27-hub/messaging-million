-- Post-paid company lives get clinical access (owner, 2026-10-16/17).
-- A post-paid company contract (5+ lives, 20261019140100) activates on its
-- in-app billing acceptance, but until now none of its lives could use the PA
-- nor reach LSX: the clinical finance state only knew prepaid patient plans,
-- and the PA session needed an Asaas receipt that a company billed after use
-- never has.
--
-- * The company responsible (the contract buyer) lists each life's CPF in the
--   portal, up to the contract's lives. Only a hash and the last two digits are
--   kept. The responsible is a life only if they list their own CPF.
-- * Each life signs in to the portal with that CPF; the existing automatic
--   dependent claim then links the life (one plan per person: a CPF on two
--   rosters, or also on a prepaid slot, or a person with an own paid or overdue
--   plan, is not linked).
-- * EVA is the only billing and access authority. A linked life is PAGANTE
--   while the contract is accepted and active and no post-paid invoice is past
--   due unpaid (an invoice that should exist but was not issued counts as
--   overdue). It is ATRASADO on an overdue invoice or a suspended contract, and
--   CANCELADO when the life is removed, its identity no longer matches, or the
--   contract ended. A cancelled contract keeps access until its access_until
--   (end of the cycle already used, 20261019140100).
-- * Every life is an LSX Individual (203) holder, like Empresa 1-4. Coverage
--   runs to the end of the current month in Sao Paulo, so LSX never holds an
--   expiry past what EVA can prove; it renews when the month turns.
-- * LSX stays API-only through the existing paths: the patient's own PA
--   consent provisions it (eva_patient_clinic_paid_prepare), and the existing
--   financial reconciliation inactivates it when the state changes. No
--   provider call, token, secret or charge is created here; no backfill.
--
-- SECURITY DEFINER throughout: the roster is private (RLS on, no grants) and
-- the RPCs act only for the contract buyer behind the BFF proof
-- (private.eva_patient_contract_holder) or inside the existing claim.
begin;

create table private.eva_finance_postpaid_lives (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  cpf_sha256 text not null check (cpf_sha256 ~ '^[0-9a-f]{64}$'),
  cpf_hint text not null check (cpf_hint ~ '^[0-9]{2}$'),
  added_by_user_id uuid not null references auth.users(id),
  added_at timestamptz not null default now(),
  claimed_user_id uuid references auth.users(id),
  beneficiary_client_id uuid references public.crm_leads(id),
  claimed_at timestamptz,
  removed_by_user_id uuid references auth.users(id),
  removed_at timestamptz,
  check ((claimed_user_id is null)=(beneficiary_client_id is null) and (claimed_user_id is null)=(claimed_at is null)),
  check ((removed_by_user_id is null)=(removed_at is null))
);
create unique index eva_finance_postpaid_lives_cpf_uq
  on private.eva_finance_postpaid_lives(contract_id,cpf_sha256) where removed_at is null;
create unique index eva_finance_postpaid_lives_beneficiary_uq
  on private.eva_finance_postpaid_lives(empresa_id,product_id,beneficiary_client_id)
  where removed_at is null and beneficiary_client_id is not null;
create index eva_finance_postpaid_lives_identity_idx on private.eva_finance_postpaid_lives(cpf_sha256);
alter table private.eva_finance_postpaid_lives enable row level security;
revoke all on private.eva_finance_postpaid_lives from public,anon,authenticated,service_role;
create policy eva_finance_postpaid_lives_no_direct_access on private.eva_finance_postpaid_lives
  for all using (false) with check (false);

-- A life is claimed once and removed once; nothing else changes and nothing is deleted.
create function private.eva_finance_postpaid_lives_guard()
returns trigger language plpgsql set search_path='' as $$
begin
  if tg_op<>'UPDATE' or old.removed_at is not null
    or (new.id,new.empresa_id,new.product_id,new.contract_id,new.cpf_sha256,new.cpf_hint,new.added_by_user_id,new.added_at)
      is distinct from (old.id,old.empresa_id,old.product_id,old.contract_id,old.cpf_sha256,old.cpf_hint,old.added_by_user_id,old.added_at)
    or (old.claimed_user_id is not null
      and (new.claimed_user_id,new.beneficiary_client_id,new.claimed_at)
        is distinct from (old.claimed_user_id,old.beneficiary_client_id,old.claimed_at)) then
    raise exception 'postpaid_life_record_immutable' using errcode='42501';
  end if;
  return new;
end; $$;
revoke all on function private.eva_finance_postpaid_lives_guard() from public,anon,authenticated,service_role;
create trigger eva_finance_postpaid_lives_guard
  before update or delete on private.eva_finance_postpaid_lives
  for each row execute function private.eva_finance_postpaid_lives_guard();
create trigger eva_finance_postpaid_lives_no_truncate
  before truncate on private.eva_finance_postpaid_lives
  for each statement execute function private.eva_finance_contract_records_append_only();

-- One PA entitlement per linked life. It is evidence only together with the
-- live finance state below (see eva_finance_postpaid_pa_entitlement_ids).
create unique index eva_clinic_entitlements_postpaid_life_uq
  on public.eva_clinic_entitlements(empresa_id,source_ref) where source_ref like 'postpaid-life:%';

-- Lives can be listed and linked only on an accepted, active, not cancelled post-paid contract.
create function private.eva_finance_postpaid_lives_open(p_contract_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.eva_finance_contracts c
    where c.id=p_contract_id and c.billing_mode='POSTPAID' and c.status='active' and c.cancelled_at is null
      and c.fidelity_starts_on is not null and c.lives_count is not null
      and exists(select 1 from private.eva_finance_postpaid_billing_acceptances a where a.contract_id=c.id));
$$;
revoke all on function private.eva_finance_postpaid_lives_open(uuid) from public,anon,authenticated,service_role;

-- Overdue: an issued post-paid invoice past its due date and unpaid, or a
-- finished usage month whose invoice was never issued after its due date.
-- Due dates are compared on the Sao Paulo calendar.
create function private.eva_finance_postpaid_contract_overdue(p_contract_id uuid,p_today date)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.eva_finance_installments n
      where n.contract_id=p_contract_id and n.legacy_source='eva_postpaid_invoice'
        and n.status in ('pending','overdue','partial','refunded') and n.due_date<p_today)
    or exists(select 1 from public.eva_finance_contracts c
      left join private.eva_finance_contract_cancellations x on x.contract_id=c.id
      cross join lateral generate_series(date_trunc('month',c.fidelity_starts_on),
        date_trunc('month',p_today)-interval '1 month',interval '1 month') m
      where c.id=p_contract_id and c.fidelity_starts_on is not null
        and (x.id is null or m<=date_trunc('month',(x.access_until at time zone 'America/Sao_Paulo')::date-1))
        and private.eva_br_business_day((m+interval '1 month')::date,5)<p_today
        and not exists(select 1 from public.eva_finance_installments n
          where n.contract_id=c.id and n.legacy_source='eva_postpaid_invoice'
            and n.legacy_id=c.id::text||':'||to_char(m,'YYYY-MM')));
$$;
revoke all on function private.eva_finance_postpaid_contract_overdue(uuid,date) from public,anon,authenticated,service_role;

-- Every post-paid life is an LSX Individual. Activation requires that this
-- tenant's catalog actually binds plan 203 (catalog v2, recorded binding).
create function private.eva_finance_postpaid_provider_plan_bound(p_empresa_id uuid,p_product_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from private.eva_patient_plan_offer_terms t
    where t.empresa_id=p_empresa_id and t.product_id=p_product_id and t.provider_plan_id=203
      and t.catalog_version='mobimedical-20261007-v2' and t.binding_command_id is not null);
$$;
revoke all on function private.eva_finance_postpaid_provider_plan_bound(uuid,uuid) from public,anon,authenticated,service_role;

-- The clinical finance state gains the post-paid lives. An own paid or
-- overdue plan always governs; a post-paid life never overrides it.
alter function private.eva_patient_plan_financial_state(uuid,uuid,uuid) rename to eva_patient_plan_financial_state_own_plan;
revoke all on function private.eva_patient_plan_financial_state_own_plan(uuid,uuid,uuid) from public,anon,authenticated,service_role;
create function private.eva_patient_plan_financial_state(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb:=private.eva_patient_plan_financial_state_own_plan(p_empresa_id,p_product_id,p_client_id);
  l private.eva_finance_postpaid_lives; c public.eva_finance_contracts; x private.eva_finance_contract_cancellations;
  today date:=(now() at time zone 'America/Sao_Paulo')::date; v_status text; v_reason text; coverage timestamptz;
begin
  if state->>'financialStatus' in ('PAGANTE','ATRASADO') then return state; end if;
  select * into l from private.eva_finance_postpaid_lives
    where empresa_id=p_empresa_id and product_id=p_product_id and beneficiary_client_id=p_client_id
    order by (removed_at is null) desc,coalesce(removed_at,claimed_at) desc,id limit 1;
  if l.id is null then return state; end if;
  select * into c from public.eva_finance_contracts where id=l.contract_id and empresa_id=p_empresa_id;
  if c.id is null or c.billing_mode is distinct from 'POSTPAID' or c.fidelity_starts_on is null
    or not exists(select 1 from private.eva_finance_postpaid_billing_acceptances a where a.contract_id=c.id) then
    return state;
  end if;
  select * into x from private.eva_finance_contract_cancellations where contract_id=c.id;
  if l.removed_at is not null then v_status:='CANCELADO'; v_reason:='LIFE_REMOVED';
  elsif not exists(select 1 from public.eva_client_auth_links al
      join public.eva_identity_profiles ip on ip.user_id=al.user_id and ip.status='active'
      where al.empresa_id=l.empresa_id and al.user_id=l.claimed_user_id and al.client_id=l.beneficiary_client_id
        and al.status='ACTIVE' and encode(extensions.digest(ip.cpf_digits,'sha256'),'hex')=l.cpf_sha256) then
    v_status:='CANCELADO'; v_reason:='IDENTITY_MISMATCH';
  elsif x.id is not null and x.access_until<=now() then v_status:='CANCELADO'; v_reason:='CONTRACT_CANCELLED';
  elsif x.id is null and (c.status='cancelled' or c.cancelled_at is not null) then
    v_status:='CANCELADO'; v_reason:='CONTRACT_CANCELLED';
  elsif c.status not in ('active','suspended','cancelled') then v_status:='CANCELADO'; v_reason:='CONTRACT_ENDED';
  elsif c.status='suspended' then v_status:='ATRASADO'; v_reason:='CONTRACT_SUSPENDED';
  elsif private.eva_finance_postpaid_contract_overdue(c.id,today) then v_status:='ATRASADO'; v_reason:='INVOICE_OVERDUE';
  elsif not private.eva_finance_postpaid_provider_plan_bound(p_empresa_id,p_product_id) then
    return state;
  else
    v_status:='PAGANTE'; v_reason:='POSTPAID_ACTIVE';
    coverage:=(date_trunc('month',today)+interval '1 month')::date::timestamp at time zone 'America/Sao_Paulo';
    if x.id is not null then coverage:=least(coverage,x.access_until); end if;
  end if;
  return jsonb_build_object('role','holder','contractId',c.id,'financialStatus',v_status,'canConsultPaid',v_status='PAGANTE',
    'coverageUntil',coverage,'planCode',null,'providerPlanId',case when v_status='PAGANTE' then to_jsonb(203) else 'null'::jsonb end,
    'billingMode','POSTPAID','postpaidLifeId',l.id,'postpaidReason',v_reason,
    'version',encode(extensions.digest(jsonb_build_object('postpaidLifeId',l.id,'contractId',c.id,'status',v_status,
      'reason',v_reason,'coverageUntil',coverage,'cancellationId',x.id,'clientId',p_client_id)::text,'sha256'),'hex'))
    ||case when x.id is not null then jsonb_build_object('cancellationScheduled',true,'accessUntil',x.access_until) else '{}'::jsonb end;
end; $$;
revoke all on function private.eva_patient_plan_financial_state(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- PA evidence for a post-paid life: its entitlement, only while the live
-- finance state above says PAGANTE for that same life.
create function private.eva_finance_postpaid_pa_entitlement_ids(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns setof uuid language sql stable security definer set search_path='' as $$
  select ent.id from private.eva_finance_postpaid_lives l
    join public.eva_clinic_entitlements ent on ent.empresa_id=l.empresa_id and ent.product_id=l.product_id
      and ent.client_id=l.beneficiary_client_id and ent.source_ref='postpaid-life:'||l.id::text
      and ent.entitlement_type='PA' and ent.status='ACTIVE' and ent.valid_from<=now()
      and (ent.valid_until is null or ent.valid_until>=now())
    cross join lateral (select private.eva_patient_plan_financial_state(p_empresa_id,p_product_id,p_client_id) s) st
    where l.empresa_id=p_empresa_id and l.product_id=p_product_id and l.beneficiary_client_id=p_client_id
      and l.removed_at is null and st.s->>'financialStatus'='PAGANTE' and st.s->>'postpaidLifeId'=l.id::text;
$$;
revoke all on function private.eva_finance_postpaid_pa_entitlement_ids(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- True when the dependent claim of this CPF belongs to a post-paid roster:
-- the caller already holds a life, or an open roster lists the CPF.
create function private.eva_finance_postpaid_life_pending(p_user uuid,p_cpf text)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from private.eva_finance_postpaid_lives l
    where l.cpf_sha256=encode(extensions.digest(p_cpf,'sha256'),'hex') and l.removed_at is null
      and (l.claimed_user_id=p_user or (l.claimed_user_id is null and private.eva_finance_postpaid_lives_open(l.contract_id))));
$$;
revoke all on function private.eva_finance_postpaid_life_pending(uuid,text) from public,anon,authenticated,service_role;

-- Links the signed-in patient to the one open life listed for their CPF.
-- Ambiguity or conflict links nothing (claimed=false); the caller's guards
-- (patient actor, session, separate principal) already ran.
create function private.eva_finance_postpaid_life_claim(p_user uuid,p_cpf text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare h text:=encode(extensions.digest(p_cpf,'sha256'),'hex'); l private.eva_finance_postpaid_lives; scope jsonb;
  matches integer; own jsonb; v_client uuid; v_none jsonb:=jsonb_build_object('claimed',false,'externalEffects',false);
begin
  select * into l from private.eva_finance_postpaid_lives
    where cpf_sha256=h and removed_at is null and claimed_user_id=p_user for update;
  if l.id is not null then
    scope:=private.eva_patient_plan_scope(p_user,false);
    if l.beneficiary_client_id is distinct from (scope->>'clientId')::uuid then
      raise exception 'patient_plan_dependent_scope_denied' using errcode='42501';
    end if;
    return jsonb_build_object('claimed',true,'coverageProjected',false,'externalEffects',false);
  end if;
  select count(*) into matches from private.eva_finance_postpaid_lives pl
    where pl.cpf_sha256=h and pl.removed_at is null and pl.claimed_user_id is null and private.eva_finance_postpaid_lives_open(pl.contract_id);
  if matches<>1 or exists(select 1 from private.eva_patient_plan_slots s
      join public.eva_finance_contracts c on c.id=s.contract_id and c.empresa_id=s.empresa_id
      where s.cpf_sha256=h and (s.claimed_user_id is null or s.claimed_user_id=p_user)
        and c.status in ('draft','active','completed') and c.cancelled_at is null) then
    return v_none;
  end if;
  select pl.* into l from private.eva_finance_postpaid_lives pl
    where pl.cpf_sha256=h and pl.removed_at is null and pl.claimed_user_id is null and private.eva_finance_postpaid_lives_open(pl.contract_id)
    for update of pl;
  scope:=private.eva_patient_plan_scope(p_user,true);
  v_client:=(scope->>'clientId')::uuid;
  if v_client is null or l.empresa_id is distinct from (scope->>'empresaId')::uuid
    or l.product_id is distinct from (scope->>'productId')::uuid then
    raise exception 'patient_plan_dependent_scope_denied' using errcode='42501';
  end if;
  own:=private.eva_patient_plan_financial_state_own_plan(l.empresa_id,l.product_id,v_client);
  if own->>'financialStatus' in ('PAGANTE','ATRASADO')
    or exists(select 1 from public.eva_client_relationships r where r.empresa_id=l.empresa_id and r.product_id=l.product_id
      and r.beneficiary_client_id=v_client and r.relationship_type='DEPENDENT' and r.status='ACTIVE')
    or exists(select 1 from private.eva_finance_postpaid_lives o where o.empresa_id=l.empresa_id and o.product_id=l.product_id
      and o.beneficiary_client_id=v_client and o.removed_at is null) then
    return v_none||jsonb_build_object('conflict',true);
  end if;
  update private.eva_finance_postpaid_lives set claimed_user_id=p_user,beneficiary_client_id=v_client,claimed_at=now()
    where id=l.id;
  insert into public.eva_clinic_entitlements(empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,
    valid_from,valid_until,source_ref,metadata)
  values(l.empresa_id,l.product_id,v_client,'PA','ACTIVE',null,now(),null,'postpaid-life:'||l.id::text,
    jsonb_build_object('postpaidContractId',l.contract_id,'postpaidLifeId',l.id));
  return jsonb_build_object('claimed',true,'coverageProjected',true,'externalEffects',false);
end; $$;
revoke all on function private.eva_finance_postpaid_life_claim(uuid,text) from public,anon,authenticated,service_role;

-- What the responsible sees: lives listed (masked CPF, linked or not) and capacity.
create function private.eva_finance_postpaid_lives_view(p_contract_id uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('contractId',c.id,'livesCount',c.lives_count,
    'livesUsed',(select count(*) from private.eva_finance_postpaid_lives l where l.contract_id=c.id and l.removed_at is null),
    'open',private.eva_finance_postpaid_lives_open(c.id),
    'lives',coalesce((select jsonb_agg(jsonb_build_object('lifeId',l.id,'cpfMasked','***.***.***-'||l.cpf_hint,
      'linked',l.claimed_user_id is not null,'addedAt',l.added_at) order by l.added_at,l.id)
      from private.eva_finance_postpaid_lives l where l.contract_id=c.id and l.removed_at is null),'[]'::jsonb),
    'externalEffects',false)
  from public.eva_finance_contracts c where c.id=p_contract_id;
$$;
revoke all on function private.eva_finance_postpaid_lives_view(uuid) from public,anon,authenticated,service_role;

create function public.eva_patient_postpaid_lives(p_contract_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts:=private.eva_patient_contract_holder(p_contract_id);
begin
  if c.billing_mode<>'POSTPAID' then raise exception 'patient_postpaid_lives_unavailable' using errcode='42501'; end if;
  return private.eva_finance_postpaid_lives_view(c.id);
end; $$;
revoke all on function public.eva_patient_postpaid_lives(uuid) from public,anon,service_role;
grant execute on function public.eva_patient_postpaid_lives(uuid) to authenticated;

-- Lists one life by CPF. Replays return the same life; the contract's lives
-- are the limit. The responsible's own CPF is linked at once.
create function public.eva_patient_postpaid_life_add(p_contract_id uuid,p_cpf text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); c public.eva_finance_contracts:=private.eva_patient_contract_holder(p_contract_id);
  digits text:=regexp_replace(coalesce(p_cpf,''),'[^0-9]','','g'); h text; l private.eva_finance_postpaid_lives; used integer;
begin
  if not coalesce(private.eva_clinic_valid_cpf(digits),false) then
    raise exception 'patient_postpaid_life_cpf_invalid' using errcode='22023';
  end if;
  select * into c from public.eva_finance_contracts where id=c.id for update;
  if not private.eva_finance_postpaid_lives_open(c.id) then
    raise exception 'patient_postpaid_lives_closed' using errcode='42501';
  end if;
  h:=encode(extensions.digest(digits,'sha256'),'hex');
  select * into l from private.eva_finance_postpaid_lives where contract_id=c.id and cpf_sha256=h and removed_at is null;
  if l.id is null then
    select count(*) into used from private.eva_finance_postpaid_lives where contract_id=c.id and removed_at is null;
    if used>=c.lives_count then raise exception 'patient_postpaid_lives_full' using errcode='42501'; end if;
    insert into private.eva_finance_postpaid_lives(empresa_id,product_id,contract_id,cpf_sha256,cpf_hint,added_by_user_id)
    values(c.empresa_id,coalesce(c.commercial_snapshot#>>'{offer,sale_product_id}',
      (select o.sale_product_id::text from public.eva_finance_offers o where o.id=c.offer_id))::uuid,c.id,h,right(digits,2),uid);
  end if;
  if digits=private.eva_patient_identity_cpf(uid) and not private.eva_patient_principal_classified(uid) then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-dependent:'||digits,0));
    perform private.eva_finance_postpaid_life_claim(uid,digits);
  end if;
  return private.eva_finance_postpaid_lives_view(c.id);
end; $$;
revoke all on function public.eva_patient_postpaid_life_add(uuid,text) from public,anon,service_role;
grant execute on function public.eva_patient_postpaid_life_add(uuid,text) to authenticated;

-- Removes a life now: its PA entitlement expires and the finance state turns
-- CANCELADO, which the existing reconciliation carries to LSX.
create function public.eva_patient_postpaid_life_remove(p_contract_id uuid,p_life_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); c public.eva_finance_contracts:=private.eva_patient_contract_holder(p_contract_id);
  l private.eva_finance_postpaid_lives;
begin
  if c.billing_mode<>'POSTPAID' then raise exception 'patient_postpaid_lives_unavailable' using errcode='42501'; end if;
  select * into c from public.eva_finance_contracts where id=c.id for update;
  select * into l from private.eva_finance_postpaid_lives where id=p_life_id and contract_id=c.id for update;
  if l.id is null then raise exception 'patient_postpaid_life_not_found' using errcode='42501'; end if;
  if l.removed_at is null then
    update private.eva_finance_postpaid_lives set removed_at=now(),removed_by_user_id=uid where id=l.id;
    update public.eva_clinic_entitlements set status='EXPIRED',valid_until=greatest(valid_from,now()),updated_at=now()
      where empresa_id=l.empresa_id and source_ref='postpaid-life:'||l.id::text and status='ACTIVE';
  end if;
  return private.eva_finance_postpaid_lives_view(c.id);
end; $$;
revoke all on function public.eva_patient_postpaid_life_remove(uuid,uuid) from public,anon,service_role;
grant execute on function public.eva_patient_postpaid_life_remove(uuid,uuid) to authenticated;

-- Migration-only exact-fragment patching (same contract as
-- 20261017120000): each fragment must occur exactly once and OID, owner,
-- grants and security attributes must not change.
create function private.eva_finance_postpaid_lives_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'postpaid_lives_definition_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'postpaid_lives_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_finance_postpaid_lives_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

-- The portal's automatic dependent claim also links post-paid lives.
select private.eva_finance_postpaid_lives_patch('public.eva_patient_plan_claim_dependent()',
 $old$perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-dependent:'||ip.cpf_digits,0));$old$,
 $new$perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-dependent:'||ip.cpf_digits,0));
 if private.eva_finance_postpaid_life_pending(uid,ip.cpf_digits) then
  return private.eva_finance_postpaid_life_claim(uid,ip.cpf_digits); end if;$new$);

-- PA evidence: an Asaas receipt (unchanged) or a post-paid life in good standing.
select private.eva_finance_postpaid_lives_patch('private.eva_clinic_received_pa_entitlement_ids(uuid,uuid,uuid)',
 $old$and reversal.normalized_event->>'category'='REVIEW_REQUIRED');$old$,
 $new$and reversal.normalized_event->>'category'='REVIEW_REQUIRED')
  union all
  select postpaid.id from private.eva_finance_postpaid_pa_entitlement_ids(p_empresa_id,p_product_id,p_beneficiary_client_id) postpaid(id);$new$);

drop function private.eva_finance_postpaid_lives_patch(regprocedure,text,text);

notify pgrst, 'reload schema';
commit;
