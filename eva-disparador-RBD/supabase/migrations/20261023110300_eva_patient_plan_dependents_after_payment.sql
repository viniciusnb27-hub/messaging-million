-- Dependents only after the plan is paid (owner rule, 2026-10-22).
--
-- Until now the "dependent only after payment" rule lived only in the portal
-- screen. In the database:
-- * eva_patient_plan_dependent_slot_assign accepted a 'draft' contract (the
--   holder could reserve a CPF before paying);
-- * eva_patient_plan_claim_dependent linked a dependent to a 'draft' contract,
--   creating an ACTIVE DEPENDENT relationship. That relationship blocks the
--   dependent from buying an own plan (patient_plan_existing_coverage) while
--   the holder may never pay: the dependent CPF was stuck on an unpaid plan;
-- * an unpaid contract also counted in the CPF conflict checks (another
--   holder's slot assignment and the post-paid company life claim).
--
-- From now on a contract counts for dependents only after a canonical received
-- payment (an eva_finance_payments row 'confirmed' on one of its
-- installments). 'active' alone is not enough: the PIX checkout marks the
-- contract active when the charge is issued, before the money arrives.
--
-- * slot assign: refused with patient_plan_slot_payment_required until paid;
-- * claim: links only to a paid contract. The dependent claims again on the
--   next portal visit after payment (the portal calls the claim on every visit)
--   and coverage is projected on that claim;
-- * a person with an own plan contract (draft, active or suspended) is not
--   linked as a dependent: one plan per person;
-- * unpaid contracts no longer hold a CPF in the conflict checks.
--
-- Links already made on an unpaid contract are released here: the
-- relationship is ENDED and the slot keeps only the CPF reservation, so the
-- same dependent is linked again automatically once the holder pays. No
-- entitlement, LSX record, charge or provider call exists for those links
-- (coverage was only ever projected from a received payment), so the release
-- has no external effect.
--
-- Function bodies are patched by exact single-line fragments (same technique
-- as 20261011032236 / 20261019170000): OID, owner, grants and security
-- attributes stay the same, and an unexpected deployed definition fails the
-- migration instead of being overwritten.
begin;

-- SECURITY INVOKER: private helper, no grant; only the SECURITY DEFINER
-- patient RPCs below call it, with their owner's rights.
create function private.eva_patient_plan_contract_received(p_contract_id uuid)
returns boolean language sql stable security invoker set search_path='' as $$
 select exists(select 1 from public.eva_finance_payments p
  join public.eva_finance_installments n on n.id=p.installment_id and n.empresa_id=p.empresa_id
  where n.contract_id=p_contract_id and p.status='confirmed');
$$;
revoke all on function private.eva_patient_plan_contract_received(uuid) from public,anon,authenticated,service_role;

create function private.eva_patient_plan_dependents_patch(p_target regprocedure,p_old text,p_new text,p_expected integer default 1)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>p_expected then
  raise exception 'patient_plan_dependents_definition_mismatch: %',p_target; end if;
 execute replace(d,p_old,p_new);
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'patient_plan_dependents_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_patient_plan_dependents_patch(regprocedure,text,text,integer) from public,anon,authenticated,service_role;

-- Slot assign: paid contract only; unpaid contracts no longer hold a CPF.
select private.eva_patient_plan_dependents_patch('public.eva_patient_plan_dependent_slot_assign(uuid,integer,text,text)',
 $old$if p_slot_no>=(c.commercial_snapshot#>>'{patientPlan,totalLives}')::integer$old$,
 $new$if c.status<>'active' or not private.eva_patient_plan_contract_received(c.id) then
  raise exception 'patient_plan_slot_payment_required' using errcode='42501'; end if;
 if p_slot_no>=(c.commercial_snapshot#>>'{patientPlan,totalLives}')::integer$new$);
select private.eva_patient_plan_dependents_patch('public.eva_patient_plan_dependent_slot_assign(uuid,integer,text,text)',
 $old$other_contract.cancelled_at is null and other_contract.status in ('draft','active','suspended')$old$,
 $new$other_contract.cancelled_at is null and other_contract.status in ('active','suspended') and private.eva_patient_plan_contract_received(other_contract.id)$new$);

-- Claim: only a paid contract's slot is found (count and lock queries).
select private.eva_patient_plan_dependents_patch('public.eva_patient_plan_claim_dependent()',
 $old$c.status in ('draft','active','completed') and c.cancelled_at is null$old$,
 $new$c.status in ('active','completed') and c.cancelled_at is null and private.eva_patient_plan_contract_received(c.id)$new$,2);
-- Claim: one plan per person; an own plan contract refuses the link.
select private.eva_patient_plan_dependents_patch('public.eva_patient_plan_claim_dependent()',
 $old$and r.beneficiary_client_id=(scope->>'clientId')::uuid and r.relationship_type='DEPENDENT' and r.status='ACTIVE') then$old$,
 $new$and r.beneficiary_client_id=(scope->>'clientId')::uuid and r.relationship_type='DEPENDENT' and r.status='ACTIVE')
  or exists(select 1 from public.eva_finance_contracts own where own.empresa_id=s.empresa_id and own.source_lead_id=(scope->>'clientId')::uuid
   and own.commercial_snapshot ? 'patientPlan' and own.status in ('draft','active','suspended') and own.cancelled_at is null) then$new$);

-- Post-paid company life claim: an unpaid prepaid slot no longer blocks it.
select private.eva_patient_plan_dependents_patch('private.eva_finance_postpaid_life_claim(uuid,text)',
 $old$and c.status in ('draft','active','completed') and c.cancelled_at is null$old$,
 $new$and c.status in ('active','completed') and c.cancelled_at is null and private.eva_patient_plan_contract_received(c.id)$new$);

drop function private.eva_patient_plan_dependents_patch(regprocedure,text,text,integer);

-- Release links already made on an unpaid, not cancelled contract. Kept as a
-- private function (no grant) so pgTAP can prove it; it runs once below.
create function private.eva_patient_plan_release_unpaid_dependents()
returns integer language plpgsql security invoker set search_path='' as $$
declare s private.eva_patient_plan_slots; released integer:=0;
begin
 for s in select slot.* from private.eva_patient_plan_slots slot
  join public.eva_finance_contracts c on c.id=slot.contract_id and c.empresa_id=slot.empresa_id
  where slot.claimed_user_id is not null and c.cancelled_at is null and c.status in ('draft','active')
   and not private.eva_patient_plan_contract_received(c.id)
  for update of slot
 loop
  update public.eva_client_relationships set status='ENDED',valid_until=greatest(now(),valid_from),updated_at=now(),
   metadata=metadata||jsonb_build_object('endedReason','PATIENT_PLAN_UNPAID_RELEASE')
   where empresa_id=s.empresa_id and product_id=s.product_id and responsible_client_id=s.holder_client_id
    and beneficiary_client_id=s.beneficiary_client_id and relationship_type='DEPENDENT' and status='ACTIVE'
    and metadata->>'patientPlanContractId'=s.contract_id::text;
  update private.eva_patient_plan_slots set claimed_user_id=null,beneficiary_client_id=null where id=s.id;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
   values(s.empresa_id,s.product_id,'finance.contract',s.contract_id,'patient.plan.dependent.released','FINANCE_CONTROL',
    jsonb_build_object('contractId',s.contract_id,'slotNo',s.slot_no,'reason','UNPAID_CONTRACT','cpfReservationKept',true));
  released:=released+1;
 end loop;
 return released;
end; $$;
revoke all on function private.eva_patient_plan_release_unpaid_dependents() from public,anon,authenticated,service_role;
select private.eva_patient_plan_release_unpaid_dependents();

notify pgrst,'reload schema';
commit;
