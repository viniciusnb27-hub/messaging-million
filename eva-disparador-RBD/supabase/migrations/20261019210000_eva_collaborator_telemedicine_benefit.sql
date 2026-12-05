-- "Cortesia — equipe interna" (owner, 2026-10-17): every collaborator and every seller
-- gets a MobiMedical patient account paid by EVA, as a courtesy plan with that
-- name in the CRM and the portal. Collaborators are EVA staff (owner, C-Level,
-- employees) and all franchise staff (franchisee and every seller, CLT and MEI).
--
-- * No charge to the person, no contract, no installment, no receivable: the
--   courtesy is not revenue and never reaches seller commission or the
--   franchise share.
-- * A collaborator is eligible while their EVA identity is active with a staff
--   role, their profile is active, and they are an active company member, an
--   active commercial team member or the owner of an active franchise unit.
--   Eligibility is checked live: leaving the team (deactivated or removed)
--   turns the finance state CANCELADO and the existing reconciliation
--   inactivates LSX. Revocation is also explicit.
-- * The CPF is unique per EVA identity, so a collaborator with a CPF uses the
--   separate patient account (eva_patient_principal_*, already live): their
--   staff identity links to their own MobiMedical CRM lead by the same phone,
--   and the self-binding card plus a WhatsApp code opens the portal. The grant
--   below prepares that link in one click (phone on the staff identity when it
--   has none, staff identity <-> lead link) and records the benefit.
-- * The finance state of that lead is PAGANTE (LSX Individual 203, coverage to
--   the end of the Sao Paulo month, renewed when the month turns) while the
--   collaborator is eligible. An own paid or overdue plan, or a post-paid life
--   in good standing, always governs. The holder only (owner decision):
--   dependents are not covered by the courtesy; a dependent is added only to a
--   paying plan, and then that plan covers them.
-- * PA evidence: one entitlement per benefit, evidence only together with the
--   live state, like post-paid lives (20261019170000).
--
-- SECURITY DEFINER throughout: the benefit table is private (RLS on, no
-- grants); the C-Level RPCs authorize inside
-- (private.eva_patient_principal_assert: active C-Level with org.manage on
-- the MobiMedical tenant) and every write is an audited command.
begin;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('patient.collaborator_benefit.change','PATIENT','PRINCIPAL_BINDING','CUSTOM','org.manage','HIGH',false,false)
on conflict(command_type) do nothing;

create table private.eva_collaborator_benefits (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  collaborator_user_id uuid not null references auth.users(id) on delete restrict,
  beneficiary_client_id uuid not null references public.crm_leads(id) on delete restrict,
  cpf_sha256 text not null check (cpf_sha256 ~ '^[0-9a-f]{64}$'),
  granted_by_user_id uuid not null references auth.users(id),
  granted_at timestamptz not null default now(),
  grant_command_id uuid not null references public.eva_commands(id),
  revoked_by_user_id uuid references auth.users(id),
  revoked_at timestamptz,
  revoke_command_id uuid references public.eva_commands(id),
  check ((revoked_at is null)=(revoked_by_user_id is null) and (revoked_at is null)=(revoke_command_id is null))
);
create unique index eva_collaborator_benefits_active_user_uq
  on private.eva_collaborator_benefits(empresa_id,product_id,collaborator_user_id) where revoked_at is null;
create unique index eva_collaborator_benefits_active_client_uq
  on private.eva_collaborator_benefits(empresa_id,product_id,beneficiary_client_id) where revoked_at is null;
alter table private.eva_collaborator_benefits enable row level security;
revoke all on private.eva_collaborator_benefits from public,anon,authenticated,service_role;
create policy eva_collaborator_benefits_no_direct_access on private.eva_collaborator_benefits
  for all using (false) with check (false);

-- Granted once, revoked once; nothing else changes and nothing is deleted.
create function private.eva_collaborator_benefits_guard()
returns trigger language plpgsql set search_path='' as $$
begin
  if tg_op<>'UPDATE' or old.revoked_at is not null
    or (new.id,new.empresa_id,new.product_id,new.collaborator_user_id,new.beneficiary_client_id,new.cpf_sha256,
        new.granted_by_user_id,new.granted_at,new.grant_command_id)
      is distinct from (old.id,old.empresa_id,old.product_id,old.collaborator_user_id,old.beneficiary_client_id,old.cpf_sha256,
        old.granted_by_user_id,old.granted_at,old.grant_command_id) then
    raise exception 'collaborator_benefit_record_immutable' using errcode='42501';
  end if;
  return new;
end; $$;
revoke all on function private.eva_collaborator_benefits_guard() from public,anon,authenticated,service_role;
create trigger eva_collaborator_benefits_guard
  before update or delete on private.eva_collaborator_benefits
  for each row execute function private.eva_collaborator_benefits_guard();
create trigger eva_collaborator_benefits_no_truncate
  before truncate on private.eva_collaborator_benefits
  for each statement execute function private.eva_finance_contract_records_append_only();

create unique index eva_clinic_entitlements_collaborator_benefit_uq
  on public.eva_clinic_entitlements(empresa_id,source_ref) where source_ref like 'collaborator-benefit:%';

-- Live eligibility of one collaborator.
create function private.eva_collaborator_eligible(p_user_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.eva_identity_profiles i
      join public.profiles pr on pr.id=i.user_id and pr.active
      join auth.users u on u.id=i.user_id and u.deleted_at is null and (u.banned_until is null or u.banned_until<=now())
      where i.user_id=p_user_id and i.status='active' and i.eva_role<>'client')
    and (exists(select 1 from public.crm_empresa_members m join public.crm_empresas e on e.id=m.empresa_id and e.active
          where m.user_id=p_user_id and m.active)
      or exists(select 1 from public.commercial_team_members tm join public.commercial_teams t on t.id=tm.team_id and t.active
          where tm.seller_user_id=p_user_id and tm.active)
      or exists(select 1 from private.eva_business_units bu where bu.franchise_owner_user_id=p_user_id and bu.active));
$$;
revoke all on function private.eva_collaborator_eligible(uuid) from public,anon,authenticated,service_role;

-- The finance state gains the benefit after own plans and post-paid lives.
alter function private.eva_patient_plan_financial_state(uuid,uuid,uuid) rename to eva_patient_plan_financial_state_postpaid;
revoke all on function private.eva_patient_plan_financial_state_postpaid(uuid,uuid,uuid) from public,anon,authenticated,service_role;
create function private.eva_patient_plan_financial_state(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb:=private.eva_patient_plan_financial_state_postpaid(p_empresa_id,p_product_id,p_client_id);
  b private.eva_collaborator_benefits; today date:=(now() at time zone 'America/Sao_Paulo')::date;
  v_status text; v_reason text; coverage timestamptz;
begin
  if state->>'financialStatus' in ('PAGANTE','ATRASADO') then return state; end if;
  select * into b from private.eva_collaborator_benefits
    where empresa_id=p_empresa_id and product_id=p_product_id and beneficiary_client_id=p_client_id
    order by (revoked_at is null) desc,coalesce(revoked_at,granted_at) desc,id limit 1;
  if b.id is null then return state; end if;
  if b.revoked_at is not null then v_status:='CANCELADO'; v_reason:='BENEFIT_REVOKED';
  elsif not private.eva_collaborator_eligible(b.collaborator_user_id) then v_status:='CANCELADO'; v_reason:='COLLABORATOR_INACTIVE';
  elsif not exists(select 1 from public.eva_client_auth_links al
      join public.eva_identity_profiles ip on ip.user_id=al.user_id and ip.status='active'
      where al.empresa_id=b.empresa_id and al.user_id=b.collaborator_user_id and al.client_id=b.beneficiary_client_id
        and al.status='ACTIVE' and encode(extensions.digest(ip.cpf_digits,'sha256'),'hex')=b.cpf_sha256) then
    v_status:='CANCELADO'; v_reason:='IDENTITY_MISMATCH';
  elsif not private.eva_finance_postpaid_provider_plan_bound(p_empresa_id,p_product_id) then
    return state;
  else
    v_status:='PAGANTE'; v_reason:='COLLABORATOR_ACTIVE';
    coverage:=(date_trunc('month',today)+interval '1 month')::date::timestamp at time zone 'America/Sao_Paulo';
  end if;
  return jsonb_build_object('role','holder','contractId',null,'financialStatus',v_status,'canConsultPaid',v_status='PAGANTE',
    'coverageUntil',coverage,'planCode','CORTESIA_EQUIPE_INTERNA','planLabel','Cortesia — equipe interna',
    'providerPlanId',case when v_status='PAGANTE' then to_jsonb(203) else 'null'::jsonb end,
    'billingMode','COURTESY','collaboratorBenefitId',b.id,'benefitReason',v_reason,
    'version',encode(extensions.digest(jsonb_build_object('collaboratorBenefitId',b.id,'status',v_status,
      'reason',v_reason,'coverageUntil',coverage,'clientId',p_client_id)::text,'sha256'),'hex'));
end; $$;
revoke all on function private.eva_patient_plan_financial_state(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- PA evidence: the benefit's entitlement, only while the live state says
-- PAGANTE for that same benefit.
create function private.eva_collaborator_benefit_pa_entitlement_ids(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns setof uuid language sql stable security definer set search_path='' as $$
  select ent.id from private.eva_collaborator_benefits b
    join public.eva_clinic_entitlements ent on ent.empresa_id=b.empresa_id and ent.product_id=b.product_id
      and ent.client_id=b.beneficiary_client_id and ent.source_ref='collaborator-benefit:'||b.id::text
      and ent.entitlement_type='PA' and ent.status='ACTIVE' and ent.valid_from<=now()
      and (ent.valid_until is null or ent.valid_until>=now())
    cross join lateral (select private.eva_patient_plan_financial_state(p_empresa_id,p_product_id,p_client_id) s) st
    where b.empresa_id=p_empresa_id and b.product_id=p_product_id and b.beneficiary_client_id=p_client_id
      and b.revoked_at is null and st.s->>'financialStatus'='PAGANTE' and st.s->>'collaboratorBenefitId'=b.id::text;
$$;
revoke all on function private.eva_collaborator_benefit_pa_entitlement_ids(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- One audited command per grant or revoke.
create function private.eva_collaborator_benefit_command(p_empresa uuid,p_product uuid,p_action text,p_collaborator uuid,
  p_reason text,p_payload jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_command uuid:=gen_random_uuid(); v_receipt jsonb;
begin
  v_receipt:=p_payload||jsonb_build_object('action',p_action,'collaboratorUserId',p_collaborator,'externalEffects',false);
  insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
    required_capability,risk_class,external_effect,reason_code,actor_user_id,result)
  values(v_command,p_empresa,p_product,'patient.collaborator_benefit.change','COLLABORATOR_BENEFIT',p_collaborator,
    'collaborator-benefit:'||p_action||':'||v_command::text,
    v_receipt||jsonb_build_object('reasonHash',encode(extensions.digest(btrim(p_reason),'sha256'),'hex')),
    'EXECUTED','org.manage','HIGH',false,'CLEVEL_DECISION',auth.uid(),v_receipt);
  perform private.eva_emit_event_for_command(v_command,v_receipt);
  return v_command;
end; $$;
revoke all on function private.eva_collaborator_benefit_command(uuid,uuid,text,uuid,text,jsonb) from public,anon,authenticated,service_role;

-- What blocks one collaborator, and the lead the benefit would cover.
create function private.eva_collaborator_benefit_target(p_empresa uuid,p_user uuid,p_phone text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare ip public.eva_identity_profiles; v_phone text; v_link public.eva_client_auth_links; v_lead uuid; v_leads integer;
  blockers text[]:=array[]::text[];
begin
  select * into ip from public.eva_identity_profiles where user_id=p_user;
  if ip.user_id is null or ip.eva_role='client' then
    return jsonb_build_object('blockers',jsonb_build_array('NOT_A_COLLABORATOR'));
  end if;
  if not private.eva_collaborator_eligible(p_user) then blockers:=array_append(blockers,'NOT_ELIGIBLE'); end if;
  if not coalesce(private.eva_clinic_valid_cpf(ip.cpf_digits),false) then blockers:=array_append(blockers,'CPF_MISSING'); end if;
  v_phone:=coalesce(private.eva_patient_principal_phone(ip.phone),private.eva_patient_principal_phone(p_phone));
  if v_phone is null then blockers:=array_append(blockers,'PHONE_MISSING');
  elsif ip.phone is not null and private.eva_patient_principal_phone(p_phone) is not null
    and private.eva_patient_principal_phone(p_phone)<>private.eva_patient_principal_phone(ip.phone) then
    blockers:=array_append(blockers,'PHONE_DIFFERS');
  elsif exists(select 1 from public.eva_identity_profiles o where o.user_id<>p_user
      and private.eva_patient_principal_phone(o.phone)=v_phone) then
    blockers:=array_append(blockers,'PHONE_IN_USE');
  end if;
  select * into v_link from public.eva_client_auth_links where empresa_id=p_empresa and user_id=p_user;
  if v_link.id is not null then
    if v_link.status<>'ACTIVE' then blockers:=array_append(blockers,'LEAD_LINK_INACTIVE'); else v_lead:=v_link.client_id; end if;
  elsif v_phone is not null then
    select count(*),(array_agg(l.id order by l.id))[1] into v_leads,v_lead from public.crm_leads l
      where l.empresa_id=p_empresa and l.lifecycle_status<>'archived'
        and private.eva_patient_principal_phone(l.contact_number)=v_phone;
    if v_leads=0 then blockers:=array_append(blockers,'LEAD_MISSING'); v_lead:=null;
    elsif v_leads>1 then blockers:=array_append(blockers,'LEAD_AMBIGUOUS'); v_lead:=null;
    elsif exists(select 1 from public.eva_client_auth_links a where a.empresa_id=p_empresa and a.client_id=v_lead) then
      blockers:=array_append(blockers,'LEAD_LINKED_TO_ANOTHER_ACCOUNT'); v_lead:=null;
    end if;
  end if;
  return jsonb_build_object('blockers',to_jsonb(blockers),'phone',v_phone,'clientId',v_lead,
    'linkExists',v_link.id is not null,'cpfSha256',case when coalesce(private.eva_clinic_valid_cpf(ip.cpf_digits),false)
      then encode(extensions.digest(ip.cpf_digits,'sha256'),'hex') end);
end; $$;
revoke all on function private.eva_collaborator_benefit_target(uuid,uuid,text) from public,anon,authenticated,service_role;

create function private.eva_collaborator_benefit_grant_one(p_empresa uuid,p_product uuid,p_user uuid,p_phone text,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare t jsonb; b private.eva_collaborator_benefits; v_command uuid; v_id uuid:=gen_random_uuid();
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('collaborator-benefit:'||p_user,0));
  select * into b from private.eva_collaborator_benefits
    where empresa_id=p_empresa and product_id=p_product and collaborator_user_id=p_user and revoked_at is null;
  if b.id is not null then
    return jsonb_build_object('userId',p_user,'status','GRANTED','benefitId',b.id,'replayed',true);
  end if;
  t:=private.eva_collaborator_benefit_target(p_empresa,p_user,p_phone);
  if jsonb_array_length(t->'blockers')>0 then
    return jsonb_build_object('userId',p_user,'status','BLOCKED','blockers',t->'blockers');
  end if;
  if exists(select 1 from private.eva_collaborator_benefits where empresa_id=p_empresa and product_id=p_product
      and beneficiary_client_id=(t->>'clientId')::uuid and revoked_at is null) then
    return jsonb_build_object('userId',p_user,'status','BLOCKED','blockers',jsonb_build_array('LEAD_ALREADY_COVERED'));
  end if;
  v_command:=private.eva_collaborator_benefit_command(p_empresa,p_product,'grant',p_user,p_reason,
    jsonb_build_object('benefitId',v_id,'clientId',t->>'clientId','phoneSet',(select phone is null from public.eva_identity_profiles where user_id=p_user),
      'linkCreated',not (t->>'linkExists')::boolean));
  update public.eva_identity_profiles set phone=t->>'phone' where user_id=p_user and phone is null;
  if not (t->>'linkExists')::boolean then
    insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by)
    values(p_empresa,(t->>'clientId')::uuid,p_user,'ACTIVE',auth.uid());
  end if;
  insert into private.eva_collaborator_benefits(id,empresa_id,product_id,collaborator_user_id,beneficiary_client_id,cpf_sha256,
    granted_by_user_id,grant_command_id)
  values(v_id,p_empresa,p_product,p_user,(t->>'clientId')::uuid,t->>'cpfSha256',auth.uid(),v_command);
  insert into public.eva_clinic_entitlements(empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,
    valid_from,valid_until,source_ref,metadata)
  values(p_empresa,p_product,(t->>'clientId')::uuid,'PA','ACTIVE',null,now(),null,'collaborator-benefit:'||v_id::text,
    jsonb_build_object('collaboratorBenefitId',v_id))
  on conflict do nothing;
  return jsonb_build_object('userId',p_user,'status','GRANTED','benefitId',v_id,'replayed',false);
end; $$;
revoke all on function private.eva_collaborator_benefit_grant_one(uuid,uuid,uuid,text,text) from public,anon,authenticated,service_role;

create function private.eva_collaborator_benefit_reason(p_reason text)
returns void language plpgsql immutable set search_path='' as $$
begin
  if length(btrim(coalesce(p_reason,''))) not between 10 and 500 then
    raise exception 'collaborator_benefit_reason_required' using errcode='22023';
  end if;
end; $$;
revoke all on function private.eva_collaborator_benefit_reason(text) from public,anon,authenticated,service_role;

-- C-Level: every collaborator with its benefit status and what blocks it.
create function public.eva_collaborator_benefit_overview(p_empresa uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa);
begin
  return jsonb_build_object('empresaId',p_empresa,'collaborators',coalesce((
    select jsonb_agg(row order by row->>'name') from (
      select jsonb_build_object('userId',i.user_id,'name',coalesce(nullif(btrim(i.display_name),''),pr.name,'Colaborador'),
        'role',i.eva_role,'planLabel','Cortesia — equipe interna','eligible',private.eva_collaborator_eligible(i.user_id),
        'status',case when b.id is null then 'NOT_GRANTED'
          when (private.eva_patient_plan_financial_state(p_empresa,v_product,b.beneficiary_client_id)->>'collaboratorBenefitId')
            is distinct from b.id::text then 'OWN_PLAN'
          else private.eva_patient_plan_financial_state(p_empresa,v_product,b.beneficiary_client_id)->>'financialStatus' end,
        'benefitId',b.id,'grantedAt',b.granted_at,
        'patientAccessActive',exists(select 1 from private.eva_patient_principal_bindings pb
          where pb.canonical_identity_user_id=i.user_id and pb.status='ACTIVE'),
        'blockers',case when b.id is null then private.eva_collaborator_benefit_target(p_empresa,i.user_id,null)->'blockers'
          else '[]'::jsonb end) as row
      from public.eva_identity_profiles i
      left join public.profiles pr on pr.id=i.user_id
      left join private.eva_collaborator_benefits b on b.empresa_id=p_empresa and b.product_id=v_product
        and b.collaborator_user_id=i.user_id and b.revoked_at is null
      where i.eva_role<>'client' and (i.status='active' or b.id is not null)) rows),'[]'::jsonb),
    'dependentsIncluded',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_collaborator_benefit_overview(uuid) from public,anon,service_role;
grant execute on function public.eva_collaborator_benefit_overview(uuid) to authenticated;

-- C-Level, one click: grants one collaborator. p_phone is used only when the
-- staff identity has no phone yet (the same mobile as their CRM lead).
create function public.eva_collaborator_benefit_grant(p_empresa uuid,p_user_id uuid,p_reason text,p_phone text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa);
begin
  perform private.eva_collaborator_benefit_reason(p_reason);
  if p_user_id is null then raise exception 'collaborator_benefit_user_required' using errcode='22023'; end if;
  return private.eva_collaborator_benefit_grant_one(p_empresa,v_product,p_user_id,p_phone,p_reason)||jsonb_build_object('externalEffects',false);
end; $$;
revoke all on function public.eva_collaborator_benefit_grant(uuid,uuid,text,text) from public,anon,service_role;
grant execute on function public.eva_collaborator_benefit_grant(uuid,uuid,text,text) to authenticated;

-- C-Level, one click: grants every eligible collaborator nothing blocks;
-- returns each one's outcome (blocked ones say why).
create function public.eva_collaborator_benefit_grant_all(p_empresa uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); r record; results jsonb:='[]'::jsonb;
begin
  perform private.eva_collaborator_benefit_reason(p_reason);
  for r in select i.user_id from public.eva_identity_profiles i
    where i.eva_role<>'client' and i.status='active' order by i.user_id loop
    results:=results||jsonb_build_array(private.eva_collaborator_benefit_grant_one(p_empresa,v_product,r.user_id,null,p_reason));
  end loop;
  return jsonb_build_object('results',results,
    'granted',(select count(*) from jsonb_array_elements(results) x where x->>'status'='GRANTED' and x->>'replayed'='false'),
    'blocked',(select count(*) from jsonb_array_elements(results) x where x->>'status'='BLOCKED'),
    'externalEffects',false);
end; $$;
revoke all on function public.eva_collaborator_benefit_grant_all(uuid,text) from public,anon,service_role;
grant execute on function public.eva_collaborator_benefit_grant_all(uuid,text) to authenticated;

-- C-Level: ends a benefit now (the live state turns CANCELADO and LSX is
-- inactivated by the existing reconciliation). Leaving the team does this
-- automatically through eligibility; the CRM link and phone stay.
create function public.eva_collaborator_benefit_revoke(p_empresa uuid,p_benefit_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); b private.eva_collaborator_benefits; v_command uuid;
begin
  perform private.eva_collaborator_benefit_reason(p_reason);
  select * into b from private.eva_collaborator_benefits where id=p_benefit_id and empresa_id=p_empresa and product_id=v_product for update;
  if b.id is null then raise exception 'collaborator_benefit_not_found' using errcode='42501'; end if;
  if b.revoked_at is null then
    v_command:=private.eva_collaborator_benefit_command(p_empresa,v_product,'revoke',b.collaborator_user_id,p_reason,
      jsonb_build_object('benefitId',b.id));
    update private.eva_collaborator_benefits set revoked_at=now(),revoked_by_user_id=auth.uid(),revoke_command_id=v_command where id=b.id;
    update public.eva_clinic_entitlements set status='EXPIRED',valid_until=greatest(valid_from,now()),updated_at=now()
      where empresa_id=b.empresa_id and source_ref='collaborator-benefit:'||b.id::text and status='ACTIVE';
  end if;
  return jsonb_build_object('benefitId',b.id,'status','REVOKED','externalEffects',false);
end; $$;
revoke all on function public.eva_collaborator_benefit_revoke(uuid,uuid,text) from public,anon,service_role;
grant execute on function public.eva_collaborator_benefit_revoke(uuid,uuid,text) to authenticated;

-- PA evidence: an Asaas receipt, a post-paid life, or an active benefit.
create function private.eva_collaborator_benefit_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'collaborator_benefit_definition_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'collaborator_benefit_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_collaborator_benefit_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_collaborator_benefit_patch('private.eva_clinic_received_pa_entitlement_ids(uuid,uuid,uuid)',
 $old$select postpaid.id from private.eva_finance_postpaid_pa_entitlement_ids(p_empresa_id,p_product_id,p_beneficiary_client_id) postpaid(id);$old$,
 $new$select postpaid.id from private.eva_finance_postpaid_pa_entitlement_ids(p_empresa_id,p_product_id,p_beneficiary_client_id) postpaid(id)
  union all
  select benefit.id from private.eva_collaborator_benefit_pa_entitlement_ids(p_empresa_id,p_product_id,p_beneficiary_client_id) benefit(id);$new$);

drop function private.eva_collaborator_benefit_patch(regprocedure,text,text);

notify pgrst, 'reload schema';
commit;
