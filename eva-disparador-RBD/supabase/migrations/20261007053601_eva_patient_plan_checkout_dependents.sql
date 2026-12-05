-- Native patient purchases and bounded household projection into EVA Finance.
-- No migration-created offer approval, payment, provider call or clinical session.
begin;

create or replace function public.eva_patient_self_registration_bind_account(
  p_challenge_id uuid,p_user_id uuid,p_cpf_digits text,
  p_cpf_key_hash text,p_phone_key_hash text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare c private.eva_patient_self_registration_challenges%rowtype; v_cpf text:=regexp_replace(coalesce(p_cpf_digits,''),'[^0-9]','','g'); v_existing_count integer;
begin
  if auth.role() is distinct from 'service_role' or p_user_id is null then
    raise exception 'patient_self_registration_bind_account_denied' using errcode='42501';
  end if;
  select * into c from private.eva_patient_self_registration_challenges where id=p_challenge_id for update;
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  if c.status='COMPLETED' and c.bound_user_id=p_user_id
     and c.phone_key_hash=lower(coalesce(p_phone_key_hash,'')) then
    return jsonb_build_object('outcome','COMPLETED','user_id',p_user_id,'replayed',true);
  end if;
  if c.status<>'VERIFIED' or c.expires_at<=now() or c.full_name is null or c.phone is null
     or c.cpf_key_hash is distinct from lower(coalesce(p_cpf_key_hash,''))
     or c.phone_key_hash<>lower(coalesce(p_phone_key_hash,''))
     or not private.eva_clinic_valid_cpf(v_cpf) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  if not exists(select 1 from auth.users auth_user where auth_user.id=p_user_id
       and auth_user.phone_confirmed_at is not null
       and regexp_replace(coalesce(auth_user.phone,''),'[^0-9]','','g')=c.phone
       and auth_user.raw_app_meta_data->>'eva_patient_self_registration_challenge_id'=c.id::text
       and coalesce(auth_user.banned_until,now()-interval '1 second')<now()) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-self-register:cpf:'||c.cpf_key_hash,0));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-self-register:phone:'||c.phone_key_hash,0));

  select count(*) into v_existing_count from public.eva_identity_profiles identity
   where regexp_replace(coalesce(identity.phone,''),'[^0-9]','','g')=c.phone;
  if v_existing_count>0 or exists(select 1 from public.eva_identity_profiles where cpf_digits=v_cpf) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  if exists(select 1 from auth.users auth_user where auth_user.id<>p_user_id
       and regexp_replace(coalesce(auth_user.phone,''),'[^0-9]','','g')=c.phone) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;

  insert into public.profiles(id,name,email,active)
  values(p_user_id,c.full_name,null,true)
  on conflict(id) do update set
    name=coalesce(nullif(public.profiles.name,''),excluded.name),
    email=coalesce(public.profiles.email,excluded.email),
    active=true,
    updated_at=now();

  insert into public.user_roles(user_id,role)
  values(p_user_id,'client'::public.app_role)
  on conflict(user_id,role) do nothing;

  insert into public.eva_identity_profiles(
    user_id,display_name,email,phone,cpf_digits,login_name,eva_role,status,identity_source
  ) values (
    p_user_id,c.full_name,null,c.phone,v_cpf,null,'client','active','portal_self_registration'
  );

  update private.eva_patient_self_registration_consents
     set user_id=p_user_id,completed_at=now()
   where challenge_id=p_challenge_id and user_id is null;
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;

  update private.eva_patient_self_registration_challenges
     set status='COMPLETED',bound_user_id=p_user_id,completed_at=now(),full_name=null,phone=null,
         cpf_key_hash=null,otp_sha256=null,route_empresa_id=null,route_agent_id=null,device_id=null,
         scrubbed_at=now(),updated_at=now()
   where id=p_challenge_id;
  return jsonb_build_object('outcome','COMPLETED','user_id',p_user_id,'replayed',false);
end;
$$;


create table private.eva_patient_plan_offer_terms (
 offer_id uuid primary key references public.eva_finance_offers(id) on delete restrict,
 empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
 product_id uuid not null references public.eva_products(id) on delete restrict,
 plan_code text not null check(plan_code in ('INDIVIDUAL','DUAL','FAMILY')),
 amount_cents bigint not null,
 total_lives integer not null,
 approval_command_id uuid not null references public.eva_commands(id) on delete restrict,
 approval_version text not null,
 approved_by uuid not null references auth.users(id),
 approved_at timestamptz not null default now(),
 check((plan_code='INDIVIDUAL' and amount_cents=3990 and total_lives=1)
    or (plan_code='DUAL' and amount_cents=5990 and total_lives=2)
    or (plan_code='FAMILY' and amount_cents=9990 and total_lives=4)),
 unique(empresa_id,product_id,plan_code)
);
create table private.eva_patient_plan_slots (
 id uuid primary key default gen_random_uuid(),
 contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
 empresa_id uuid not null references public.crm_empresas(id),
 product_id uuid not null references public.eva_products(id),
 holder_client_id uuid not null references public.crm_leads(id),
 slot_no integer not null check(slot_no between 1 and 3),
 cpf_sha256 text not null check(cpf_sha256 ~ '^[0-9a-f]{64}$'),
 claimed_user_id uuid references auth.users(id),
 beneficiary_client_id uuid references public.crm_leads(id),
 created_at timestamptz not null default now(),
 unique(contract_id,slot_no),unique(contract_id,cpf_sha256),
 check((claimed_user_id is null)=(beneficiary_client_id is null))
);
create index eva_patient_plan_slots_identity_idx on private.eva_patient_plan_slots(cpf_sha256);
alter table private.eva_patient_plan_offer_terms enable row level security;
alter table private.eva_patient_plan_slots enable row level security;
revoke all on private.eva_patient_plan_offer_terms,private.eva_patient_plan_slots from public,anon,authenticated,service_role;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values
 ('patient.plan.prepare','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,false),
 ('patient.plan.checkout.issue','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,true),
 ('patient.plan.checkout.receipt','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,false),
 ('patient.plan.dependent.claim','CLINIC','RELATIONSHIP','CUSTOM','patient.plan.self','HIGH',false,false),
 ('patient.plan.dependent.coverage','CLINIC','ENTITLEMENT','CUSTOM','patient.plan.self','HIGH',false,false)
on conflict(command_type) do nothing;

create function private.eva_patient_plan_offer_approved(p_offer_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(
 select 1 from private.eva_patient_plan_offer_terms t
 join public.eva_finance_offers o on o.id=t.offer_id and o.empresa_id=t.empresa_id
 join public.eva_products pr on pr.id=t.product_id and pr.code='MOBIMEDICAL' and pr.status='active' and pr.sales_enabled
 join public.eva_finance_tenant_legal_identities li on li.empresa_id=t.empresa_id and li.verified_at is not null and li.verified_by is not null
 join public.eva_commands cmd on cmd.id=t.approval_command_id and cmd.empresa_id=t.empresa_id and cmd.product_id=t.product_id
  and cmd.command_type='finance.offer.sale-binding.approve' and cmd.aggregate_id=o.id and cmd.status='EXECUTED'
 where o.id=p_offer_id and o.active and o.billing_interval='monthly' and o.amount_cents=t.amount_cents
 and o.sale_product_id=t.product_id and o.sale_approval->>'version'=t.approval_version
 and o.sale_approval->>'commandId'=t.approval_command_id::text
 and o.sale_approval->>'offerHash'=private.eva_finance_offer_sale_hash(o)
 and (o.sale_approval->>'validFrom')::timestamptz<=now() and (o.sale_approval->>'validUntil')::timestamptz>now()
 and o.sale_approval->>'legalIdentityHash'=encode(extensions.digest(to_jsonb(li)::text,'sha256'),'hex')
 and exists(select 1 from public.eva_event_ledger ev where ev.causation_id=cmd.id
   and ev.empresa_id=t.empresa_id and ev.event_type='finance.offer.sale-binding.approved' and ev.payload=o.sale_approval));
$$;
revoke all on function private.eva_patient_plan_offer_approved(uuid) from public,anon,authenticated,service_role;

create function public.eva_finance_approve_patient_plan_offer(
 p_empresa_id uuid,p_actor_user_id uuid,p_offer_id uuid,p_product_id uuid,p_plan_code text,
 p_source text,p_version text,p_valid_from timestamptz,p_valid_until timestamptz,p_idempotency_key text,p_reason text
) returns jsonb language plpgsql security definer set search_path='' as $$
declare o public.eva_finance_offers; r jsonb; capacity integer; expected bigint;
begin
 if auth.role() is distinct from 'service_role' or not coalesce(private.eva_finance_sale_actor_allowed(p_empresa_id,p_actor_user_id,true),false) then
  raise exception 'patient_plan_approval_denied' using errcode='42501'; end if;
 capacity:=case p_plan_code when 'INDIVIDUAL' then 1 when 'DUAL' then 2 when 'FAMILY' then 4 end;
 expected:=case p_plan_code when 'INDIVIDUAL' then 3990 when 'DUAL' then 5990 when 'FAMILY' then 9990 end;
 select * into o from public.eva_finance_offers where id=p_offer_id and empresa_id=p_empresa_id for update;
 if capacity is null or o.id is null or o.billing_interval is distinct from 'monthly' or o.amount_cents is distinct from expected
 or o.legacy_id is distinct from (case p_plan_code when 'INDIVIDUAL' then 'pa_individual' when 'DUAL' then 'pa_duplo' when 'FAMILY' then 'pa_familiar' end)
 or not exists(select 1 from public.eva_products where id=p_product_id and code='MOBIMEDICAL') then
  raise exception 'patient_plan_offer_terms_invalid' using errcode='22023'; end if;
 if p_plan_code='INDIVIDUAL' and o.sale_approval is not null then
  -- Attach single-life terms to the already approved Individual offer; do not
  -- rewrite its immutable approval or invalidate accepted historical contracts.
  if o.sale_product_id is distinct from p_product_id or o.sale_approval->>'version' is distinct from p_version
   or o.sale_approval->>'offerHash' is distinct from private.eva_finance_offer_sale_hash(o)
   or (o.sale_approval->>'validFrom')::timestamptz>now() or (o.sale_approval->>'validUntil')::timestamptz<=now()
   or not exists(select 1 from public.eva_finance_tenant_legal_identities li where li.empresa_id=p_empresa_id
    and li.verified_at is not null and li.verified_by is not null
    and o.sale_approval->>'legalIdentityHash'=encode(extensions.digest(to_jsonb(li)::text,'sha256'),'hex'))
   or not exists(select 1 from public.eva_commands cmd join public.eva_event_ledger ev on ev.causation_id=cmd.id
    where cmd.id=(o.sale_approval->>'commandId')::uuid and cmd.empresa_id=p_empresa_id and cmd.product_id=p_product_id
    and cmd.aggregate_id=o.id and cmd.command_type='finance.offer.sale-binding.approve' and cmd.status='EXECUTED'
    and ev.empresa_id=p_empresa_id and ev.event_type='finance.offer.sale-binding.approved' and ev.payload=o.sale_approval) then
   raise exception 'patient_plan_offer_terms_invalid' using errcode='22023'; end if;
  r:=jsonb_build_object('commandId',o.sale_approval->>'commandId','approvalVersion',p_version,'replayed',true,'externalEffects',false);
 else
  r:=public.eva_finance_approve_offer_sale_binding(p_empresa_id,p_actor_user_id,p_offer_id,p_product_id,
   p_source,p_version,p_valid_from,p_valid_until,p_idempotency_key,p_reason);
 end if;
 insert into private.eva_patient_plan_offer_terms(offer_id,empresa_id,product_id,plan_code,amount_cents,total_lives,approval_command_id,approval_version,approved_by)
 values(p_offer_id,p_empresa_id,p_product_id,p_plan_code,expected,capacity,(r->>'commandId')::uuid,p_version,p_actor_user_id)
 on conflict(offer_id) do update set approval_command_id=excluded.approval_command_id,
  approval_version=excluded.approval_version,approved_by=excluded.approved_by,approved_at=now()
 where eva_patient_plan_offer_terms.empresa_id=excluded.empresa_id and eva_patient_plan_offer_terms.product_id=excluded.product_id
 and eva_patient_plan_offer_terms.plan_code=excluded.plan_code and eva_patient_plan_offer_terms.amount_cents=excluded.amount_cents
 and eva_patient_plan_offer_terms.total_lives=excluded.total_lives;
 if not found then raise exception 'patient_plan_terms_conflict' using errcode='23505'; end if;
 return r||jsonb_build_object('planCode',p_plan_code,'totalLives',capacity,'dependentSlots',capacity-1);
end; $$;
revoke all on function public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text) from public,anon,authenticated;
grant execute on function public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text) to service_role;

-- Native-self is never a Finance-management or C-Level capability.
create function private.eva_patient_plan_actor(p_user uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select p_user is not null and exists(
 select 1 from public.profiles p join public.eva_identity_profiles ip on ip.user_id=p.id
 join auth.users u on u.id=p.id where p.id=p_user and p.active and ip.eva_role='client' and ip.status='active'
 and coalesce(u.banned_until,now()-interval '1 second')<now()
 and u.phone_confirmed_at is not null and regexp_replace(coalesce(u.phone,''),'[^0-9]','','g')=regexp_replace(coalesce(ip.phone,''),'[^0-9]','','g')
 and exists(select 1 from public.user_roles ur where ur.user_id=p_user and ur.role='client'::public.app_role)
 and not exists(select 1 from public.crm_empresa_members m where m.user_id=p_user and m.role::text<>'client')
 and not exists(select 1 from public.user_roles ur where ur.user_id=p_user and ur.role<>'client'::public.app_role));
$$;
revoke all on function private.eva_patient_plan_actor(uuid) from public,anon,authenticated,service_role;

create function private.eva_patient_plan_scope(p_user uuid,p_materialize boolean default false)
returns jsonb language plpgsql security definer set search_path='' as $$
declare ip public.eva_identity_profiles; cfg public.eva_clinic_product_config; a public.agents; l public.crm_leads;
 client_id uuid; n integer; new_command uuid:=gen_random_uuid();
begin
 if not coalesce(private.eva_patient_plan_actor(p_user),false) then raise exception 'patient_plan_access_denied' using errcode='42501'; end if;
 select * into ip from public.eva_identity_profiles where user_id=p_user;
 select count(*) into n from public.eva_client_auth_links al join public.eva_clinic_product_config c on c.empresa_id=al.empresa_id
 join public.crm_empresas co on co.id=c.empresa_id and co.active
 join public.eva_products pr on pr.id=c.product_id and pr.code='MOBIMEDICAL' and pr.status='active'
 where al.user_id=p_user and al.status='ACTIVE' and c.provider_key='MOBIMEDICAL';
 if n>1 then raise exception 'patient_plan_scope_ambiguous' using errcode='42501'; end if;
 if n=1 then
  select c.* into cfg from public.eva_clinic_product_config c join public.eva_client_auth_links al on al.empresa_id=c.empresa_id
  join public.crm_empresas co on co.id=c.empresa_id and co.active
  join public.eva_products pr on pr.id=c.product_id and pr.code='MOBIMEDICAL' and pr.status='active'
  where al.user_id=p_user and al.status='ACTIVE' and c.provider_key='MOBIMEDICAL';
  select al.client_id into client_id from public.eva_client_auth_links al where al.user_id=p_user and al.empresa_id=cfg.empresa_id and al.status='ACTIVE';
 else
  select count(*) into n from public.eva_clinic_product_config c join public.crm_empresas co on co.id=c.empresa_id and co.active
   join public.eva_products pr on pr.id=c.product_id and pr.code='MOBIMEDICAL' and pr.status='active' where c.provider_key='MOBIMEDICAL';
  if n<>1 then raise exception 'patient_plan_scope_unavailable' using errcode='42501'; end if;
  select c.* into cfg from public.eva_clinic_product_config c join public.crm_empresas co on co.id=c.empresa_id and co.active
   join public.eva_products pr on pr.id=c.product_id and pr.code='MOBIMEDICAL' and pr.status='active' where c.provider_key='MOBIMEDICAL';
 end if;
 if p_materialize and client_id is null then
  if not private.eva_clinic_valid_cpf(ip.cpf_digits) then raise exception 'patient_plan_identity_required' using errcode='42501'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-client:'||p_user::text,0));
  select al.client_id into client_id from public.eva_client_auth_links al where al.user_id=p_user and al.empresa_id=cfg.empresa_id and al.status='ACTIVE';
  if client_id is null then
   select * into a from public.agents where id=cfg.default_agent_id and empresa_id=cfg.empresa_id and crm_enabled;
   if a.id is null or a.crm_pipeline_id is null or a.crm_default_stage_id is null
    or not exists(select 1 from public.pipeline_stages s join public.pipelines p on p.id=s.pipeline_id
     where s.id=a.crm_default_stage_id and s.pipeline_id=a.crm_pipeline_id and p.empresa_id=cfg.empresa_id) then
    raise exception 'patient_plan_crm_route_required' using errcode='42501'; end if;
   -- Do not reuse an unbound record selected by phone alone. That would silently
   -- take over a pre-existing customer whose identity has not been reconciled.
   if exists(select 1 from public.crm_leads where empresa_id=cfg.empresa_id
     and regexp_replace(coalesce(contact_number,''),'[^0-9]','','g')=regexp_replace(ip.phone,'[^0-9]','','g')) then
    raise exception 'patient_plan_client_reconciliation_required' using errcode='42501'; end if;
   insert into public.crm_leads(empresa_id,pipeline_id,stage_id,contact_name,contact_number,primary_email,routed_product_id)
    values(cfg.empresa_id,a.crm_pipeline_id,a.crm_default_stage_id,ip.display_name,ip.phone,ip.email,cfg.product_id) returning * into l;
   client_id:=l.id;
   insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by) values(cfg.empresa_id,client_id,p_user,'ACTIVE',p_user);
   insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
    values(new_command,cfg.empresa_id,cfg.product_id,'patient.plan.dependent.claim','client',client_id,'patient-self-client:'||p_user,
     jsonb_build_object('userId',p_user,'clientId',client_id),'EXECUTED','patient.plan.self','HIGH',false,'CLINIC_OPERATION',p_user);
   insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
    values(cfg.empresa_id,cfg.product_id,'client',client_id,'patient.plan.client.linked','CLINIC_OPERATION',jsonb_build_object('clientId',client_id),new_command,p_user);
  end if;
 end if;
 return jsonb_build_object('empresaId',cfg.empresa_id,'productId',cfg.product_id,'clientId',client_id,'identityRequired',not coalesce(private.eva_clinic_valid_cpf(ip.cpf_digits),false));
end; $$;
revoke all on function private.eva_patient_plan_scope(uuid,boolean) from public,anon,authenticated,service_role;

create function public.eva_patient_plan_identity_confirm(p_cpf text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ip public.eva_identity_profiles; scope jsonb;
begin
 if not coalesce(private.eva_patient_plan_actor(uid),false) or not coalesce(private.eva_patient_auth_session_allowed(),false)
 or not private.eva_clinic_valid_cpf(p_cpf) then raise exception 'patient_plan_identity_denied' using errcode='42501'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-identity:'||p_cpf,0));
 select * into ip from public.eva_identity_profiles where user_id=uid for update;
 if ip.cpf_digits is not null and ip.cpf_digits is distinct from p_cpf then raise exception 'patient_plan_identity_denied' using errcode='42501'; end if;
 if ip.cpf_digits is null and (ip.identity_source is distinct from 'portal_self_registration'
  or not exists(select 1 from private.eva_patient_self_registration_consents where user_id=uid and completed_at is not null)
  or exists(select 1 from public.eva_identity_profiles where cpf_digits=p_cpf and user_id<>uid)) then
  raise exception 'patient_plan_identity_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(uid,false);
 update public.eva_identity_profiles set cpf_digits=p_cpf,updated_at=now() where user_id=uid and cpf_digits is null;
 if found then perform private.eva_patient_auth_record(uid,(scope->>'empresaId')::uuid,'plan_identity_confirmed',uid,1); end if;
 return jsonb_build_object('confirmed',true,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_identity_confirm(text) from public,anon,service_role;
grant execute on function public.eva_patient_plan_identity_confirm(text) to authenticated;

create function public.eva_patient_plan_self_context()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid(); scope jsonb;
begin
 if not coalesce(private.eva_patient_auth_session_allowed(),false) then raise exception 'patient_plan_access_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(uid,false);
 return scope||jsonb_build_object('plans',coalesce((
  select jsonb_agg(jsonb_build_object('planCode',t.plan_code,'amountCents',t.amount_cents,'totalLives',t.total_lives,
   'dependentSlots',t.total_lives-1,'approvalVersion',t.approval_version,'available',private.eva_patient_plan_offer_approved(t.offer_id)) order by t.total_lives)
  from private.eva_patient_plan_offer_terms t where t.empresa_id=(scope->>'empresaId')::uuid and t.product_id=(scope->>'productId')::uuid),'[]'::jsonb),
 'contracts',coalesce((select jsonb_agg(jsonb_build_object('contractId',c.id,'planCode',c.commercial_snapshot#>>'{patientPlan,planCode}',
  'dependentSlots',(c.commercial_snapshot#>>'{patientPlan,totalLives}')::integer-1,'status',c.status))
  from public.eva_finance_contracts c where c.empresa_id=(scope->>'empresaId')::uuid and c.source_lead_id=(scope->>'clientId')::uuid
  and c.commercial_snapshot ? 'patientPlan' and c.status in ('draft','active') and c.cancelled_at is null),'[]'::jsonb),
 'dependent',exists(select 1 from public.eva_client_relationships r where r.empresa_id=(scope->>'empresaId')::uuid
  and r.product_id=(scope->>'productId')::uuid and r.beneficiary_client_id=(scope->>'clientId')::uuid
  and r.relationship_type='DEPENDENT' and r.status='ACTIVE' and r.valid_from<=now() and (r.valid_until is null or r.valid_until>now())),
 'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_self_context() from public,anon,service_role;
grant execute on function public.eva_patient_plan_self_context() to authenticated;

-- Reloads resume only the caller's immutable contract. The browser supplies
-- no dependent inventory, amount, tenant, provider receipt or payer identity.
create function public.eva_patient_plan_resume(p_contract_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid(); scope jsonb; c public.eva_finance_contracts; n public.eva_finance_installments;
 i private.eva_finance_accepted_sale_checkout_intents;
begin
 if not coalesce(private.eva_patient_auth_session_allowed(),false) then raise exception 'patient_plan_access_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(uid,false);
 select contract.* into c from public.eva_finance_contracts contract
 where contract.id=p_contract_id and contract.empresa_id=(scope->>'empresaId')::uuid
 and contract.source_lead_id=(scope->>'clientId')::uuid and contract.cancelled_at is null
 and contract.status in ('draft','active') and contract.commercial_snapshot ? 'patientPlan';
 if c.id is null or not exists(select 1 from public.eva_commands cmd
  where cmd.id=(c.commercial_snapshot->>'preparationCommandId')::uuid and cmd.empresa_id=c.empresa_id
  and cmd.aggregate_id=c.id and cmd.command_type='patient.plan.prepare' and cmd.status='EXECUTED' and cmd.actor_user_id=uid) then
  raise exception 'patient_plan_resume_denied' using errcode='42501'; end if;
 select installment.* into n from public.eva_finance_installments installment where installment.contract_id=c.id
 and installment.empresa_id=c.empresa_id order by installment.installment_number limit 1;
 if n.id is null or n.status is distinct from 'pending' then raise exception 'patient_plan_resume_denied' using errcode='42501'; end if;
 select intent.* into i from private.eva_finance_accepted_sale_checkout_intents intent where intent.installment_id=n.id and intent.actor_user_id=uid;
 return jsonb_build_object('contractId',c.id,'installmentId',n.id,'empresaId',c.empresa_id,
  'productId',(scope->>'productId')::uuid,'productCode','MOBIMEDICAL','benefitActivated',false,
  'checkoutStatus',case when i.status='DISPATCHING' then 'IN_PROGRESS' else i.status end,
  'paymentUrl',case when i.status='CREATED' then i.checkout_url end,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_resume(uuid) from public,anon,service_role;
grant execute on function public.eva_patient_plan_resume(uuid) to authenticated;

create function public.eva_patient_plan_prepare(p_input jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); scope jsonb; ip public.eva_identity_profiles; t private.eva_patient_plan_offer_terms;
 o public.eva_finance_offers; legal public.eva_finance_tenant_legal_identities; customer public.eva_finance_customers;
 prior public.eva_commands; contract public.eva_finance_contracts; installment public.eva_finance_installments;
 key text; request jsonb; cpf text; fingerprints text[]:='{}'; count_cpfs integer:=0;
 cmd_id uuid:=gen_random_uuid(); contract_id uuid:=gen_random_uuid(); installment_id uuid:=gen_random_uuid(); snapshot jsonb; result jsonb;
begin
 if not coalesce(private.eva_patient_auth_session_allowed(),false) then raise exception 'patient_plan_access_denied' using errcode='42501'; end if;
 if jsonb_typeof(p_input) is distinct from 'object' or p_input-array['plan_code','dependent_cpfs','idempotency_key']<>'{}'::jsonb
 or coalesce(p_input->>'plan_code','') not in ('INDIVIDUAL','DUAL','FAMILY') or jsonb_typeof(p_input->'dependent_cpfs') is distinct from 'array'
 or jsonb_array_length(p_input->'dependent_cpfs')>3 or coalesce(p_input->>'idempotency_key','') !~ '^[0-9a-f-]{36}$' then
  raise exception 'patient_plan_invalid_selection' using errcode='22023'; end if;
 scope:=private.eva_patient_plan_scope(uid,true);
 select * into ip from public.eva_identity_profiles where user_id=uid;
 if not private.eva_clinic_valid_cpf(ip.cpf_digits) then raise exception 'patient_plan_identity_required' using errcode='42501'; end if;
 select * into t from private.eva_patient_plan_offer_terms where empresa_id=(scope->>'empresaId')::uuid and product_id=(scope->>'productId')::uuid and plan_code=p_input->>'plan_code' for share;
 if t.offer_id is null or not private.eva_patient_plan_offer_approved(t.offer_id) then raise exception 'patient_plan_offer_unavailable' using errcode='42501'; end if;
 if jsonb_array_length(p_input->'dependent_cpfs')>t.total_lives-1 then raise exception 'patient_plan_capacity_exceeded' using errcode='22023'; end if;
 if exists(select 1 from jsonb_array_elements(p_input->'dependent_cpfs') value where jsonb_typeof(value) is distinct from 'string') then
  raise exception 'patient_plan_invalid_selection' using errcode='22023'; end if;
 for cpf in select jsonb_array_elements_text(p_input->'dependent_cpfs') loop
  if not private.eva_clinic_valid_cpf(cpf) or cpf=ip.cpf_digits then raise exception 'patient_plan_invalid_selection' using errcode='22023'; end if;
  fingerprints:=array_append(fingerprints,encode(extensions.digest(cpf,'sha256'),'hex')); count_cpfs:=count_cpfs+1;
 end loop;
 if (select count(distinct v) from unnest(fingerprints) v)<>count_cpfs then raise exception 'patient_plan_invalid_selection' using errcode='22023'; end if;
 key:='patient-plan:'||uid||':'||(p_input->>'idempotency_key');
 request:=jsonb_build_object('actorId',uid,'planCode',t.plan_code,'selectionFingerprint',encode(extensions.digest(to_jsonb(fingerprints)::text,'sha256'),'hex'));
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-purchase:'||uid::text,0));
 select * into prior from public.eva_commands where empresa_id=t.empresa_id and command_type='patient.plan.prepare' and idempotency_key=key;
 if found then
  if prior.payload is distinct from request then raise exception 'patient_plan_idempotency_conflict' using errcode='23505'; end if;
  return prior.result||jsonb_build_object('replayed',true); end if;
 -- A reload/new key may not create a duplicate payable contract or a second
 -- family policy. Changes to an existing plan are an explicit Finance workflow.
 select * into contract from public.eva_finance_contracts c where c.empresa_id=t.empresa_id and c.source_lead_id=(scope->>'clientId')::uuid
  and c.commercial_snapshot ? 'patientPlan' and c.status in ('draft','active','suspended') and c.cancelled_at is null order by c.created_at desc limit 1 for update;
 if found then
  if contract.commercial_snapshot#>>'{patientPlan,planCode}' is distinct from t.plan_code
    or contract.commercial_snapshot#>'{patientPlan,dependentFingerprints}' is distinct from to_jsonb(fingerprints) then
   raise exception 'patient_plan_existing_contract_review_required' using errcode='23505'; end if;
  select n.* into installment from public.eva_finance_installments n where n.contract_id=contract.id and n.empresa_id=t.empresa_id order by n.installment_number limit 1;
  return jsonb_build_object('contractId',contract.id,'installmentId',installment.id,'empresaId',t.empresa_id,'productId',t.product_id,
   'productCode','MOBIMEDICAL','status','DRAFT_PREPARED','benefitActivated',false,'externalEffects',false,'replayed',true);
 end if;
 if exists(select 1 from public.eva_client_relationships r where r.empresa_id=t.empresa_id and r.product_id=t.product_id
   and r.beneficiary_client_id=(scope->>'clientId')::uuid and r.relationship_type='DEPENDENT' and r.status='ACTIVE')
 or exists(select 1 from private.eva_clinic_received_pa_entitlement_ids(t.empresa_id,t.product_id,(scope->>'clientId')::uuid))
 or exists(select 1 from public.eva_finance_contracts c join public.eva_finance_offers existing_offer on existing_offer.id=c.offer_id
   where c.empresa_id=t.empresa_id and c.source_lead_id=(scope->>'clientId')::uuid and c.status in ('draft','active','suspended')
   and c.cancelled_at is null and existing_offer.sale_product_id=t.product_id) then
  raise exception 'patient_plan_existing_coverage' using errcode='42501'; end if;
 select * into o from public.eva_finance_offers where id=t.offer_id for share;
 select * into legal from public.eva_finance_tenant_legal_identities where empresa_id=t.empresa_id;
 select * into customer from public.eva_finance_customers where empresa_id=t.empresa_id and document=ip.cpf_digits for update;
 if found and (customer.source_lead_id is distinct from (scope->>'clientId')::uuid or customer.status is distinct from 'active') then
  raise exception 'patient_plan_customer_conflict' using errcode='42501'; end if;
 if customer.id is null then
  insert into public.eva_finance_customers(empresa_id,person_kind,legal_name,document,email,phone,source_lead_id,legacy_source,legacy_id)
   values(t.empresa_id,'person',ip.display_name,ip.cpf_digits,ip.email,ip.phone,(scope->>'clientId')::uuid,'eva_patient_plan',uid::text) returning * into customer;
 end if;
 snapshot:=jsonb_build_object('preparationCommandId',cmd_id,'offer',to_jsonb(o),'legalIdentity',to_jsonb(legal),'customerId',customer.id,
  'leadId',(scope->>'clientId')::uuid,'quantity',1,'patientPlan',jsonb_build_object('planCode',t.plan_code,'totalLives',t.total_lives,
    'approvalVersion',t.approval_version,'dependentFingerprints',to_jsonb(fingerprints),'consent','native-patient-portal-plan-v1'));
 insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,source_lead_id,contract_number,status,gross_amount_cents,billing_interval,payment_terms,legacy_source,legacy_id,commercial_snapshot)
 values(contract_id,t.empresa_id,customer.id,o.id,(scope->>'clientId')::uuid,'EVA-PATIENT-'||contract_id,'draft',o.amount_cents,'monthly','recurring','eva_patient_plan',cmd_id::text,snapshot);
 insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
 values(installment_id,t.empresa_id,contract_id,1,current_date,o.amount_cents,'pending','eva_patient_plan',cmd_id::text||':1');
 for count_cpfs in 1..cardinality(fingerprints) loop
  insert into private.eva_patient_plan_slots(contract_id,empresa_id,product_id,holder_client_id,slot_no,cpf_sha256)
   values(contract_id,t.empresa_id,t.product_id,(scope->>'clientId')::uuid,count_cpfs,fingerprints[count_cpfs]);
 end loop;
 result:=jsonb_build_object('contractId',contract_id,'installmentId',installment_id,'empresaId',t.empresa_id,'productId',t.product_id,'productCode','MOBIMEDICAL',
  'status','DRAFT_PREPARED','benefitActivated',false,'externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,result,actor_user_id)
 values(cmd_id,t.empresa_id,t.product_id,'patient.plan.prepare','finance.contract',contract_id,key,request,'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',result,uid);
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(t.empresa_id,t.product_id,'finance.contract',contract_id,'patient.plan.prepared','FINANCE_CONTROL',result,cmd_id,uid);
 return result;
end; $$;
revoke all on function public.eva_patient_plan_prepare(jsonb) from public,anon,service_role;
grant execute on function public.eva_patient_plan_prepare(jsonb) to authenticated;

-- Each beneficiary owns an entitlement projected from the holder's canonical
-- RECEIVED receipt. No separate charge, finance customer or payer substitution.
create unique index eva_patient_plan_projection_unique on public.eva_clinic_entitlements(empresa_id,source_ref)
 where source_ref like 'patient-plan:%';
create function private.eva_patient_plan_project_contract(p_contract_id uuid)
returns integer language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; parent public.eva_clinic_entitlements; receipt private.eva_clinic_received_entitlements;
 slot private.eva_patient_plan_slots; child_id uuid; cmd uuid; capacity integer; projected integer:=0; ref text;
begin
 select * into c from public.eva_finance_contracts where id=p_contract_id for share;
 if c.id is null or c.status not in ('active','completed') or c.cancelled_at is not null
 or not(c.commercial_snapshot ? 'patientPlan') then return 0; end if;
 capacity:=(c.commercial_snapshot#>>'{patientPlan,totalLives}')::integer;
 if capacity not in (1,2,4) or c.billing_interval is distinct from 'monthly'
 or not exists(select 1 from public.eva_commands command where command.id=(c.commercial_snapshot->>'preparationCommandId')::uuid
  and command.empresa_id=c.empresa_id and command.aggregate_id=c.id and command.command_type='patient.plan.prepare' and command.status='EXECUTED') then return 0; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-project:'||c.id,0));
 for parent in select e.* from public.eva_clinic_entitlements e
  join private.eva_clinic_received_entitlements ce on ce.entitlement_id=e.id
  join public.eva_finance_payments p on p.id=ce.payment_id
  join public.eva_finance_installments n on n.id=p.installment_id and n.empresa_id=c.empresa_id and n.contract_id=c.id
  where e.id in(select private.eva_clinic_received_pa_entitlement_ids(c.empresa_id,(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid,c.source_lead_id))
  and e.remaining_uses is null and e.valid_until is not null
 loop
  select * into receipt from private.eva_clinic_received_entitlements where entitlement_id=parent.id;
  for slot in select s.* from private.eva_patient_plan_slots s
   join public.eva_client_auth_links al on al.empresa_id=s.empresa_id and al.user_id=s.claimed_user_id and al.client_id=s.beneficiary_client_id and al.status='ACTIVE'
   join public.eva_identity_profiles ip on ip.user_id=al.user_id and ip.status='active' and ip.eva_role='client'
    and encode(extensions.digest(ip.cpf_digits,'sha256'),'hex')=s.cpf_sha256
   where s.contract_id=c.id and s.empresa_id=c.empresa_id and s.holder_client_id=c.source_lead_id and s.product_id=parent.product_id
    and s.slot_no<capacity and s.beneficiary_client_id<>s.holder_client_id
    and exists(select 1 from public.eva_client_relationships r where r.empresa_id=s.empresa_id and r.product_id=s.product_id
     and r.responsible_client_id=s.holder_client_id and r.beneficiary_client_id=s.beneficiary_client_id
     and r.relationship_type='DEPENDENT' and r.status='ACTIVE' and r.metadata->>'patientPlanContractId'=c.id::text
     and r.valid_from<=now() and (r.valid_until is null or r.valid_until>now()))
  loop
   ref:='patient-plan:'||parent.id||':'||slot.id; child_id:=null;
   insert into public.eva_clinic_entitlements(empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_from,valid_until,source_ref,metadata)
    values(parent.empresa_id,parent.product_id,slot.beneficiary_client_id,'PA','ACTIVE',null,parent.valid_from,parent.valid_until,ref,
     jsonb_build_object('patientPlanContractId',c.id,'parentEntitlementId',parent.id))
    on conflict(empresa_id,source_ref) where source_ref like 'patient-plan:%' do nothing returning id into child_id;
   if child_id is not null then
    insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id) values(child_id,receipt.payment_id,receipt.inbox_id);
    cmd:=gen_random_uuid();
    insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
     values(cmd,c.empresa_id,parent.product_id,'patient.plan.dependent.coverage','clinic.entitlement',child_id,ref,
      jsonb_build_object('contractId',c.id,'beneficiaryClientId',slot.beneficiary_client_id,'paymentId',receipt.payment_id),
      'EXECUTED','patient.plan.self','HIGH',false,'SYSTEM_RECONCILIATION',slot.claimed_user_id);
    insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
     values(c.empresa_id,parent.product_id,'clinic.entitlement',child_id,'patient.plan.dependent.covered','SYSTEM_RECONCILIATION',
      jsonb_build_object('contractId',c.id,'paymentId',receipt.payment_id),cmd,slot.claimed_user_id);
    projected:=projected+1;
   end if;
  end loop;
 end loop;
 return projected;
end; $$;
revoke all on function private.eva_patient_plan_project_contract(uuid) from public,anon,authenticated,service_role;

create function private.eva_patient_plan_received_projection()
returns trigger language plpgsql security definer set search_path='' as $$
declare contract_id uuid;
begin
 select n.contract_id into contract_id from public.eva_finance_payments p
 join public.eva_finance_installments n on n.id=p.installment_id and n.empresa_id=p.empresa_id
 join public.eva_finance_contracts c on c.id=n.contract_id and c.empresa_id=n.empresa_id
 join public.eva_clinic_entitlements ent on ent.id=new.entitlement_id and ent.empresa_id=c.empresa_id and ent.client_id=c.source_lead_id
 where p.id=new.payment_id and c.commercial_snapshot ? 'patientPlan';
 if contract_id is not null then perform private.eva_patient_plan_project_contract(contract_id); end if;
 return new;
end; $$;
revoke all on function private.eva_patient_plan_received_projection() from public,anon,authenticated,service_role;
create trigger eva_patient_plan_received_projection after insert on private.eva_clinic_received_entitlements
 for each row execute function private.eva_patient_plan_received_projection();

create function public.eva_patient_plan_claim_dependent()
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ip public.eva_identity_profiles; s private.eva_patient_plan_slots; scope jsonb;
 matches integer; contract public.eva_finance_contracts; command_id uuid:=gen_random_uuid(); relation_id uuid; projected integer;
begin
 if not coalesce(private.eva_patient_plan_actor(uid),false) or not coalesce(private.eva_patient_auth_session_allowed(),false) then
  raise exception 'patient_plan_access_denied' using errcode='42501'; end if;
 select * into ip from public.eva_identity_profiles where user_id=uid;
 if not coalesce(private.eva_clinic_valid_cpf(ip.cpf_digits),false) then return jsonb_build_object('claimed',false,'identityRequired',true,'externalEffects',false); end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-dependent:'||ip.cpf_digits,0));
 select count(*) into matches from private.eva_patient_plan_slots slot join public.eva_finance_contracts c on c.id=slot.contract_id and c.empresa_id=slot.empresa_id
 where slot.cpf_sha256=encode(extensions.digest(ip.cpf_digits,'sha256'),'hex')
 and (slot.claimed_user_id is null or slot.claimed_user_id=uid) and c.status in ('draft','active','completed') and c.cancelled_at is null;
 if matches<>1 then return jsonb_build_object('claimed',false,'externalEffects',false); end if;
 select slot.* into s from private.eva_patient_plan_slots slot join public.eva_finance_contracts c on c.id=slot.contract_id and c.empresa_id=slot.empresa_id
 where slot.cpf_sha256=encode(extensions.digest(ip.cpf_digits,'sha256'),'hex')
 and (slot.claimed_user_id is null or slot.claimed_user_id=uid) and c.status in ('draft','active','completed') and c.cancelled_at is null for update of slot;
 scope:=private.eva_patient_plan_scope(uid,true);
 select * into contract from public.eva_finance_contracts where id=s.contract_id for share;
 if s.empresa_id is distinct from (scope->>'empresaId')::uuid or s.product_id is distinct from (scope->>'productId')::uuid
 or s.holder_client_id is distinct from contract.source_lead_id or s.holder_client_id=(scope->>'clientId')::uuid
 or s.slot_no>=(contract.commercial_snapshot#>>'{patientPlan,totalLives}')::integer then
  raise exception 'patient_plan_dependent_scope_denied' using errcode='42501'; end if;
 if s.claimed_user_id is null then
  if exists(select 1 from public.eva_client_relationships r where r.empresa_id=s.empresa_id and r.product_id=s.product_id
   and r.beneficiary_client_id=(scope->>'clientId')::uuid and r.relationship_type='DEPENDENT' and r.status='ACTIVE') then
   raise exception 'patient_plan_dependent_conflict' using errcode='42501'; end if;
  insert into public.eva_client_relationships(empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type,status,metadata,created_by)
   values(s.empresa_id,s.product_id,s.holder_client_id,(scope->>'clientId')::uuid,'DEPENDENT','ACTIVE',jsonb_build_object('patientPlanContractId',s.contract_id),uid) returning id into relation_id;
  update private.eva_patient_plan_slots set claimed_user_id=uid,beneficiary_client_id=(scope->>'clientId')::uuid where id=s.id;
  insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
   values(command_id,s.empresa_id,s.product_id,'patient.plan.dependent.claim','client.relationship',relation_id,'patient-plan-slot:'||s.id,
    jsonb_build_object('contractId',s.contract_id,'slotId',s.id,'beneficiaryClientId',(scope->>'clientId')::uuid),
    'EXECUTED','patient.plan.self','HIGH',false,'CLINIC_OPERATION',uid);
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
   values(s.empresa_id,s.product_id,'client.relationship',relation_id,'patient.plan.dependent.claimed','CLINIC_OPERATION',jsonb_build_object('contractId',s.contract_id),command_id,uid);
 elsif s.claimed_user_id is distinct from uid or s.beneficiary_client_id is distinct from (scope->>'clientId')::uuid then
  raise exception 'patient_plan_dependent_scope_denied' using errcode='42501'; end if;
 projected:=private.eva_patient_plan_project_contract(s.contract_id);
 return jsonb_build_object('claimed',true,'coverageProjected',projected>0,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_claim_dependent() from public,anon,service_role;
grant execute on function public.eva_patient_plan_claim_dependent() to authenticated;

-- Durable native-self checkout saga reuses the canonical Asaas intent and
-- correlation tables, not the staff management capability.
create function public.eva_patient_plan_checkout_command(p_actor_user_id uuid,p_action text,p_input jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; n public.eva_finance_installments; customer public.eva_finance_customers;
 i private.eva_finance_accepted_sale_checkout_intents; o public.eva_finance_offers; cfg public.eva_finance_settings;
 cmd public.eva_commands; issue_id uuid:=gen_random_uuid(); correlation_id uuid:=gen_random_uuid();
 hash text; ref text; result jsonb;
begin
 if auth.role() is distinct from 'service_role' or not coalesce(private.eva_patient_plan_actor(p_actor_user_id),false)
 or p_action not in ('claim','finish','unknown','failed','context') or jsonb_typeof(p_input) is distinct from 'object' then
  raise exception 'patient_plan_checkout_denied' using errcode='42501'; end if;
 if p_action='claim' then
  select * into c from public.eva_finance_contracts where id=(p_input->>'contractId')::uuid for update;
 else
  select * into i from private.eva_finance_accepted_sale_checkout_intents where id=(p_input->>'intentId')::uuid for update;
  select * into c from public.eva_finance_contracts where id=i.contract_id for update;
 end if;
 if c.id is null or c.cancelled_at is not null or not(c.commercial_snapshot ? 'patientPlan')
 or not exists(select 1 from public.eva_client_auth_links al where al.empresa_id=c.empresa_id and al.client_id=c.source_lead_id and al.user_id=p_actor_user_id and al.status='ACTIVE') then
  raise exception 'patient_plan_checkout_denied' using errcode='42501'; end if;
 select * into cmd from public.eva_commands where id=(c.commercial_snapshot->>'preparationCommandId')::uuid
  and empresa_id=c.empresa_id and aggregate_id=c.id and command_type='patient.plan.prepare' and status='EXECUTED' and actor_user_id=p_actor_user_id;
 if cmd.id is null then raise exception 'patient_plan_checkout_denied' using errcode='42501'; end if;
 if p_action='claim' then
  select * into n from public.eva_finance_installments where id=(p_input->>'installmentId')::uuid and contract_id=c.id and empresa_id=c.empresa_id for update;
 else
  select * into n from public.eva_finance_installments where id=i.installment_id and contract_id=c.id and empresa_id=c.empresa_id for update;
 end if;
 select * into customer from public.eva_finance_customers where id=c.customer_id and empresa_id=c.empresa_id for share;
 if n.id is null or customer.id is null or customer.source_lead_id is distinct from c.source_lead_id
 or customer.document is distinct from (select cpf_digits from public.eva_identity_profiles where user_id=p_actor_user_id)
 or c.currency is distinct from 'BRL' or n.amount_cents is distinct from c.gross_amount_cents
 or n.amount_cents is distinct from (c.commercial_snapshot#>>'{offer,amount_cents}')::bigint then
  raise exception 'patient_plan_checkout_context_invalid' using errcode='42501'; end if;
 if p_action='claim' then
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-checkout:'||c.id,0));
  select * into i from private.eva_finance_accepted_sale_checkout_intents where installment_id=n.id for update;
  if i.id is not null and i.actor_user_id is distinct from p_actor_user_id then raise exception 'patient_plan_checkout_denied' using errcode='42501'; end if;
  if i.status='DISPATCHING' and i.updated_at<=now()-interval '2 minutes' then
   update private.eva_finance_accepted_sale_checkout_intents set status='UNKNOWN',error_code='provider_outcome_unknown',updated_at=now() where id=i.id returning * into i; end if;
  if i.id is not null and i.status<>'FAILED' then
   return jsonb_build_object('intentId',i.id,'empresaId',i.empresa_id,'productCode','MOBIMEDICAL',
    'status',case when i.status='DISPATCHING' then 'IN_PROGRESS' else i.status end,'paymentUrl',i.checkout_url,'benefitActivated',false); end if;
  select * into o from public.eva_finance_offers where id=c.offer_id and empresa_id=c.empresa_id for share;
  select * into cfg from public.eva_finance_settings where empresa_id=c.empresa_id for share;
  if c.status is distinct from 'draft' or n.status is distinct from 'pending' or n.external_charge_id is not null
   or c.commercial_snapshot->'offer' is distinct from to_jsonb(o) or not private.eva_patient_plan_offer_approved(o.id)
   or cfg.gateway_provider is distinct from 'asaas' or cfg.gateway_mode is distinct from 'live'
   or not exists(select 1 from public.eva_products where id=o.sale_product_id and status='active' and billing_enabled) then
   raise exception 'patient_plan_checkout_gate_off' using errcode='42501'; end if;
  hash:=encode(extensions.digest(jsonb_build_object('contractId',c.id,'installmentId',n.id,'amountCents',n.amount_cents,'customer',to_jsonb(customer))::text,'sha256'),'hex');
  ref:='eva_sale:'||c.id||':'||n.id;
  if i.id is null then
   insert into private.eva_finance_accepted_sale_checkout_intents(empresa_id,contract_id,installment_id,product_id,actor_user_id,preparation_command_id,idempotency_key,request_hash,external_reference,status)
    values(c.empresa_id,c.id,n.id,o.sale_product_id,p_actor_user_id,cmd.id,'patient-plan-checkout:'||c.id,hash,ref,'DISPATCHING') returning * into i;
   insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
    values(issue_id,c.empresa_id,i.product_id,'patient.plan.checkout.issue','finance.contract',c.id,'patient-plan-issue:'||i.id,
     jsonb_build_object('intentId',i.id,'externalReference',ref),'EXECUTED','patient.plan.self','HIGH',true,'FINANCE_CONTROL',p_actor_user_id);
   update private.eva_finance_accepted_sale_checkout_intents set issue_command_id=issue_id where id=i.id;
   insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
    values(c.empresa_id,i.product_id,'finance.contract',c.id,'patient.plan.checkout.claimed','FINANCE_CONTROL',jsonb_build_object('intentId',i.id),issue_id,p_actor_user_id);
  else
   if i.error_code is distinct from 'pre_dispatch_failed' or i.request_hash is distinct from hash or i.external_reference is distinct from ref then
    raise exception 'patient_plan_checkout_retry_denied' using errcode='42501'; end if;
   update private.eva_finance_accepted_sale_checkout_intents set status='DISPATCHING',error_code=null,updated_at=now() where id=i.id;
  end if;
  return jsonb_build_object('intentId',i.id,'empresaId',c.empresa_id,'productCode','MOBIMEDICAL','status','CLAIMED','benefitActivated',false);
 end if;
 if i.id is null or i.actor_user_id is distinct from p_actor_user_id then raise exception 'patient_plan_checkout_denied' using errcode='42501'; end if;
 if p_action='unknown' or p_action='failed' then
  update private.eva_finance_accepted_sale_checkout_intents set status=case when p_action='unknown' then 'UNKNOWN' else 'FAILED' end,
   error_code=case when p_action='unknown' then 'provider_outcome_unknown' else 'pre_dispatch_failed' end,updated_at=now()
   where id=i.id and status='DISPATCHING';
  return jsonb_build_object('recorded',true);
 end if;
 if p_action='context' then
  return jsonb_build_object('intentId',i.id,'empresaId',c.empresa_id,'productCode','MOBIMEDICAL','externalReference',i.external_reference,'amountCents',n.amount_cents,
   'dueDate',n.due_date,'currency',c.currency,'customer',jsonb_build_object('legalName',customer.legal_name,'document',customer.document,
    'phone',coalesce(nullif(customer.phone,''),(select phone from public.eva_identity_profiles where user_id=p_actor_user_id))));
 end if;
 -- Finish is callable only by the service adapter after a validated PIX
 -- provider receipt. It creates correlation, NOT received payment or benefit.
 if coalesce(p_input->>'accountRef','') !~ '^[^[:space:][:cntrl:]]{1,255}$'
 or coalesce(p_input->>'providerCustomerId','') !~ '^[^[:space:][:cntrl:]]{1,255}$'
 or coalesce(p_input->>'providerPaymentId','') !~ '^[^[:space:][:cntrl:]]{1,255}$'
 or coalesce(p_input->>'paymentUrl','') !~ '^https://(www\.)?asaas\.com/[^[:space:][:cntrl:]#]*$'
 or p_input->>'currency' is distinct from 'BRL' or (p_input->>'amountCents')::bigint is distinct from n.amount_cents
 or p_input->>'externalReference' is distinct from i.external_reference then
  raise exception 'patient_plan_checkout_receipt_invalid' using errcode='22023'; end if;
 if i.status='CREATED' then
  if i.account_ref is distinct from p_input->>'accountRef' or i.provider_payment_id is distinct from p_input->>'providerPaymentId'
   or i.provider_customer_id is distinct from p_input->>'providerCustomerId' or i.checkout_url is distinct from p_input->>'paymentUrl' then
   raise exception 'patient_plan_checkout_receipt_conflict' using errcode='23505'; end if;
  return jsonb_build_object('status','CREATED','paymentUrl',i.checkout_url,'benefitActivated',false,'replayed',true);
 end if;
 if i.status not in ('DISPATCHING','UNKNOWN') or c.status is distinct from 'draft' or n.status is distinct from 'pending' or n.external_charge_id is not null then
  raise exception 'patient_plan_checkout_receipt_invalid' using errcode='22023'; end if;
 update public.eva_finance_contracts set status='active',starts_at=coalesce(starts_at,current_date),updated_at=now() where id=c.id;
 update public.eva_finance_installments set external_charge_id=p_input->>'providerPaymentId',updated_at=now() where id=n.id;
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
  values(issue_id,c.empresa_id,i.product_id,'patient.plan.checkout.receipt','finance.contract',c.id,'patient-plan-receipt:'||i.id,
   jsonb_build_object('intentId',i.id,'installmentId',n.id,'providerPaymentId',p_input->>'providerPaymentId'),'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',p_actor_user_id);
 insert into private.eva_finance_asaas_payment_correlations(id,empresa_id,account_ref,provider_payment_id,external_reference,installment_id,product_id,beneficiary_client_id,entitlement_type,remaining_uses,valid_until,source_contract_id,expected_amount_cents,command_id)
  values(correlation_id,c.empresa_id,p_input->>'accountRef',p_input->>'providerPaymentId',i.external_reference,n.id,i.product_id,c.source_lead_id,'PA',null,now()+interval '1 month',c.id,n.amount_cents,issue_id);
 update private.eva_finance_accepted_sale_checkout_intents set status='CREATED',account_ref=p_input->>'accountRef',provider_customer_id=p_input->>'providerCustomerId',
  provider_payment_id=p_input->>'providerPaymentId',checkout_url=p_input->>'paymentUrl',error_code=null,updated_at=now() where id=i.id;
 result:=jsonb_build_object('status','CREATED','paymentUrl',p_input->>'paymentUrl','benefitActivated',false);
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  values(c.empresa_id,i.product_id,'finance.contract',c.id,'patient.plan.checkout.received','FINANCE_CONTROL',jsonb_build_object('intentId',i.id,'correlationId',correlation_id),issue_id,p_actor_user_id);
 return result;
end; $$;
revoke all on function public.eva_patient_plan_checkout_command(uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.eva_patient_plan_checkout_command(uuid,text,jsonb) to service_role;

notify pgrst,'reload schema';
commit;
