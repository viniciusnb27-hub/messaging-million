-- The holder removes (or swaps) a dependent in the patient portal.
--
-- Until now the portal said "fale com a equipe". Rules (proposal, to be
-- confirmed by the owner; see the PR):
-- * only the contract holder, behind the native BFF proof, on a paid active
--   contract (20261023110300);
-- * the whole feature starts OFF: flag eva.patient_plan_dependent_remove
--   (default off). With the flag off the portal keeps "fale com a equipe" and
--   the RPC refuses;
-- * a CPF only reserved (the dependent never entered the portal) is removed
--   freely: it never had coverage nor LSX;
-- * a dependent who already entered (claimed) counts as a swap: at most 2 per
--   contract in any 12 months, so one plan is not rotated among many people;
-- * effect is immediate: the relationship ends, the dependent's PA
--   entitlements of this contract expire and the vacancy (slot) is free for a
--   new CPF. There is no refund and no new charge (dependents have no price).
--
-- LSX: the removed person's finance state becomes CANCELADO for this contract
-- (new outer layer of private.eva_patient_plan_financial_state below). The
-- existing reconciliation (eva_clinic_financial_sync_claim_batch) polls that
-- state and carries it to LSX the same way as any other cancellation (toggle
-- or manual review, per the configured suspension mode). The removal wins over
-- any inner state that does not cover the person (an older CANCELADO whose
-- version is already VERIFIED would otherwise keep them ACTIVE in LSX); its
-- version also carries the inner version, so a later cancellation of another
-- contract still reaches LSX. The new dependent is
-- enrolled by the existing path: CPF in the vacancy, sign-in, claim, PA
-- consent. No provider call, token, secret or charge is created here.
--
-- Audit: one immutable removal row, one EXECUTED command and one ledger event
-- per removal.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.patient_plan_dependent_remove',false)
on conflict(flag_key) do nothing;

create function private.eva_patient_plan_dependent_remove_enabled(p_empresa_id uuid)
returns boolean language sql stable security invoker set search_path='' as $$
 select coalesce((select o.enabled from private.eva_feature_flag_overrides o
   where o.empresa_id=p_empresa_id and o.flag_key='eva.patient_plan_dependent_remove'),
  (select d.enabled from private.eva_feature_flag_defaults d where d.flag_key='eva.patient_plan_dependent_remove'),false);
$$;
revoke all on function private.eva_patient_plan_dependent_remove_enabled(uuid) from public,anon,authenticated,service_role;

create table private.eva_patient_plan_dependent_removals (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
 product_id uuid not null references public.eva_products(id) on delete restrict,
 contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
 holder_client_id uuid not null references public.crm_leads(id) on delete restrict,
 slot_id uuid not null,
 slot_no integer not null check(slot_no between 1 and 4),
 cpf_sha256 text not null check(cpf_sha256 ~ '^[0-9a-f]{64}$'),
 beneficiary_client_id uuid references public.crm_leads(id) on delete restrict,
 claimed boolean not null,
 removed_by uuid not null references auth.users(id) on delete restrict,
 command_id uuid not null references public.eva_commands(id) on delete restrict,
 removed_at timestamptz not null default now(),
 check(claimed=(beneficiary_client_id is not null))
);
create index eva_patient_plan_dependent_removals_contract_idx
 on private.eva_patient_plan_dependent_removals(contract_id,removed_at desc);
create index eva_patient_plan_dependent_removals_beneficiary_idx
 on private.eva_patient_plan_dependent_removals(empresa_id,product_id,beneficiary_client_id,removed_at desc)
 where beneficiary_client_id is not null;
-- RLS on, no policy and no grant: read only through the SECURITY DEFINER
-- functions below (same model as private.eva_patient_plan_slots).
alter table private.eva_patient_plan_dependent_removals enable row level security;
create policy eva_patient_plan_dependent_removals_no_direct_access on private.eva_patient_plan_dependent_removals
 for all using (false) with check (false);
revoke all on private.eva_patient_plan_dependent_removals from public,anon,authenticated,service_role;
-- Audit rows are append-only.
create function private.eva_patient_plan_dependent_removals_immutable()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 raise exception 'patient_plan_dependent_removal_immutable' using errcode='42501';
end; $$;
revoke all on function private.eva_patient_plan_dependent_removals_immutable() from public,anon,authenticated,service_role;
create trigger eva_patient_plan_dependent_removals_immutable before update or delete on private.eva_patient_plan_dependent_removals
 for each row execute function private.eva_patient_plan_dependent_removals_immutable();

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('patient.plan.dependent.remove','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,false)
on conflict(command_type) do nothing;

-- SECURITY DEFINER: the slots, removals and entitlements are private (RLS on,
-- no grants). It acts only for the contract buyer behind the BFF proof
-- (private.eva_patient_contract_holder) and only on that contract's slots.
create function public.eva_patient_plan_dependent_slot_remove(p_contract_id uuid,p_slot_no integer,p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); c public.eva_finance_contracts; s private.eva_patient_plan_slots; prior public.eva_commands;
 payload jsonb; result jsonb; command_id uuid:=gen_random_uuid(); swaps integer; product uuid;
begin
 c:=private.eva_patient_contract_holder(p_contract_id);
 if not coalesce(private.eva_patient_principal_mutation_allowed(uid),false) then
  raise exception 'patient_contract_access_denied' using errcode='42501'; end if;
 if not private.eva_patient_plan_dependent_remove_enabled(c.empresa_id) then
  raise exception 'patient_plan_dependent_remove_disabled' using errcode='42501'; end if;
 if p_slot_no is null or p_slot_no<1 or coalesce(p_idempotency_key,'') !~ '^[A-Za-z0-9_-]{16,100}$' then
  raise exception 'patient_plan_slot_invalid' using errcode='22023'; end if;
 select * into c from public.eva_finance_contracts where id=c.id for update;
 if not(c.commercial_snapshot ? 'patientPlan') or c.cancelled_at is not null or c.status<>'active'
  or not private.eva_patient_plan_contract_received(c.id) then
  raise exception 'patient_plan_slot_payment_required' using errcode='42501'; end if;
 product:=(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid;
 payload:=jsonb_build_object('contractId',c.id,'slotNo',p_slot_no);
 select * into prior from public.eva_commands where empresa_id=c.empresa_id and command_type='patient.plan.dependent.remove' and idempotency_key=p_idempotency_key;
 if prior.id is not null then
  if prior.payload is distinct from payload or prior.actor_user_id is distinct from uid then
   raise exception 'patient_plan_slot_idempotency_conflict' using errcode='23505'; end if;
  return prior.result||jsonb_build_object('replayed',true);
 end if;
 select * into s from private.eva_patient_plan_slots where contract_id=c.id and slot_no=p_slot_no and empresa_id=c.empresa_id for update;
 if s.id is null then raise exception 'patient_plan_slot_not_found' using errcode='42501'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-dependent-remove:'||c.id::text,0));
 if s.claimed_user_id is not null then
  select count(*) into swaps from private.eva_patient_plan_dependent_removals r
   where r.contract_id=c.id and r.claimed and r.removed_at>now()-interval '12 months';
  if swaps>=2 then raise exception 'patient_plan_dependent_swap_limit' using errcode='42501'; end if;
  update public.eva_client_relationships set status='ENDED',valid_until=greatest(now(),valid_from),updated_at=now(),updated_by=uid,
   metadata=metadata||jsonb_build_object('endedReason','PATIENT_PLAN_HOLDER_REMOVED')
   where empresa_id=s.empresa_id and product_id=s.product_id and responsible_client_id=s.holder_client_id
    and beneficiary_client_id=s.beneficiary_client_id and relationship_type='DEPENDENT' and status='ACTIVE'
    and metadata->>'patientPlanContractId'=c.id::text;
  update public.eva_clinic_entitlements set status='EXPIRED',valid_until=greatest(valid_from,now()),updated_at=now()
   where empresa_id=s.empresa_id and client_id=s.beneficiary_client_id and status='ACTIVE'
    and source_ref like 'patient-plan:%:'||s.id::text;
 end if;
 result:=jsonb_build_object('removed',true,'slotNo',p_slot_no,'claimed',s.claimed_user_id is not null,
  'swapsLeft',case when s.claimed_user_id is not null then 1-coalesce(swaps,0) else null end,'externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,result,actor_user_id)
 values(command_id,c.empresa_id,product,'patient.plan.dependent.remove','finance.contract',c.id,p_idempotency_key,payload,
  'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',result,uid);
 insert into private.eva_patient_plan_dependent_removals(empresa_id,product_id,contract_id,holder_client_id,slot_id,slot_no,cpf_sha256,beneficiary_client_id,claimed,removed_by,command_id)
 values(c.empresa_id,s.product_id,c.id,s.holder_client_id,s.id,s.slot_no,s.cpf_sha256,s.beneficiary_client_id,s.claimed_user_id is not null,uid,command_id);
 delete from private.eva_patient_plan_slots where id=s.id;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(c.empresa_id,product,'finance.contract',c.id,'patient.plan.dependent.removed','FINANCE_CONTROL',
  jsonb_build_object('contractId',c.id,'slotNo',p_slot_no,'claimed',s.claimed_user_id is not null),command_id,uid);
 return result;
end; $$;
revoke all on function public.eva_patient_plan_dependent_slot_remove(uuid,integer,text) from public,anon,service_role;
grant execute on function public.eva_patient_plan_dependent_slot_remove(uuid,integer,text) to authenticated;

-- Portal context: whether the holder may swap dependents on this contract and
-- how many swaps are left in the last 12 months. Same holder check as above.
create function public.eva_patient_plan_dependent_remove_context(p_contract_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; swaps integer;
begin
 c:=private.eva_patient_contract_holder(p_contract_id);
 if not private.eva_patient_plan_dependent_remove_enabled(c.empresa_id) then
  return jsonb_build_object('enabled',false,'externalEffects',false); end if;
 select count(*) into swaps from private.eva_patient_plan_dependent_removals r
  where r.contract_id=c.id and r.claimed and r.removed_at>now()-interval '12 months';
 return jsonb_build_object('enabled',true,'swapsLeft',greatest(0,2-swaps),'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_dependent_remove_context(uuid) from public,anon,service_role;
grant execute on function public.eva_patient_plan_dependent_remove_context(uuid) to authenticated;

-- Finance state: a removed dependent with no other plan is CANCELADO for the
-- contract that removed them, so the reconciliation inactivates LSX. Any own
-- plan, post-paid life, benefit or new dependency found by the inner layers
-- wins. The removal replaces an inner PENDENTE without contract and an inner
-- CANCELADO older than the removal: that older CANCELADO may already be
-- VERIFIED, and the reconciliation would skip the person, who was ACTIVE again
-- as a dependent until now. The version mixes in the inner version so a later
-- cancellation still produces a new version.
alter function private.eva_patient_plan_financial_state(uuid,uuid,uuid) rename to eva_patient_plan_financial_state_before_removal;
revoke all on function private.eva_patient_plan_financial_state_before_removal(uuid,uuid,uuid) from public,anon,authenticated,service_role;
create function private.eva_patient_plan_financial_state(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb:=private.eva_patient_plan_financial_state_before_removal(p_empresa_id,p_product_id,p_client_id);
 r private.eva_patient_plan_dependent_removals; c public.eva_finance_contracts; inner_cancelled timestamptz;
begin
 if not((state->>'financialStatus'='PENDENTE' and state->>'contractId' is null) or state->>'financialStatus'='CANCELADO') then
  return state; end if;
 select * into r from private.eva_patient_plan_dependent_removals
  where empresa_id=p_empresa_id and product_id=p_product_id and beneficiary_client_id=p_client_id and claimed
  order by removed_at desc,id limit 1;
 if r.id is null then return state; end if;
 if state->>'financialStatus'='CANCELADO' and state->>'contractId' is not null then
  select k.cancelled_at into inner_cancelled from public.eva_finance_contracts k
   where k.id=(state->>'contractId')::uuid and k.empresa_id=p_empresa_id;
  if inner_cancelled is not null and inner_cancelled>r.removed_at then return state; end if;
 end if;
 select * into c from public.eva_finance_contracts where id=r.contract_id;
 return jsonb_build_object('role','dependent','contractId',r.contract_id,'financialStatus','CANCELADO','canConsultPaid',false,
  'coverageUntil',null,'planCode',c.commercial_snapshot#>>'{patientPlan,planCode}',
  'providerPlanId',c.commercial_snapshot#>'{patientPlan,providerPlanId}','dependentRemovalId',r.id,
  'version',encode(extensions.digest(jsonb_build_object('dependentRemovalId',r.id,'status','CANCELADO',
   'clientId',p_client_id,'innerVersion',state->>'version')::text,'sha256'),'hex'));
end; $$;
revoke all on function private.eva_patient_plan_financial_state(uuid,uuid,uuid) from public,anon,authenticated,service_role;

notify pgrst,'reload schema';
commit;
