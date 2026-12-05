-- Estado de antes da migration 20261023200000 (definições como estavam na homologação).
drop index if exists private.eva_finance_asaas_inbox_payment_id_idx;
drop index if exists public.eva_event_ledger_causation_idx;
create or replace function private.eva_patient_plan_current_offer_id(p_empresa uuid, p_product uuid, p_plan_code text)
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
create or replace function private.eva_patient_plan_financial_state_base(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare c public.eva_finance_contracts; s private.eva_patient_plan_subscriptions; period private.eva_patient_plan_subscription_periods;
 coverage timestamptz; state text:='PENDENTE'; role text:='holder'; version text; received_id uuid;
begin
 select contract.* into c from public.eva_finance_contracts contract
 where contract.empresa_id=p_empresa_id and contract.commercial_snapshot ? 'patientPlan'
  and (contract.commercial_snapshot#>>'{offer,sale_product_id}')::uuid=p_product_id
  and (contract.source_lead_id=p_client_id or exists(select 1 from private.eva_patient_plan_slots slot
   join public.eva_client_relationships r on r.empresa_id=slot.empresa_id and r.product_id=slot.product_id
    and r.responsible_client_id=slot.holder_client_id and r.beneficiary_client_id=slot.beneficiary_client_id
    and r.relationship_type='DEPENDENT' and ((r.status='ACTIVE' and r.valid_from<=now() and (r.valid_until is null or r.valid_until>now()))
     or (r.status='ENDED' and contract.cancelled_at is not null))
   where slot.contract_id=contract.id and slot.beneficiary_client_id=p_client_id and slot.empresa_id=p_empresa_id and slot.product_id=p_product_id
   and r.metadata->>'patientPlanContractId'=contract.id::text))
 order by (contract.status in ('draft','active','suspended')) desc,contract.created_at desc,contract.id limit 1;
 if c.id is not null then
  if c.source_lead_id<>p_client_id and coalesce(c.commercial_snapshot#>>'{patientPlan,payerKind}','person')<>'company' then role:='dependent'; end if;
  select * into s from private.eva_patient_plan_subscriptions where contract_id=c.id;
  select * into period from private.eva_patient_plan_subscription_periods where subscription_id=s.id and due_date<=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date order by due_date desc limit 1;
  select ent.valid_until,receipt.payment_id into coverage,received_id
  from public.eva_clinic_entitlements ent join private.eva_clinic_received_entitlements receipt on receipt.entitlement_id=ent.id
  join public.eva_finance_payments pay on pay.id=receipt.payment_id and pay.status='confirmed'
  join public.eva_finance_installments n on n.id=pay.installment_id and n.contract_id=c.id and n.empresa_id=c.empresa_id
  where ent.empresa_id=p_empresa_id and ent.product_id=p_product_id and ent.client_id=p_client_id and ent.status='ACTIVE'
   and ent.entitlement_type='PA' and ent.valid_from<=now() and ent.valid_until>now()
   and not exists(select 1 from private.eva_patient_plan_subscription_periods bad where bad.installment_id=n.id and bad.status in ('CANCELLED','REFUNDED','CHARGEBACK'))
  order by ent.valid_until desc limit 1;
  if c.cancelled_at is not null or c.status='cancelled' or s.status='CANCELLED' or period.status in ('CANCELLED','REFUNDED','CHARGEBACK') then state:='CANCELADO'; coverage:=null;
  elsif period.status='OVERDUE' or c.status='suspended' then state:='ATRASADO'; coverage:=null;
  elsif coverage is not null then state:='PAGANTE';
  elsif exists(select 1 from public.eva_finance_installments n where n.contract_id=c.id and n.empresa_id=c.empresa_id and n.due_date<(pg_catalog.now() at time zone 'America/Sao_Paulo')::date and n.status in ('pending','overdue','partial'))
    or exists(select 1 from public.eva_finance_payments pay join public.eva_finance_installments n on n.id=pay.installment_id where n.contract_id=c.id and pay.status='confirmed') then state:='ATRASADO';
  end if;
 end if;
 version:=encode(extensions.digest(jsonb_build_object('contractId',c.id,'subscriptionVersion',s.version,'periodId',period.id,'periodStatus',period.status,
  'paymentId',received_id,'status',state,'coverageUntil',coverage,'clientId',p_client_id)::text,'sha256'),'hex');
 return jsonb_build_object('role',role,'contractId',c.id,'financialStatus',state,'canConsultPaid',state='PAGANTE','coverageUntil',coverage,
  'planCode',c.commercial_snapshot#>>'{patientPlan,planCode}','providerPlanId',c.commercial_snapshot#>'{patientPlan,providerPlanId}','version',version);
end; $$;
drop index if exists private.eva_finance_checkout_intents_contract_idx;
