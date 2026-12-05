-- Approved catalogue amendment: Familiar R$89.90, holder + two dependents.
-- Forward-only: no old offer, contract, installment, receipt or snapshot repricing.
-- Provider IDs are server-owned routing metadata, not financial/clinical approval.
begin;

alter table private.eva_patient_plan_offer_terms
 add column catalog_version text,
 add column provider_plan_id integer,
 add column binding_command_id uuid references public.eva_commands(id) on delete restrict;

alter table private.eva_patient_plan_offer_terms
 drop constraint eva_patient_plan_offer_terms_check,
 add constraint eva_patient_plan_offer_terms_price_capacity_check check(
  (plan_code='INDIVIDUAL' and amount_cents=3990 and total_lives=1)
  or (plan_code='DUAL' and amount_cents=5990 and total_lives=2)
  or (plan_code='FAMILY' and amount_cents=9990 and total_lives=4)
  or (plan_code='FAMILY' and amount_cents=8990 and total_lives=3)),
 add constraint eva_patient_plan_offer_terms_provider_catalog_check check(
  (catalog_version is null and provider_plan_id is null and binding_command_id is null)
  or (catalog_version is not null and catalog_version='mobimedical-20261007-v2'
   and provider_plan_id is not null and binding_command_id is not null and
   ((plan_code='INDIVIDUAL' and amount_cents=3990 and total_lives=1 and provider_plan_id=203)
    or (plan_code='DUAL' and amount_cents=5990 and total_lives=2 and provider_plan_id=204)
    or (plan_code='FAMILY' and amount_cents=8990 and total_lives=3 and provider_plan_id=206))));

-- Remove only the original three-column uniqueness; retain offer primary key.
do $$
declare constraint_name text;
begin
 select c.conname into strict constraint_name from pg_catalog.pg_constraint c
 where c.conrelid='private.eva_patient_plan_offer_terms'::regclass and c.contype='u'
 and pg_catalog.pg_get_constraintdef(c.oid)='UNIQUE (empresa_id, product_id, plan_code)';
 execute format('alter table private.eva_patient_plan_offer_terms drop constraint %I',constraint_name);
end; $$;
alter table private.eva_patient_plan_offer_terms add constraint eva_patient_plan_offer_terms_version_unique
 unique(empresa_id,product_id,plan_code,approval_version);
create index eva_patient_plan_current_catalog_idx
 on private.eva_patient_plan_offer_terms(empresa_id,product_id,plan_code,approved_at desc)
 where catalog_version='mobimedical-20261007-v2';

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
 values('patient.plan.catalog.approve','FINANCE','OFFER','CUSTOM','finance.management.manage','HIGH',true,false)
 on conflict(command_type) do nothing;

create or replace function public.eva_finance_approve_patient_plan_offer(
 p_empresa_id uuid,p_actor_user_id uuid,p_offer_id uuid,p_product_id uuid,p_plan_code text,
 p_source text,p_version text,p_valid_from timestamptz,p_valid_until timestamptz,p_idempotency_key text,p_reason text
) returns jsonb language plpgsql security definer set search_path='' as $$
declare o public.eva_finance_offers; t private.eva_patient_plan_offer_terms; r jsonb;
 capacity integer; expected bigint; provider_id integer; binding_id uuid:=gen_random_uuid(); binding jsonb;
begin
 if auth.role() is distinct from 'service_role' or not coalesce(private.eva_finance_sale_actor_allowed(p_empresa_id,p_actor_user_id,true),false) then
  raise exception 'patient_plan_approval_denied' using errcode='42501'; end if;
 if nullif(btrim(p_source),'') is null or nullif(btrim(p_version),'') is null or length(p_version)>120
 or nullif(btrim(p_idempotency_key),'') is null or length(p_idempotency_key)>255
 or nullif(btrim(p_reason),'') is null or length(p_reason)>1000 then
  raise exception 'patient_plan_offer_terms_invalid' using errcode='22023'; end if;
 capacity:=case p_plan_code when 'INDIVIDUAL' then 1 when 'DUAL' then 2 when 'FAMILY' then 3 end;
 expected:=case p_plan_code when 'INDIVIDUAL' then 3990 when 'DUAL' then 5990 when 'FAMILY' then 8990 end;
 provider_id:=case p_plan_code when 'INDIVIDUAL' then 203 when 'DUAL' then 204 when 'FAMILY' then 206 end;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('finance.sale:'||p_empresa_id::text,0));
 select * into o from public.eva_finance_offers where id=p_offer_id and empresa_id=p_empresa_id for update;
 if capacity is null or o.id is null or o.billing_interval is distinct from 'monthly' or o.amount_cents is distinct from expected
 or not coalesce((o.legacy_id=(case p_plan_code when 'INDIVIDUAL' then 'pa_individual' when 'DUAL' then 'pa_duplo' when 'FAMILY' then 'pa_familiar' end)
    or o.legacy_source='eva_mobimedical_plan_control'),false)
 or not exists(select 1 from public.eva_products where id=p_product_id and code='MOBIMEDICAL') then
  raise exception 'patient_plan_offer_terms_invalid' using errcode='22023'; end if;
 select * into t from private.eva_patient_plan_offer_terms where offer_id=p_offer_id for update;
 if t.offer_id is not null and (t.empresa_id<>p_empresa_id or t.product_id<>p_product_id or t.plan_code<>p_plan_code
   or t.amount_cents<>expected or t.total_lives<>capacity or t.approval_version<>p_version) then
  raise exception 'patient_plan_terms_conflict' using errcode='23505'; end if;
 if o.sale_approval is not null then
  -- Reuse a sealed original financial approval; never replace it to add routing.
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
 if t.binding_command_id is not null then
  if not coalesce(private.eva_patient_plan_catalog_binding_approved(t.offer_id),false) then
   raise exception 'patient_plan_terms_conflict' using errcode='23505'; end if;
  return r||jsonb_build_object('planCode',t.plan_code,'totalLives',t.total_lives,'dependentSlots',t.total_lives-1,
    'providerPlanId',t.provider_plan_id,'catalogVersion',t.catalog_version,'bindingCommandId',t.binding_command_id);
 end if;
 binding:=jsonb_build_object('offerId',p_offer_id,'planCode',p_plan_code,'amountCents',expected,
  'totalLives',capacity,'dependentSlots',capacity-1,'providerPlanId',provider_id,
  'catalogVersion','mobimedical-20261007-v2','approvalCommandId',r->>'commandId','approvalVersion',p_version);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
  required_capability,risk_class,external_effect,reason_code,result,actor_user_id,approved_by,approved_at)
 values(binding_id,p_empresa_id,p_product_id,'patient.plan.catalog.approve','finance.offer',p_offer_id,
  'patient-plan-catalog:'||p_offer_id||':mobimedical-20261007-v2',binding,'EXECUTED','finance.management.manage','HIGH',
  false,'CLEVEL_DECISION',binding||jsonb_build_object('externalEffects',false),p_actor_user_id,p_actor_user_id,now());
 insert into private.eva_patient_plan_offer_terms(offer_id,empresa_id,product_id,plan_code,amount_cents,total_lives,
  approval_command_id,approval_version,approved_by,catalog_version,provider_plan_id,binding_command_id)
 values(p_offer_id,p_empresa_id,p_product_id,p_plan_code,expected,capacity,(r->>'commandId')::uuid,p_version,p_actor_user_id,
  'mobimedical-20261007-v2',provider_id,binding_id)
 on conflict(offer_id) do update set catalog_version=excluded.catalog_version,provider_plan_id=excluded.provider_plan_id,
  binding_command_id=excluded.binding_command_id
 where eva_patient_plan_offer_terms.binding_command_id is null;
 if not found then raise exception 'patient_plan_terms_conflict' using errcode='23505'; end if;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(p_empresa_id,p_product_id,'finance.offer',p_offer_id,'patient.plan.catalog.approved','CLEVEL_DECISION',binding,binding_id,p_actor_user_id);
 return r||binding||jsonb_build_object('bindingCommandId',binding_id);
end; $$;
revoke all on function public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text) from public,anon,authenticated;
grant execute on function public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text) to service_role;

create function private.eva_patient_plan_current_offer_id(p_empresa uuid,p_product uuid,p_plan_code text)
returns uuid language sql stable security definer set search_path='' as $$
 select t.offer_id from private.eva_patient_plan_offer_terms t
 join public.eva_commands cmd on cmd.id=t.binding_command_id and cmd.empresa_id=t.empresa_id and cmd.product_id=t.product_id
 and cmd.aggregate_id=t.offer_id and cmd.command_type='patient.plan.catalog.approve' and cmd.status='EXECUTED'
 where t.empresa_id=p_empresa and t.product_id=p_product and t.plan_code=p_plan_code
 and t.catalog_version='mobimedical-20261007-v2'
 and private.eva_patient_plan_offer_approved(t.offer_id)
 and cmd.payload=jsonb_build_object('offerId',t.offer_id,'planCode',t.plan_code,'amountCents',t.amount_cents,
  'totalLives',t.total_lives,'dependentSlots',t.total_lives-1,'providerPlanId',t.provider_plan_id,
  'catalogVersion',t.catalog_version,'approvalCommandId',t.approval_command_id::text,'approvalVersion',t.approval_version)
 and exists(select 1 from public.eva_event_ledger e where e.causation_id=cmd.id and e.empresa_id=t.empresa_id
  and e.product_id=t.product_id and e.event_type='patient.plan.catalog.approved' and e.payload=cmd.payload)
 order by t.approved_at desc,t.offer_id limit 1;
$$;
revoke all on function private.eva_patient_plan_current_offer_id(uuid,uuid,text) from public,anon,authenticated,service_role;

create or replace function public.eva_patient_plan_self_context()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid(); scope jsonb;
begin
 if not coalesce(private.eva_patient_auth_session_allowed(),false) then raise exception 'patient_plan_access_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(uid,false);
 return scope||jsonb_build_object('plans',coalesce((
  select jsonb_agg(jsonb_build_object('planCode',t.plan_code,'amountCents',t.amount_cents,'totalLives',t.total_lives,
   'dependentSlots',t.total_lives-1,'providerPlanId',t.provider_plan_id,'catalogVersion',t.catalog_version,'approvalVersion',t.approval_version,'available',private.eva_patient_plan_offer_approved(t.offer_id)) order by t.total_lives)
  from private.eva_patient_plan_offer_terms t where t.empresa_id=(scope->>'empresaId')::uuid and t.product_id=(scope->>'productId')::uuid
  and t.offer_id=private.eva_patient_plan_current_offer_id(t.empresa_id,t.product_id,t.plan_code)),'[]'::jsonb),
 'contracts',coalesce((select jsonb_agg(jsonb_build_object('contractId',c.id,'planCode',c.commercial_snapshot#>>'{patientPlan,planCode}',
  'dependentSlots',(c.commercial_snapshot#>>'{patientPlan,totalLives}')::integer-1,'status',c.status))
  from public.eva_finance_contracts c where c.empresa_id=(scope->>'empresaId')::uuid and c.source_lead_id=(scope->>'clientId')::uuid
  and c.commercial_snapshot ? 'patientPlan' and c.status in ('draft','active') and c.cancelled_at is null),'[]'::jsonb),
 'dependent',exists(select 1 from public.eva_client_relationships r where r.empresa_id=(scope->>'empresaId')::uuid
  and r.product_id=(scope->>'productId')::uuid and r.beneficiary_client_id=(scope->>'clientId')::uuid
  and r.relationship_type='DEPENDENT' and r.status='ACTIVE' and r.valid_from<=now() and (r.valid_until is null or r.valid_until>now())),
 'externalEffects',false);
end; $$;

create or replace function public.eva_patient_plan_prepare(p_input jsonb)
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
 select * into t from private.eva_patient_plan_offer_terms where offer_id=private.eva_patient_plan_current_offer_id((scope->>'empresaId')::uuid,(scope->>'productId')::uuid,p_input->>'plan_code') for share;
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
    'approvalVersion',t.approval_version,'catalogVersion',t.catalog_version,'providerPlanId',t.provider_plan_id,
    'dependentSlots',t.total_lives-1,'bindingCommandId',t.binding_command_id,'dependentFingerprints',to_jsonb(fingerprints),'consent','native-patient-portal-plan-v1'));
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

create or replace function private.eva_patient_plan_project_contract(p_contract_id uuid)
returns integer language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; parent public.eva_clinic_entitlements; receipt private.eva_clinic_received_entitlements;
 slot private.eva_patient_plan_slots; child_id uuid; cmd uuid; capacity integer; projected integer:=0; ref text;
begin
 select * into c from public.eva_finance_contracts where id=p_contract_id for share;
 if c.id is null or c.status not in ('active','completed') or c.cancelled_at is not null
 or not(c.commercial_snapshot ? 'patientPlan') then return 0; end if;
 capacity:=(c.commercial_snapshot#>>'{patientPlan,totalLives}')::integer;
 if capacity not in (1,2,3,4) or c.billing_interval is distinct from 'monthly'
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

-- Historical accepted contracts validate their own binding, not current selection.
create function private.eva_patient_plan_catalog_binding_approved(p_offer uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from private.eva_patient_plan_offer_terms t
 join public.eva_commands cmd on cmd.id=t.binding_command_id and cmd.empresa_id=t.empresa_id and cmd.product_id=t.product_id
  and cmd.aggregate_id=t.offer_id and cmd.command_type='patient.plan.catalog.approve' and cmd.status='EXECUTED'
 where t.offer_id=p_offer and t.catalog_version='mobimedical-20261007-v2'
 and private.eva_patient_plan_offer_approved(t.offer_id)
 and cmd.payload=jsonb_build_object('offerId',t.offer_id,'planCode',t.plan_code,'amountCents',t.amount_cents,
  'totalLives',t.total_lives,'dependentSlots',t.total_lives-1,'providerPlanId',t.provider_plan_id,
  'catalogVersion',t.catalog_version,'approvalCommandId',t.approval_command_id::text,'approvalVersion',t.approval_version)
 and exists(select 1 from public.eva_event_ledger ev where ev.causation_id=cmd.id and ev.empresa_id=t.empresa_id
  and ev.product_id=t.product_id and ev.event_type='patient.plan.catalog.approved' and ev.payload=cmd.payload));
$$;
revoke all on function private.eva_patient_plan_catalog_binding_approved(uuid) from public,anon,authenticated,service_role;

-- Add the routing binding only from the original accepted offer/snapshot.
-- Never resolve an old contract against today's Family price/capacity.
create or replace function public.eva_clinic_native_patient_onboarding_document(p_onboarding_id uuid,p_actor_user_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.eva_resolve_profile_user_id(p_actor_user_id);
 onboarding private.eva_clinic_native_patient_onboardings; customer public.eva_finance_customers;
 identity public.eva_identity_profiles; contract public.eva_finance_contracts;
 terms private.eva_patient_plan_offer_terms; result jsonb;
begin
 if auth.role() is distinct from 'service_role' or actor is null then raise exception 'Native patient service denied' using errcode='42501'; end if;
 select * into onboarding from private.eva_clinic_native_patient_onboardings where id=p_onboarding_id
  and actor_user_id=actor and status in ('READY_TO_PROVISION','CLAIMED','UNKNOWN');
 if not found then raise exception 'Native patient document denied' using errcode='42501'; end if;
 select * into contract from public.eva_finance_contracts where id=onboarding.contract_id and empresa_id=onboarding.empresa_id;
 select * into customer from public.eva_finance_customers where id=contract.customer_id and empresa_id=onboarding.empresa_id;
 select * into identity from public.eva_identity_profiles where user_id=actor and status='active';
 if not found or customer.id is null or identity.cpf_digits is distinct from customer.document then
  raise exception 'Native patient identity unavailable' using errcode='42501'; end if;
 result:=jsonb_build_object('cpf',identity.cpf_digits,'name',customer.legal_name,'email',customer.email,'phone',customer.phone);
 select t.* into terms from private.eva_patient_plan_offer_terms t join public.eva_finance_offers o on o.id=t.offer_id
 where t.offer_id=contract.offer_id and t.empresa_id=contract.empresa_id and t.product_id=onboarding.product_id
 and t.catalog_version='mobimedical-20261007-v2'
 and private.eva_patient_plan_catalog_binding_approved(t.offer_id)
 and contract.commercial_snapshot->'offer'=to_jsonb(o);
 if terms.offer_id is not null then
  if contract.commercial_snapshot ? 'patientPlan' and
   (contract.commercial_snapshot#>>'{patientPlan,providerPlanId}' is distinct from terms.provider_plan_id::text
    or contract.commercial_snapshot#>>'{patientPlan,totalLives}' is distinct from terms.total_lives::text
    or contract.commercial_snapshot#>>'{patientPlan,bindingCommandId}' is distinct from terms.binding_command_id::text) then
   raise exception 'Native patient plan snapshot conflict' using errcode='42501'; end if;
  result:=result||jsonb_build_object('providerPlanId',terms.provider_plan_id,'catalogVersion',terms.catalog_version,
   'planCode',terms.plan_code,'offerId',terms.offer_id,'bindingCommandId',terms.binding_command_id);
 elsif contract.commercial_snapshot ? 'patientPlan' and contract.commercial_snapshot#>'{patientPlan,providerPlanId}' is not null then
  raise exception 'Native patient plan binding unavailable' using errcode='42501';
 end if;
 return result;
end; $$;
revoke all on function public.eva_clinic_native_patient_onboarding_document(uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_native_patient_onboarding_document(uuid,uuid) to service_role;

notify pgrst,'reload schema';
commit;
