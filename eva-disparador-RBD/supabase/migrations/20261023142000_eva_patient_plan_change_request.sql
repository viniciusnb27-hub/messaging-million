-- Plan change requested by the holder in the patient portal (Individual
-- 39,90 / Duplo 59,90 / Familiar 89,90; LSX 203/204/206). Plano Duplo stays
-- (owner decision).
--
-- This migration records and validates the request only. It does not change
-- the contract, the Asaas subscription, LSX or any charge:
-- * the accepted contract snapshot is immutable sale evidence
--   (eva_sale_contract_snapshot_guard), so the change is applied as a Finance
--   step at the next cycle (new contract for the new plan, fidelity carried
--   over, dependents moved, old subscription closed at the end of the paid
--   cycle). That step touches checkout/Asaas and cancellation, owned by other
--   work, and needs the owner's "sim"; it is not here;
-- * the whole feature starts OFF: flag eva.patient_plan_change (default off).
--   With the flag off the portal does not offer it and the RPC refuses.
--
-- Rules (proposal, owner to confirm):
-- * only the holder of a paid, active, monthly prepaid personal plan
--   (Individual, Duplo, Familiar; company plans are out);
-- * effective at the next cycle: the day the current paid period ends
--   (Sao Paulo date of the latest RECEIVED period's coverage_until);
-- * upgrade (more lives) any time; downgrade (fewer lives) only once the
--   12-month fidelity (20261019140100) has ended by the effective date;
-- * the fidelity dates never restart on a change;
-- * a downgrade needs the dependents to fit the new plan (remove first);
-- * one pending request per contract; a new choice replaces it; the holder
--   may cancel it before it is applied.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.patient_plan_change',false)
on conflict(flag_key) do nothing;

create function private.eva_patient_plan_change_enabled(p_empresa_id uuid)
returns boolean language sql stable security invoker set search_path='' as $$
 select coalesce((select o.enabled from private.eva_feature_flag_overrides o
   where o.empresa_id=p_empresa_id and o.flag_key='eva.patient_plan_change'),
  (select d.enabled from private.eva_feature_flag_defaults d where d.flag_key='eva.patient_plan_change'),false);
$$;
revoke all on function private.eva_patient_plan_change_enabled(uuid) from public,anon,authenticated,service_role;

create table private.eva_patient_plan_change_requests (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
 product_id uuid not null references public.eva_products(id) on delete restrict,
 contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
 from_plan_code text not null check(from_plan_code in ('INDIVIDUAL','DUAL','FAMILY')),
 to_plan_code text not null check(to_plan_code in ('INDIVIDUAL','DUAL','FAMILY')),
 to_offer_id uuid not null references public.eva_finance_offers(id) on delete restrict,
 to_amount_cents bigint not null check(to_amount_cents>0),
 to_total_lives integer not null check(to_total_lives between 1 and 4),
 to_provider_plan_id integer not null check(to_provider_plan_id in (203,204,206)),
 effective_on date not null,
 status text not null default 'REQUESTED' check(status in ('REQUESTED','CANCELLED','APPLIED')),
 requested_by uuid not null references auth.users(id) on delete restrict,
 request_command_id uuid not null references public.eva_commands(id) on delete restrict,
 requested_at timestamptz not null default now(),
 closed_at timestamptz,
 closed_reason text check(closed_reason is null or closed_reason in ('HOLDER_CANCELLED','REPLACED','APPLIED')),
 check(from_plan_code<>to_plan_code),
 check((status='REQUESTED')=(closed_at is null))
);
create unique index eva_patient_plan_change_one_pending
 on private.eva_patient_plan_change_requests(contract_id) where status='REQUESTED';
alter table private.eva_patient_plan_change_requests enable row level security;
create policy eva_patient_plan_change_requests_no_direct_access on private.eva_patient_plan_change_requests
 for all using (false) with check (false);
revoke all on private.eva_patient_plan_change_requests from public,anon,authenticated,service_role;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('patient.plan.change.request','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,false),
 ('patient.plan.change.cancel','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,false)
on conflict(command_type) do nothing;

-- Next cycle: the Sao Paulo date on which the latest received period ends.
create function private.eva_patient_plan_change_next_cycle(p_contract_id uuid)
returns date language sql stable security invoker set search_path='' as $$
 select (max(p.coverage_until) at time zone 'America/Sao_Paulo')::date
 from private.eva_patient_plan_subscriptions s
 join private.eva_patient_plan_subscription_periods p on p.subscription_id=s.id and p.status='RECEIVED'
 where s.contract_id=p_contract_id and s.status<>'CANCELLED';
$$;
revoke all on function private.eva_patient_plan_change_next_cycle(uuid) from public,anon,authenticated,service_role;

-- The options and refusal reason for each target plan; shared by the context
-- and the request so the portal shows exactly what the database enforces.
create function private.eva_patient_plan_change_options(p_contract_id uuid)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare c public.eva_finance_contracts; product uuid; from_lives integer; effective date; used integer; result jsonb:='[]'::jsonb;
 t private.eva_patient_plan_offer_terms; reason text;
begin
 select * into c from public.eva_finance_contracts where id=p_contract_id;
 product:=(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid;
 from_lives:=(c.commercial_snapshot#>>'{patientPlan,totalLives}')::integer;
 effective:=private.eva_patient_plan_change_next_cycle(c.id);
 select count(*) into used from private.eva_patient_plan_slots where contract_id=c.id;
 for t in select terms.* from private.eva_patient_plan_offer_terms terms
  where terms.empresa_id=c.empresa_id and terms.product_id=product and terms.plan_code in ('INDIVIDUAL','DUAL','FAMILY')
   and terms.offer_id=private.eva_patient_plan_current_offer_id(terms.empresa_id,terms.product_id,terms.plan_code)
  order by terms.total_lives
 loop
  reason:=case
   when t.plan_code=c.commercial_snapshot#>>'{patientPlan,planCode}' then 'CURRENT_PLAN'
   when effective is null then 'PAYMENT_REQUIRED'
   when t.total_lives<from_lives and c.fidelity_ends_on is not null and c.fidelity_ends_on>effective then 'FIDELITY_DOWNGRADE'
   when used>t.total_lives-1 then 'DEPENDENTS_EXCEED'
   else null end;
  result:=result||jsonb_build_array(jsonb_build_object('planCode',t.plan_code,'amountCents',t.amount_cents,
   'totalLives',t.total_lives,'dependentSlots',t.total_lives-1,'providerPlanId',t.provider_plan_id,
   'offerId',t.offer_id,'allowed',reason is null,'reason',reason));
 end loop;
 return jsonb_build_object('effectiveOn',effective,'fidelityEndsOn',c.fidelity_ends_on,'options',result);
end; $$;
revoke all on function private.eva_patient_plan_change_options(uuid) from public,anon,authenticated,service_role;

create function private.eva_patient_plan_change_contract(p_contract_id uuid)
returns public.eva_finance_contracts language plpgsql security invoker set search_path='' as $$
declare c public.eva_finance_contracts:=private.eva_patient_contract_holder(p_contract_id);
begin
 if c.cancelled_at is not null or c.status<>'active' or c.billing_mode<>'PREPAID'
  or coalesce(c.commercial_snapshot#>>'{patientPlan,payerKind}','person')<>'person'
  or coalesce(c.commercial_snapshot#>>'{patientPlan,planCode}','') not in ('INDIVIDUAL','DUAL','FAMILY')
  or c.billing_interval is distinct from 'monthly' or not(c.commercial_snapshot ? 'patientPlan')
  or not private.eva_patient_plan_contract_received(c.id) then
  raise exception 'patient_plan_change_unavailable' using errcode='42501'; end if;
 return c;
end; $$;
revoke all on function private.eva_patient_plan_change_contract(uuid) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (the three RPCs): requests, slots, periods and offer terms
-- are private (RLS on, no grants); each acts only for the contract buyer
-- behind the BFF proof (private.eva_patient_contract_holder).
create function public.eva_patient_plan_change_context(p_contract_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; r private.eva_patient_plan_change_requests;
begin
 c:=private.eva_patient_contract_holder(p_contract_id);
 if not private.eva_patient_plan_change_enabled(c.empresa_id)
  or coalesce(c.commercial_snapshot#>>'{patientPlan,payerKind}','person')<>'person'
  or coalesce(c.commercial_snapshot#>>'{patientPlan,planCode}','') not in ('INDIVIDUAL','DUAL','FAMILY') then
  return jsonb_build_object('enabled',false,'externalEffects',false); end if;
 select * into r from private.eva_patient_plan_change_requests where contract_id=c.id and status='REQUESTED';
 return private.eva_patient_plan_change_options(c.id)||jsonb_build_object('enabled',true,
  'currentPlanCode',c.commercial_snapshot#>>'{patientPlan,planCode}',
  'pending',case when r.id is null then null else jsonb_build_object('requestId',r.id,'toPlanCode',r.to_plan_code,
   'amountCents',r.to_amount_cents,'effectiveOn',r.effective_on) end,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_change_context(uuid) from public,anon,service_role;
grant execute on function public.eva_patient_plan_change_context(uuid) to authenticated;

create function public.eva_patient_plan_change_request(p_contract_id uuid,p_plan_code text,p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); c public.eva_finance_contracts; prior public.eva_commands; options jsonb; opt jsonb;
 payload jsonb; result jsonb; command_id uuid:=gen_random_uuid(); r private.eva_patient_plan_change_requests; product uuid;
begin
 c:=private.eva_patient_contract_holder(p_contract_id);
 if not coalesce(private.eva_patient_principal_mutation_allowed(uid),false) then
  raise exception 'patient_contract_access_denied' using errcode='42501'; end if;
 if not private.eva_patient_plan_change_enabled(c.empresa_id) then
  raise exception 'patient_plan_change_disabled' using errcode='42501'; end if;
 if coalesce(p_plan_code,'') not in ('INDIVIDUAL','DUAL','FAMILY') or coalesce(p_idempotency_key,'') !~ '^[A-Za-z0-9_-]{16,100}$' then
  raise exception 'patient_plan_change_invalid' using errcode='22023'; end if;
 select * into c from public.eva_finance_contracts where id=c.id for update;
 c:=private.eva_patient_plan_change_contract(c.id);
 product:=(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid;
 payload:=jsonb_build_object('contractId',c.id,'planCode',p_plan_code);
 select * into prior from public.eva_commands where empresa_id=c.empresa_id and command_type='patient.plan.change.request' and idempotency_key=p_idempotency_key;
 if prior.id is not null then
  if prior.payload is distinct from payload or prior.actor_user_id is distinct from uid then
   raise exception 'patient_plan_change_idempotency_conflict' using errcode='23505'; end if;
  return prior.result||jsonb_build_object('replayed',true);
 end if;
 options:=private.eva_patient_plan_change_options(c.id);
 select o into opt from jsonb_array_elements(options->'options') o where o->>'planCode'=p_plan_code;
 if opt is null then raise exception 'patient_plan_change_unavailable' using errcode='42501'; end if;
 if opt->>'reason'='FIDELITY_DOWNGRADE' then raise exception 'patient_plan_change_fidelity_downgrade' using errcode='42501';
 elsif opt->>'reason'='DEPENDENTS_EXCEED' then raise exception 'patient_plan_change_dependents_exceed' using errcode='42501';
 elsif opt->>'reason' is not null then raise exception 'patient_plan_change_unavailable' using errcode='42501'; end if;
 update private.eva_patient_plan_change_requests set status='CANCELLED',closed_at=now(),closed_reason='REPLACED'
  where contract_id=c.id and status='REQUESTED';
 result:=jsonb_build_object('requested',true,'toPlanCode',p_plan_code,'amountCents',(opt->>'amountCents')::bigint,
  'effectiveOn',options->>'effectiveOn','externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,result,actor_user_id)
 values(command_id,c.empresa_id,product,'patient.plan.change.request','finance.contract',c.id,p_idempotency_key,payload,
  'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',result,uid);
 insert into private.eva_patient_plan_change_requests(empresa_id,product_id,contract_id,from_plan_code,to_plan_code,to_offer_id,
  to_amount_cents,to_total_lives,to_provider_plan_id,effective_on,requested_by,request_command_id)
 values(c.empresa_id,product,c.id,c.commercial_snapshot#>>'{patientPlan,planCode}',p_plan_code,(opt->>'offerId')::uuid,
  (opt->>'amountCents')::bigint,(opt->>'totalLives')::integer,(opt->>'providerPlanId')::integer,(options->>'effectiveOn')::date,uid,command_id)
 returning * into r;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(c.empresa_id,product,'finance.contract',c.id,'patient.plan.change.requested','FINANCE_CONTROL',
  jsonb_build_object('requestId',r.id,'fromPlanCode',r.from_plan_code,'toPlanCode',r.to_plan_code,'effectiveOn',r.effective_on),command_id,uid);
 return result||jsonb_build_object('requestId',r.id);
end; $$;
revoke all on function public.eva_patient_plan_change_request(uuid,text,text) from public,anon,service_role;
grant execute on function public.eva_patient_plan_change_request(uuid,text,text) to authenticated;

create function public.eva_patient_plan_change_cancel(p_contract_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); c public.eva_finance_contracts; r private.eva_patient_plan_change_requests; command_id uuid:=gen_random_uuid();
begin
 c:=private.eva_patient_contract_holder(p_contract_id);
 if not coalesce(private.eva_patient_principal_mutation_allowed(uid),false) then
  raise exception 'patient_contract_access_denied' using errcode='42501'; end if;
 select * into r from private.eva_patient_plan_change_requests where contract_id=c.id and status='REQUESTED' for update;
 if r.id is null then return jsonb_build_object('cancelled',false,'externalEffects',false); end if;
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
 values(command_id,c.empresa_id,r.product_id,'patient.plan.change.cancel','finance.contract',c.id,'patient-plan-change-cancel:'||r.id,
  jsonb_build_object('requestId',r.id),'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',uid);
 update private.eva_patient_plan_change_requests set status='CANCELLED',closed_at=now(),closed_reason='HOLDER_CANCELLED' where id=r.id;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(c.empresa_id,r.product_id,'finance.contract',c.id,'patient.plan.change.cancelled','FINANCE_CONTROL',jsonb_build_object('requestId',r.id),command_id,uid);
 return jsonb_build_object('cancelled',true,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_change_cancel(uuid) from public,anon,service_role;
grant execute on function public.eva_patient_plan_change_cancel(uuid) to authenticated;

notify pgrst,'reload schema';
commit;
