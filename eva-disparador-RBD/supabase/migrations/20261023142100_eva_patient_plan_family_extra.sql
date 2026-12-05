-- Pessoa adicional no plano Familiar (owner decision, 2026-10-22): R$ 19,00
-- per extra person per month on top of the Familiar (R$ 89,90, holder + 2
-- dependents), billed in the same monthly charge.
--
-- Modelled as two catalogue plans so the existing purchase, PIX/subscription,
-- dependent slots, claim, swap and LSX paths stay unchanged:
-- * FAMILY_PLUS_1: R$ 108,90, 4 lives (holder + 2 dependents + 1 extra);
-- * FAMILY_PLUS_2: R$ 127,90, 5 lives (holder + 2 dependents + 2 extras).
-- Both route to LSX plan 206 (Familiar). Like every plan, each needs its own
-- offer approved by the C-Level owner (eva_finance_approve_patient_plan_offer,
-- legacy ids pa_familiar_mais_1 / pa_familiar_mais_2) before it can be sold.
--
-- Two flags, both OFF by default (owner turns them on):
-- * eva.patient_plan_family_extra: the portal offers and sells the plans;
-- * eva.patient_plan_family_extra_lsx: an extra person (vacancy 3 or 4 of
--   these plans) may be enrolled in LSX. LSX plan 206 accepts only 2
--   dependents today; until LSX confirms it accepts more, keep this off. With
--   it off, the extra person is told clearly that activation is pending
--   (patient_extra_life_activation_pending) and nothing is sent to LSX. If LSX
--   refuses the enrollment while on, the Edge Function answers
--   clinic_extra_life_refused with a clear message.
--   Turning the sale on before LSX confirms charges R$ 19 for a person who
--   cannot use the service yet: turn both on together.
--
-- Patched by exact fragments (same technique as 20261017120000): OID, owner,
-- grants and security attributes stay the same; an unexpected deployed
-- definition fails the migration. No provider call, secret or charge here.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.patient_plan_family_extra',false),('eva.patient_plan_family_extra_lsx',false)
on conflict(flag_key) do nothing;

create function private.eva_patient_plan_flag(p_empresa_id uuid,p_flag text)
returns boolean language sql stable security invoker set search_path='' as $$
 select coalesce((select o.enabled from private.eva_feature_flag_overrides o
   where o.empresa_id=p_empresa_id and o.flag_key=p_flag),
  (select d.enabled from private.eva_feature_flag_defaults d where d.flag_key=p_flag),false);
$$;
revoke all on function private.eva_patient_plan_flag(uuid,text) from public,anon,authenticated,service_role;

alter table private.eva_patient_plan_offer_terms
 drop constraint eva_patient_plan_offer_terms_plan_code_check,
 drop constraint eva_patient_plan_offer_terms_price_capacity_check,
 drop constraint eva_patient_plan_offer_terms_provider_catalog_check;
alter table private.eva_patient_plan_offer_terms
 add constraint eva_patient_plan_offer_terms_plan_code_check check(
  plan_code in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2','COMPANY_1','COMPANY_2','COMPANY_3','COMPANY_4')),
 add constraint eva_patient_plan_offer_terms_price_capacity_check check(
  (plan_code='INDIVIDUAL' and amount_cents=3990 and total_lives=1)
  or (plan_code='DUAL' and amount_cents=5990 and total_lives=2)
  or (plan_code='FAMILY' and amount_cents=9990 and total_lives=4)
  or (plan_code='FAMILY' and amount_cents=8990 and total_lives=3)
  or (plan_code='FAMILY_PLUS_1' and amount_cents=10890 and total_lives=4)
  or (plan_code='FAMILY_PLUS_2' and amount_cents=12790 and total_lives=5)
  or (plan_code='COMPANY_1' and amount_cents=3990 and total_lives=1)
  or (plan_code='COMPANY_2' and amount_cents=7980 and total_lives=2)
  or (plan_code='COMPANY_3' and amount_cents=11970 and total_lives=3)
  or (plan_code='COMPANY_4' and amount_cents=15960 and total_lives=4)),
 add constraint eva_patient_plan_offer_terms_provider_catalog_check check(
  (catalog_version is null and provider_plan_id is null and binding_command_id is null)
  or (catalog_version is not null and catalog_version='mobimedical-20261007-v2'
   and provider_plan_id is not null and binding_command_id is not null and
   ((plan_code='INDIVIDUAL' and amount_cents=3990 and total_lives=1 and provider_plan_id=203)
    or (plan_code='DUAL' and amount_cents=5990 and total_lives=2 and provider_plan_id=204)
    or (plan_code='FAMILY' and amount_cents=8990 and total_lives=3 and provider_plan_id=206)
    or (plan_code='FAMILY_PLUS_1' and amount_cents=10890 and total_lives=4 and provider_plan_id=206)
    or (plan_code='FAMILY_PLUS_2' and amount_cents=12790 and total_lives=5 and provider_plan_id=206)
    or (plan_code='COMPANY_1' and amount_cents=3990 and total_lives=1 and provider_plan_id=203)
    or (plan_code='COMPANY_2' and amount_cents=7980 and total_lives=2 and provider_plan_id=203)
    or (plan_code='COMPANY_3' and amount_cents=11970 and total_lives=3 and provider_plan_id=203)
    or (plan_code='COMPANY_4' and amount_cents=15960 and total_lives=4 and provider_plan_id=203))));

-- Five lives need a fourth dependent vacancy.
alter table private.eva_patient_plan_slots drop constraint eva_patient_plan_slots_slot_no_check;
alter table private.eva_patient_plan_slots add constraint eva_patient_plan_slots_slot_no_check check(slot_no between 1 and 4);

create function private.eva_patient_plan_family_extra_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'patient_plan_family_extra_definition_mismatch: %',p_target; end if;
 execute replace(d,p_old,p_new);
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'patient_plan_family_extra_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_patient_plan_family_extra_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

-- Catalogue approval (C-Level owner): capacity, price, LSX plan, legacy offer id.
select private.eva_patient_plan_family_extra_patch('public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text)',
 $old$when 'FAMILY' then 3$old$,$new$when 'FAMILY' then 3 when 'FAMILY_PLUS_1' then 4 when 'FAMILY_PLUS_2' then 5$new$);
select private.eva_patient_plan_family_extra_patch('public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text)',
 $old$when 'FAMILY' then 8990$old$,$new$when 'FAMILY' then 8990 when 'FAMILY_PLUS_1' then 10890 when 'FAMILY_PLUS_2' then 12790$new$);
select private.eva_patient_plan_family_extra_patch('public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text)',
 $old$when 'FAMILY' then 206$old$,$new$when 'FAMILY' then 206 when 'FAMILY_PLUS_1' then 206 when 'FAMILY_PLUS_2' then 206$new$);
select private.eva_patient_plan_family_extra_patch('public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text)',
 $old$when 'FAMILY' then 'pa_familiar'$old$,$new$when 'FAMILY' then 'pa_familiar' when 'FAMILY_PLUS_1' then 'pa_familiar_mais_1' when 'FAMILY_PLUS_2' then 'pa_familiar_mais_2'$new$);

-- Purchase: the two plans exist, take up to 4 dependent CPFs, and sell only with the flag.
select private.eva_patient_plan_family_extra_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$not in ('INDIVIDUAL','DUAL','FAMILY','COMPANY_1','COMPANY_2','COMPANY_3','COMPANY_4')$old$,
 $new$not in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2','COMPANY_1','COMPANY_2','COMPANY_3','COMPANY_4')$new$);
select private.eva_patient_plan_family_extra_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$jsonb_array_length(p_input->'dependent_cpfs')>3$old$,$new$jsonb_array_length(p_input->'dependent_cpfs')>4$new$);
select private.eva_patient_plan_family_extra_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$if t.offer_id is null or not private.eva_patient_plan_offer_approved(t.offer_id) then$old$,
 $new$if t.offer_id is null or not private.eva_patient_plan_offer_approved(t.offer_id)
  or (t.plan_code like 'FAMILY_PLUS_%' and not private.eva_patient_plan_flag(t.empresa_id,'eva.patient_plan_family_extra')) then$new$);
select private.eva_patient_plan_family_extra_patch('public.eva_patient_plan_self_context()',
 $old$'available',private.eva_patient_plan_offer_approved(t.offer_id)$old$,
 $new$'available',private.eva_patient_plan_offer_approved(t.offer_id)
   and (t.plan_code not like 'FAMILY_PLUS_%' or private.eva_patient_plan_flag(t.empresa_id,'eva.patient_plan_family_extra'))$new$);

-- Coverage projection accepts five lives.
select private.eva_patient_plan_family_extra_patch('private.eva_patient_plan_project_contract(uuid)',
 $old$if capacity not in (1,2,3,4)$old$,$new$if capacity not in (1,2,3,4,5)$new$);

-- Finance state marks the extra person: a dependent on vacancy 3 or 4 of a
-- FAMILY_PLUS plan (vacancies 1 and 2 are the Familiar's own dependents).
alter function private.eva_patient_plan_financial_state(uuid,uuid,uuid) rename to eva_patient_plan_financial_state_before_family_extra;
revoke all on function private.eva_patient_plan_financial_state_before_family_extra(uuid,uuid,uuid) from public,anon,authenticated,service_role;
create function private.eva_patient_plan_financial_state(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb:=private.eva_patient_plan_financial_state_before_family_extra(p_empresa_id,p_product_id,p_client_id);
begin
 if state->>'role' is distinct from 'dependent' or state->>'contractId' is null
  or coalesce(state->>'planCode','') not like 'FAMILY_PLUS_%' then return state; end if;
 if exists(select 1 from private.eva_patient_plan_slots s where s.contract_id=(state->>'contractId')::uuid
   and s.beneficiary_client_id=p_client_id and s.slot_no>=3) then
  return state||jsonb_build_object('extraLife',true);
 end if;
 return state;
end; $$;
revoke all on function private.eva_patient_plan_financial_state(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- LSX enrollment of the extra person waits for the LSX flag.
select private.eva_patient_plan_family_extra_patch('public.eva_patient_clinic_paid_prepare(boolean)',
 $old$ if state->>'financialStatus' is distinct from 'PAGANTE' or coalesce(state->>'providerPlanId','') not in ('203','204','206')$old$,
 $new$ if state->>'extraLife'='true' and state->>'financialStatus'='PAGANTE'
  and not private.eva_patient_plan_flag((scope->>'empresaId')::uuid,'eva.patient_plan_family_extra_lsx') then
  raise exception 'patient_extra_life_activation_pending' using errcode='42501'; end if;
 if state->>'financialStatus' is distinct from 'PAGANTE' or coalesce(state->>'providerPlanId','') not in ('203','204','206')$new$);
-- The Edge Function learns it is enrolling an extra person (clear refusal message).
select private.eva_patient_plan_family_extra_patch('public.eva_clinic_financial_sync_command(uuid,uuid,text,jsonb)',
 $old$'holderCpf',holder_cpf,'providerPatientId',provider_id,'trialId',trial_id);$old$,
 $new$'holderCpf',holder_cpf,'providerPatientId',provider_id,'trialId',trial_id,
   'extraLife',coalesce(t.financial_state->>'extraLife','false')='true');$new$);

-- Plan change requests (20261023142000)
-- know the new plans.
alter table private.eva_patient_plan_change_requests
 drop constraint eva_patient_plan_change_requests_from_plan_code_check,
 drop constraint eva_patient_plan_change_requests_to_plan_code_check,
 drop constraint eva_patient_plan_change_requests_to_total_lives_check;
alter table private.eva_patient_plan_change_requests
 add constraint eva_patient_plan_change_requests_from_plan_code_check check(from_plan_code in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')),
 add constraint eva_patient_plan_change_requests_to_plan_code_check check(to_plan_code in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')),
 add constraint eva_patient_plan_change_requests_to_total_lives_check check(to_total_lives between 1 and 5);
select private.eva_patient_plan_family_extra_patch('private.eva_patient_plan_change_options(uuid)',
 $old$terms.plan_code in ('INDIVIDUAL','DUAL','FAMILY')$old$,
 $new$(terms.plan_code in ('INDIVIDUAL','DUAL','FAMILY')
   or (terms.plan_code like 'FAMILY_PLUS_%' and private.eva_patient_plan_flag(terms.empresa_id,'eva.patient_plan_family_extra')))$new$);
select private.eva_patient_plan_family_extra_patch('private.eva_patient_plan_change_contract(uuid)',
 $old$,'') not in ('INDIVIDUAL','DUAL','FAMILY')$old$,
 $new$,'') not in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')$new$);
select private.eva_patient_plan_family_extra_patch('public.eva_patient_plan_change_context(uuid)',
 $old$,'') not in ('INDIVIDUAL','DUAL','FAMILY')$old$,
 $new$,'') not in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')$new$);
select private.eva_patient_plan_family_extra_patch('public.eva_patient_plan_change_request(uuid,text,text)',
 $old$coalesce(p_plan_code,'') not in ('INDIVIDUAL','DUAL','FAMILY')$old$,
 $new$coalesce(p_plan_code,'') not in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')$new$);

drop function private.eva_patient_plan_family_extra_patch(regprocedure,text,text);

notify pgrst,'reload schema';
commit;
