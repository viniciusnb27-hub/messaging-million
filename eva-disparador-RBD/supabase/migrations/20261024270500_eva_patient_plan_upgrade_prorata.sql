-- Upgrade a qualquer momento com valor proporcional (pedido do dono,
-- 24/10/2026; MobiMedical, planos pessoais Individual … Familiar + 2).
--
-- No portal, o titular escolhe "quantas vidas a mais?" e vê:
--  (a) o valor proporcional a pagar agora: para cada ciclo já pago e ainda
--      não terminado, (mensal novo - mensal atual) x dias restantes / dias do
--      ciclo, arredondado ao centavo (metade para cima), em dias de São Paulo,
--      hoje incluído (private.eva_patient_plan_prorata_cents; mesmo cálculo de
--      src/lib/patient-plan-pricing.ts);
--  (b) o mensal novo dos próximos ciclos.
-- Confirmando, o banco cria o pedido, uma parcela avulsa do proporcional
-- (legacy_source eva_patient_plan_upgrade, número 100000+n, fora da numeração
-- dos ciclos 1..1201) e a cobrança PIX avulsa dela no Asaas pela fila que já
-- existe para multa e fatura pós-paga (eva_finance_contract_provider_charges,
-- tipo PLAN_UPGRADE). A Edge do checkout gera o PIX na hora; o
-- asaas-payment-inbox-worker reconcilia o que ficar UNKNOWN.
--
-- O PIX pago é lançado como recebível do contrato, sem correlação e sem
-- direito clínico novo (eva_finance_contract_receivables_inbox_process). A
-- parcela virando paga aplica o upgrade (gatilho): o plano efetivo do contrato
-- passa ao novo (as vagas novas abrem; LSX recebe o plano novo pela
-- reconciliação, porque a versão financeira muda), a assinatura na Eva passa
-- a esperar o mensal novo (inclusive as cobranças futuras já geradas) e fica
-- pendente a atualização do valor da assinatura no Asaas, feita pelo mesmo
-- worker (POST /subscriptions/{id}, value + updatePendingPayments).
--
-- O snapshot do contrato aceito continua imutável (prova da venda): o plano
-- efetivo é o último upgrade aplicado (private.eva_patient_plan_effective) e
-- os leitores de capacidade/plano passam a usá-lo (remendos por fragmento
-- exato abaixo; definição inesperada aborta a migration).
--
-- Regras:
-- * só o titular de plano pessoal, pré-pago, mensal, ativo, com o ciclo de hoje
--   pago e a assinatura criada no Asaas; nenhum ciclo em atraso;
-- * só para mais vidas (diminuir continua no próximo ciclo,
--   eva_patient_plan_change_request); Familiar + 1/+ 2 só com a flag
--   eva.patient_plan_family_extra;
-- * um upgrade aberto por contrato (índice único): nunca dois PIX ao mesmo
--   tempo; depois de pago, outro upgrade no mesmo ciclo cobra só a nova
--   diferença;
-- * o PIX vence no dia do pedido; o pedido não pago fecha depois do dia
--   seguinte ao vencimento (ou no fim do ciclo, o que vier antes): a parcela é cancelada e
--   um pagamento tardio fica retido na caixa do Asaas para estorno manual;
-- * idempotente pela chave do portal; o valor mostrado vai junto e, se mudou
--   (virou o dia), o pedido é recusado (patient_plan_upgrade_quote_changed);
-- * cortesia (Frente B, eva_clinic_courtesy_*): sem ciclo pago não há
--   proporcional; contratar ao fim da cortesia é a compra normal.
--
-- Tudo desligado: flag eva.patient_plan_upgrade_prorata (padrão off). Com a
-- flag off o portal não mostra nada e as RPCs recusam. O PIX só sai com a
-- permissão de efeitos do checkout que já existe (EVA_ASAAS_CHECKOUT_*).
-- Nenhuma chamada a provedor, segredo ou cobrança nesta migration.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.patient_plan_upgrade_prorata',false)
on conflict(flag_key) do nothing;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('patient.plan.upgrade.request','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,false),
 ('patient.plan.upgrade.apply','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,false)
on conflict(command_type) do nothing;

create table private.eva_patient_plan_upgrades (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
 product_id uuid not null references public.eva_products(id) on delete restrict,
 contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
 subscription_id uuid not null references private.eva_patient_plan_subscriptions(id) on delete restrict,
 installment_id uuid not null unique references public.eva_finance_installments(id) on delete restrict,
 from_plan_code text not null check(from_plan_code in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1')),
 from_total_lives integer not null check(from_total_lives between 1 and 4),
 from_monthly_cents bigint not null check(from_monthly_cents>0),
 to_plan_code text not null check(to_plan_code in ('DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')),
 to_offer_id uuid not null references public.eva_finance_offers(id) on delete restrict,
 to_total_lives integer not null check(to_total_lives between 2 and 5),
 to_provider_plan_id integer not null check(to_provider_plan_id in (204,206)),
 to_monthly_cents bigint not null check(to_monthly_cents>0),
 quoted_on date not null,
 cycle_end date not null,
 quote jsonb not null check(jsonb_typeof(quote)='object'),
 prorata_cents bigint not null check(prorata_cents>0),
 due_date date not null,
 expires_on date not null,
 status text not null default 'AWAITING_PAYMENT' check(status in ('AWAITING_PAYMENT','APPLIED','EXPIRED','REVIEW')),
 applied_at timestamptz,
 closed_at timestamptz,
 review_reason text check(review_reason is null or review_reason ~ '^[a-z0-9_]{1,80}$'),
 -- Asaas subscription value after the upgrade is paid (worker).
 provider_sync_status text check(provider_sync_status in ('PENDING','DISPATCHING','DONE','REVIEW')),
 provider_lease_id uuid,
 provider_lease_until timestamptz,
 provider_attempts integer not null default 0 check(provider_attempts>=0),
 provider_error_code text check(provider_error_code is null or provider_error_code ~ '^[a-z0-9_]{1,80}$'),
 provider_synced_at timestamptz,
 requested_by uuid not null references auth.users(id) on delete restrict,
 request_command_id uuid not null unique references public.eva_commands(id) on delete restrict,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 check(to_total_lives>from_total_lives and to_monthly_cents>from_monthly_cents),
 check(cycle_end>quoted_on and due_date>=quoted_on and expires_on>=due_date and expires_on<=cycle_end),
 check((status='APPLIED')=(applied_at is not null)),
 check(status<>'AWAITING_PAYMENT' or (closed_at is null and applied_at is null)),
 check(status not in ('EXPIRED','REVIEW') or closed_at is not null),
 check((provider_sync_status is null)=(status<>'APPLIED')),
 check((provider_sync_status='DISPATCHING')=(provider_lease_id is not null and provider_lease_until is not null)),
 check((provider_sync_status='DONE')=(provider_synced_at is not null))
);
create unique index eva_patient_plan_upgrades_one_open
 on private.eva_patient_plan_upgrades(contract_id) where status='AWAITING_PAYMENT';
create index eva_patient_plan_upgrades_contract_applied
 on private.eva_patient_plan_upgrades(contract_id,applied_at desc) where status='APPLIED';
create index eva_patient_plan_upgrades_provider_sync
 on private.eva_patient_plan_upgrades(empresa_id,provider_sync_status) where provider_sync_status in ('PENDING','DISPATCHING');
alter table private.eva_patient_plan_upgrades enable row level security;
create policy eva_patient_plan_upgrades_no_direct_access on private.eva_patient_plan_upgrades
 for all using (false) with check (false);
revoke all on private.eva_patient_plan_upgrades from public,anon,authenticated,service_role;

-- The prorated PIX rides the existing one-off charge queue.
alter table private.eva_finance_contract_provider_charges drop constraint eva_finance_contract_provider_charges_kind_check;
alter table private.eva_finance_contract_provider_charges add constraint eva_finance_contract_provider_charges_kind_check
 check(kind in ('CONTRACT_FINE','POSTPAID_INVOICE','PLAN_UPGRADE'));

-- SECURITY INVOKER helpers (no grant): only the SECURITY DEFINER RPCs and
-- triggers below call them, with their owner's rights.
create function private.eva_patient_plan_upgrade_enabled(p_empresa_id uuid)
returns boolean language sql stable security invoker set search_path='' as $$
 select private.eva_patient_plan_flag(p_empresa_id,'eva.patient_plan_upgrade_prorata');
$$;
revoke all on function private.eva_patient_plan_upgrade_enabled(uuid) from public,anon,authenticated,service_role;

-- round(difference x remaining / days), half up, integers only.
create function private.eva_patient_plan_prorata_cents(p_difference_cents bigint,p_remaining_days integer,p_cycle_days integer)
returns bigint language plpgsql immutable security invoker set search_path='' as $$
begin
 if p_difference_cents is null or p_remaining_days is null or p_cycle_days is null or p_difference_cents<0
  or p_cycle_days<=0 or p_remaining_days<0 or p_remaining_days>p_cycle_days then
  raise exception 'patient_plan_prorata_invalid' using errcode='22023'; end if;
 return (2*p_difference_cents*p_remaining_days+p_cycle_days)/(2*p_cycle_days);
end; $$;
revoke all on function private.eva_patient_plan_prorata_cents(bigint,integer,integer) from public,anon,authenticated,service_role;

-- The plan the contract has now: the last applied upgrade, else the accepted snapshot.
create function private.eva_patient_plan_effective(p_contract_id uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(
  (select jsonb_build_object('planCode',u.to_plan_code,'totalLives',u.to_total_lives,'providerPlanId',u.to_provider_plan_id,
    'monthlyCents',u.to_monthly_cents,'upgradeId',u.id)
   from private.eva_patient_plan_upgrades u where u.contract_id=p_contract_id and u.status='APPLIED'
   order by u.applied_at desc,u.id desc limit 1),
  (select jsonb_build_object('planCode',c.commercial_snapshot#>>'{patientPlan,planCode}',
    'totalLives',(c.commercial_snapshot#>>'{patientPlan,totalLives}')::integer,
    'providerPlanId',c.commercial_snapshot#>'{patientPlan,providerPlanId}',
    'monthlyCents',(select s.amount_cents from private.eva_patient_plan_subscriptions s where s.contract_id=c.id),'upgradeId',null)
   from public.eva_finance_contracts c where c.id=p_contract_id));
$$;
revoke all on function private.eva_patient_plan_effective(uuid) from public,anon,authenticated,service_role;

create function private.eva_patient_plan_upgrade_contract_eligible(p_contract_id uuid)
returns boolean language sql stable security invoker set search_path='' as $$
 select exists(select 1 from public.eva_finance_contracts c
  where c.id=p_contract_id and c.status='active' and c.cancelled_at is null and c.billing_mode='PREPAID'
   and c.billing_interval='monthly' and c.commercial_snapshot ? 'patientPlan'
   and coalesce(c.commercial_snapshot#>>'{patientPlan,payerKind}','person')='person'
   and coalesce(private.eva_patient_plan_effective(c.id)->>'planCode','') in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2'));
$$;
revoke all on function private.eva_patient_plan_upgrade_contract_eligible(uuid) from public,anon,authenticated,service_role;

-- Quote of one target plan on a São Paulo day. Paid cycles are the RECEIVED
-- periods; the cycle is [due date, coverage end) in São Paulo dates.
create function private.eva_patient_plan_upgrade_quote(p_contract_id uuid,p_plan_code text,p_today date)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare c public.eva_finance_contracts; s private.eva_patient_plan_subscriptions; eff jsonb; t private.eva_patient_plan_offer_terms;
 product uuid; diff bigint; lines jsonb:='[]'::jsonb; total bigint:=0; cyc record; covered boolean:=false; cycle_end date; reason text;
 amount bigint;
begin
 select * into c from public.eva_finance_contracts where id=p_contract_id;
 product:=(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid;
 select * into s from private.eva_patient_plan_subscriptions where contract_id=c.id;
 eff:=private.eva_patient_plan_effective(c.id);
 select terms.* into t from private.eva_patient_plan_offer_terms terms
  where terms.empresa_id=c.empresa_id and terms.product_id=product and terms.plan_code=p_plan_code
   and terms.plan_code in ('DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')
   and (terms.plan_code not like 'FAMILY_PLUS_%' or private.eva_patient_plan_flag(terms.empresa_id,'eva.patient_plan_family_extra'))
   and terms.offer_id=private.eva_patient_plan_current_offer_id(terms.empresa_id,terms.product_id,terms.plan_code);
 if t.offer_id is null or s.id is null or t.total_lives<=(eff->>'totalLives')::integer or t.amount_cents<=s.amount_cents then
  return jsonb_build_object('planCode',p_plan_code,'allowed',false,'reason','UNAVAILABLE'); end if;
 diff:=t.amount_cents-s.amount_cents;
 for cyc in select p.due_date cycle_start,(p.coverage_until at time zone 'America/Sao_Paulo')::date cycle_stop
  from private.eva_patient_plan_subscription_periods p
  where p.subscription_id=s.id and p.status='RECEIVED' and (p.coverage_until at time zone 'America/Sao_Paulo')::date>p_today
  order by p.due_date
 loop
  if cyc.cycle_stop<=cyc.cycle_start then continue; end if;
  if cyc.cycle_start<=p_today then covered:=true; end if;
  amount:=private.eva_patient_plan_prorata_cents(diff,cyc.cycle_stop-greatest(p_today,cyc.cycle_start),cyc.cycle_stop-cyc.cycle_start);
  lines:=lines||jsonb_build_array(jsonb_build_object('start',cyc.cycle_start,'end',cyc.cycle_stop,'cycleDays',cyc.cycle_stop-cyc.cycle_start,
   'remainingDays',cyc.cycle_stop-greatest(p_today,cyc.cycle_start),'amountCents',amount));
  total:=total+amount; cycle_end:=greatest(cycle_end,cyc.cycle_stop);
 end loop;
 reason:=case
  when s.status<>'CREATED' or s.provider_subscription_id is null then 'SUBSCRIPTION_UNAVAILABLE'
  when not covered or total<=0 or exists(select 1 from private.eva_patient_plan_subscription_periods p
   where p.subscription_id=s.id and p.status='OVERDUE') then 'PAYMENT_REQUIRED'
  when exists(select 1 from private.eva_patient_plan_upgrades u where u.contract_id=c.id and u.status='AWAITING_PAYMENT') then 'UPGRADE_PENDING'
  else null end;
 return jsonb_build_object('planCode',t.plan_code,'offerId',t.offer_id,'totalLives',t.total_lives,'providerPlanId',t.provider_plan_id,
  'monthlyCents',t.amount_cents,'currentMonthlyCents',s.amount_cents,'differenceCents',diff,'today',p_today,'cycleEnd',cycle_end,
  'lines',lines,'prorataCents',case when reason in ('PAYMENT_REQUIRED','SUBSCRIPTION_UNAVAILABLE') then null else total end,
  'allowed',reason is null,'reason',reason);
end; $$;
revoke all on function private.eva_patient_plan_upgrade_quote(uuid,text,date) from public,anon,authenticated,service_role;

-- An unpaid request closes the day after its PIX due date (or at the end of
-- the cycle): its installment is cancelled, so a late payment is held for a
-- manual refund instead of applying an old quote.
create function private.eva_patient_plan_upgrade_expire(p_empresa_id uuid,p_contract_id uuid)
returns integer language plpgsql security invoker set search_path='' as $$
declare u private.eva_patient_plan_upgrades; today date:=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date; n integer:=0;
begin
 for u in select * from private.eva_patient_plan_upgrades
  where empresa_id=p_empresa_id and (p_contract_id is null or contract_id=p_contract_id)
   and status='AWAITING_PAYMENT' and expires_on<today
  order by id for update skip locked
 loop
  update public.eva_finance_installments set status='cancelled',updated_at=now()
   where id=u.installment_id and status in ('pending','overdue');
  if not found then continue; end if;
  -- A PIX never sent stops here; one already in Asaas stays for reconciliation only.
  update private.eva_finance_contract_provider_charges set status='REVIEW',mode=null,lease_id=null,lease_until=null,
   last_error_code='plan_upgrade_expired',updated_at=now() where installment_id=u.installment_id and status='PENDING';
  update private.eva_patient_plan_upgrades set status='EXPIRED',closed_at=now(),updated_at=now() where id=u.id;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
  values(u.empresa_id,u.product_id,'finance.contract',u.contract_id,'patient.plan.upgrade.expired','FINANCE_CONTROL',
   jsonb_build_object('upgradeId',u.id,'installmentId',u.installment_id,'prorataCents',u.prorata_cents));
  n:=n+1;
 end loop;
 return n;
end; $$;
revoke all on function private.eva_patient_plan_upgrade_expire(uuid,uuid) from public,anon,authenticated,service_role;

-- The PIX goes to the holder: the finance customer phone, else the lead
-- contact, else the phone of the holder's own portal identity (the same
-- fallback the plan checkout uses).
create function private.eva_patient_plan_holder_phone(p_contract_id uuid)
returns text language sql stable security invoker set search_path='' as $$
 select coalesce(
  (select nullif(btrim(cu.phone),'') from public.eva_finance_contracts c join public.eva_finance_customers cu on cu.id=c.customer_id and cu.empresa_id=c.empresa_id where c.id=p_contract_id),
  (select nullif(btrim(l.contact_number),'') from public.eva_finance_contracts c join public.crm_leads l on l.id=c.source_lead_id and l.empresa_id=c.empresa_id where c.id=p_contract_id),
  (select nullif(btrim(ip.phone),'') from public.eva_finance_contracts c
    join public.eva_client_auth_links al on al.client_id=c.source_lead_id and al.empresa_id=c.empresa_id and al.status='ACTIVE'
    join public.eva_identity_profiles ip on ip.user_id=al.user_id
   where c.id=p_contract_id and nullif(btrim(ip.phone),'') is not null order by al.user_id limit 1));
$$;
revoke all on function private.eva_patient_plan_holder_phone(uuid) from public,anon,authenticated,service_role;

create function private.eva_patient_plan_upgrade_pending(p_contract_id uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('upgradeId',u.id,'toPlanCode',u.to_plan_code,'prorataCents',u.prorata_cents,'monthlyCents',u.to_monthly_cents,
  'dueDate',u.due_date,'cycleEnd',u.cycle_end,'chargeStatus',g.status,
  'paymentUrl',case when g.status='CREATED' then g.payment_url end)
 from private.eva_patient_plan_upgrades u
 left join private.eva_finance_contract_provider_charges g on g.installment_id=u.installment_id
 where u.contract_id=p_contract_id and u.status='AWAITING_PAYMENT';
$$;
revoke all on function private.eva_patient_plan_upgrade_pending(uuid) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (the two patient RPCs): contracts, subscriptions, periods,
-- offer terms and upgrades are private; each acts only for the contract buyer
-- behind the BFF proof (private.eva_patient_contract_holder).
create function public.eva_patient_plan_upgrade_context(p_contract_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; eff jsonb; today date:=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
 options jsonb:='[]'::jsonb; q jsonb; code text; cycle_end date;
begin
 c:=private.eva_patient_contract_holder(p_contract_id);
 if not private.eva_patient_plan_upgrade_enabled(c.empresa_id) or not private.eva_patient_plan_upgrade_contract_eligible(c.id) then
  return jsonb_build_object('enabled',false,'externalEffects',false); end if;
 perform private.eva_patient_plan_upgrade_expire(c.empresa_id,c.id);
 eff:=private.eva_patient_plan_effective(c.id);
 foreach code in array array['DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2'] loop
  q:=private.eva_patient_plan_upgrade_quote(c.id,code,today);
  if q->>'reason' is distinct from 'UNAVAILABLE' then
   options:=options||jsonb_build_array(jsonb_build_object('planCode',q->>'planCode','totalLives',(q->>'totalLives')::integer,
    'monthlyCents',(q->>'monthlyCents')::bigint,'prorataCents',q->'prorataCents','allowed',(q->>'allowed')::boolean,'reason',q->'reason'));
   cycle_end:=coalesce(cycle_end,(q->>'cycleEnd')::date);
  end if;
 end loop;
 return jsonb_build_object('enabled',true,'currentPlanCode',eff->>'planCode','currentTotalLives',(eff->>'totalLives')::integer,
  'currentMonthlyCents',(eff->>'monthlyCents')::bigint,'today',today,'cycleEnd',cycle_end,'options',options,
  'pending',private.eva_patient_plan_upgrade_pending(c.id),'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_upgrade_context(uuid) from public,anon,service_role;
grant execute on function public.eva_patient_plan_upgrade_context(uuid) to authenticated;

create function public.eva_patient_plan_upgrade_request(p_contract_id uuid,p_plan_code text,p_expected_prorata_cents bigint,p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); c public.eva_finance_contracts; s private.eva_patient_plan_subscriptions; prior public.eva_commands;
 payload jsonb; result jsonb; q jsonb; eff jsonb; product uuid; command_id uuid:=gen_random_uuid(); upgrade_id uuid:=gen_random_uuid();
 installment_id uuid; installment_no integer; today date:=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
 open_upgrade private.eva_patient_plan_upgrades;
begin
 c:=private.eva_patient_contract_holder(p_contract_id);
 if not coalesce(private.eva_patient_principal_mutation_allowed(uid),false) then
  raise exception 'patient_contract_access_denied' using errcode='42501'; end if;
 if not private.eva_patient_plan_upgrade_enabled(c.empresa_id) then
  raise exception 'patient_plan_upgrade_disabled' using errcode='42501'; end if;
 if coalesce(p_plan_code,'') not in ('DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')
  or p_expected_prorata_cents is null or p_expected_prorata_cents<=0
  or coalesce(p_idempotency_key,'') !~ '^[A-Za-z0-9_-]{16,100}$' then
  raise exception 'patient_plan_upgrade_invalid' using errcode='22023'; end if;
 select * into c from public.eva_finance_contracts where id=c.id for update;
 product:=(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid;
 payload:=jsonb_build_object('contractId',c.id,'planCode',p_plan_code,'expectedProrataCents',p_expected_prorata_cents);
 select * into prior from public.eva_commands where empresa_id=c.empresa_id and command_type='patient.plan.upgrade.request' and idempotency_key=p_idempotency_key;
 if prior.id is not null then
  if prior.payload is distinct from payload or prior.actor_user_id is distinct from uid then
   raise exception 'patient_plan_upgrade_idempotency_conflict' using errcode='23505'; end if;
  return prior.result||jsonb_build_object('pending',private.eva_patient_plan_upgrade_pending(c.id),'replayed',true);
 end if;
 if not private.eva_patient_plan_upgrade_contract_eligible(c.id) then
  raise exception 'patient_plan_upgrade_unavailable' using errcode='42501'; end if;
 perform private.eva_patient_plan_upgrade_expire(c.empresa_id,c.id);
 select * into open_upgrade from private.eva_patient_plan_upgrades where contract_id=c.id and status='AWAITING_PAYMENT';
 if open_upgrade.id is not null then
  -- The same choice again (another tab, a lost answer): the same PIX, never a second one.
  if open_upgrade.to_plan_code=p_plan_code and open_upgrade.prorata_cents=p_expected_prorata_cents then
   return jsonb_build_object('requested',true,'upgradeId',open_upgrade.id,'empresaId',c.empresa_id,'toPlanCode',open_upgrade.to_plan_code,
    'prorataCents',open_upgrade.prorata_cents,'monthlyCents',open_upgrade.to_monthly_cents,
    'pending',private.eva_patient_plan_upgrade_pending(c.id),'externalEffects',false,'replayed',true);
  end if;
  raise exception 'patient_plan_upgrade_pending' using errcode='42501';
 end if;
 q:=private.eva_patient_plan_upgrade_quote(c.id,p_plan_code,today);
 if not coalesce((q->>'allowed')::boolean,false) then
  raise exception 'patient_plan_upgrade_unavailable' using errcode='42501'; end if;
 if (q->>'prorataCents')::bigint<>p_expected_prorata_cents then
  raise exception 'patient_plan_upgrade_quote_changed' using errcode='40001'; end if;
 select * into strict s from private.eva_patient_plan_subscriptions where contract_id=c.id for update;
 eff:=private.eva_patient_plan_effective(c.id);
 select 100000+count(*)::integer+1 into installment_no from private.eva_patient_plan_upgrades where contract_id=c.id;
 insert into public.eva_finance_installments(empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
 values(c.empresa_id,c.id,installment_no,today,(q->>'prorataCents')::bigint,'pending','eva_patient_plan_upgrade',upgrade_id::text)
 returning id into installment_id;
 result:=jsonb_build_object('requested',true,'upgradeId',upgrade_id,'empresaId',c.empresa_id,'toPlanCode',p_plan_code,
  'prorataCents',(q->>'prorataCents')::bigint,'monthlyCents',(q->>'monthlyCents')::bigint,'externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,result,actor_user_id)
 values(command_id,c.empresa_id,product,'patient.plan.upgrade.request','finance.contract',c.id,p_idempotency_key,payload,
  'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',result,uid);
 insert into private.eva_patient_plan_upgrades(id,empresa_id,product_id,contract_id,subscription_id,installment_id,from_plan_code,from_total_lives,
  from_monthly_cents,to_plan_code,to_offer_id,to_total_lives,to_provider_plan_id,to_monthly_cents,quoted_on,cycle_end,quote,prorata_cents,
  due_date,expires_on,requested_by,request_command_id)
 values(upgrade_id,c.empresa_id,product,c.id,s.id,installment_id,eff->>'planCode',(eff->>'totalLives')::integer,s.amount_cents,
  p_plan_code,(q->>'offerId')::uuid,(q->>'totalLives')::integer,(q->>'providerPlanId')::integer,(q->>'monthlyCents')::bigint,today,
  (q->>'cycleEnd')::date,q,(q->>'prorataCents')::bigint,today,least(today+1,(q->>'cycleEnd')::date),uid,command_id);
 insert into private.eva_finance_contract_provider_charges(empresa_id,contract_id,installment_id,kind,account_ref,external_reference,amount_cents,due_date)
 values(c.empresa_id,c.id,installment_id,'PLAN_UPGRADE',s.account_ref,'eva-contract-charge:'||installment_id::text,(q->>'prorataCents')::bigint,today);
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(c.empresa_id,product,'finance.contract',c.id,'patient.plan.upgrade.requested','FINANCE_CONTROL',
  jsonb_build_object('upgradeId',upgrade_id,'fromPlanCode',eff->>'planCode','toPlanCode',p_plan_code,
   'prorataCents',(q->>'prorataCents')::bigint,'monthlyCents',(q->>'monthlyCents')::bigint,'cycleEnd',q->>'cycleEnd'),command_id,uid);
 return result||jsonb_build_object('pending',private.eva_patient_plan_upgrade_pending(c.id));
end; $$;
revoke all on function public.eva_patient_plan_upgrade_request(uuid,text,bigint,text) from public,anon,service_role;
grant execute on function public.eva_patient_plan_upgrade_request(uuid,text,bigint,text) to authenticated;

-- The checkout Edge issues the prorated PIX right away for the holder who
-- asked (service role + native proof). Same lease rules as the worker:
-- PENDING may POST once; UNKNOWN or an expired lease reconciles by GET only.
create function public.eva_patient_plan_upgrade_charge_claim(p_actor_user_id uuid,p_input jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u private.eva_patient_plan_upgrades; g private.eva_finance_contract_provider_charges; c public.eva_finance_contracts;
 cu public.eva_finance_customers; v_doc text; v_phone text; v_mode text; v_lease uuid:=gen_random_uuid();
begin
 if auth.role() is distinct from 'service_role' or jsonb_typeof(p_input) is distinct from 'object'
  or not coalesce(private.eva_patient_plan_native_actor(p_actor_user_id,p_input),false)
  or coalesce(p_input->>'upgradeId','') !~ '^[0-9a-f-]{36}$' or coalesce(p_input->>'accountRef','') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
  raise exception 'patient_plan_upgrade_access_denied' using errcode='42501'; end if;
 select * into u from private.eva_patient_plan_upgrades where id=(p_input->>'upgradeId')::uuid for update;
 select * into c from public.eva_finance_contracts where id=u.contract_id;
 if u.id is null or u.requested_by is distinct from p_actor_user_id
  or not exists(select 1 from public.eva_client_auth_links l where l.empresa_id=c.empresa_id and l.client_id=c.source_lead_id
   and l.user_id=p_actor_user_id and l.status='ACTIVE') then
  raise exception 'patient_plan_upgrade_access_denied' using errcode='42501'; end if;
 select * into g from private.eva_finance_contract_provider_charges where installment_id=u.installment_id for update;
 if g.id is null or g.account_ref is distinct from p_input->>'accountRef' then
  raise exception 'patient_plan_upgrade_access_denied' using errcode='42501'; end if;
 if g.status='CREATED' then
  return jsonb_build_object('status','CREATED','upgradeId',u.id,'paymentUrl',g.payment_url,'paymentId',g.provider_payment_id,'externalEffects',false); end if;
 if u.status<>'AWAITING_PAYMENT' then
  return jsonb_build_object('status',u.status,'upgradeId',u.id,'externalEffects',false); end if;
 -- The Edge reads the outcome of its own dispatch without taking a new lease.
 if p_input->>'readOnly'='true' then
  return jsonb_build_object('status',case g.status when 'DISPATCHING' then 'IN_PROGRESS' when 'PENDING' then 'IN_PROGRESS' else g.status end,
   'upgradeId',u.id,'externalEffects',false); end if;
 if g.status='REVIEW' or g.attempts>=10 then
  return jsonb_build_object('status','REVIEW','upgradeId',u.id,'externalEffects',false); end if;
 if g.status='DISPATCHING' and g.lease_until>=now() then
  return jsonb_build_object('status','IN_PROGRESS','upgradeId',u.id,'externalEffects',false); end if;
 select * into cu from public.eva_finance_customers where id=c.customer_id and empresa_id=c.empresa_id;
 v_doc:=regexp_replace(coalesce(cu.document,''),'[^0-9]','','g');
 v_phone:=private.eva_patient_plan_holder_phone(c.id);
 if cu.id is null or nullif(btrim(cu.legal_name),'') is null or v_doc !~ '^([0-9]{11}|[0-9]{14})$' or v_phone is null then
  update private.eva_finance_contract_provider_charges set status='REVIEW',mode=null,lease_id=null,lease_until=null,
   last_error_code='customer_identity_incomplete',updated_at=now() where id=g.id;
  return jsonb_build_object('status','REVIEW','upgradeId',u.id,'externalEffects',false);
 end if;
 v_mode:=case when g.status='PENDING' then 'DISPATCH' else 'RECONCILE' end;
 update private.eva_finance_contract_provider_charges set status='DISPATCHING',mode=v_mode,lease_id=v_lease,
  lease_until=now()+interval '5 minutes',attempts=attempts+1,updated_at=now() where id=g.id;
 return jsonb_build_object('status',v_mode,'upgradeId',u.id,'externalEffects',false,'task',jsonb_build_object('taskId',g.id,'leaseId',v_lease,
  'mode',v_mode,'kind',g.kind,'installmentId',g.installment_id,'externalReference',g.external_reference,'amountCents',g.amount_cents,
  'dueDate',g.due_date,'customer',jsonb_build_object('legalName',btrim(cu.legal_name),'document',v_doc,'phone',v_phone)));
end; $$;
revoke all on function public.eva_patient_plan_upgrade_charge_claim(uuid,jsonb) from public,anon,authenticated;
grant execute on function public.eva_patient_plan_upgrade_charge_claim(uuid,jsonb) to service_role;

-- The prorated PIX was received (its installment became paid): the upgrade
-- takes effect. Errors never abort the receivable posting that fired it: the
-- request goes to REVIEW with the reason and a data quality issue.
create function private.eva_patient_plan_upgrade_apply(p_upgrade_id uuid)
returns void language plpgsql security invoker set search_path='' as $$
declare u private.eva_patient_plan_upgrades; c public.eva_finance_contracts; s private.eva_patient_plan_subscriptions;
 cmd uuid:=gen_random_uuid(); reason text; v_state text;
begin
 select * into u from private.eva_patient_plan_upgrades where id=p_upgrade_id for update;
 if u.id is null or u.status='APPLIED' then return; end if;
 select * into c from public.eva_finance_contracts where id=u.contract_id for update;
 select * into s from private.eva_patient_plan_subscriptions where id=u.subscription_id for update;
 reason:=case
  when u.status<>'AWAITING_PAYMENT' then 'paid_after_close'
  when c.cancelled_at is not null or c.status<>'active' then 'paid_after_contract_cancelled'
  when s.status='CANCELLED' then 'paid_after_subscription_cancelled'
  when exists(select 1 from private.eva_patient_plan_upgrades newer where newer.contract_id=u.contract_id and newer.status='APPLIED'
   and newer.to_total_lives>=u.to_total_lives) then 'superseded_by_applied_upgrade'
  else null end;
 if reason is null then
  begin
   update private.eva_patient_plan_upgrades set status='APPLIED',applied_at=now(),provider_sync_status='PENDING',updated_at=now() where id=u.id;
   update private.eva_patient_plan_subscriptions set amount_cents=u.to_monthly_cents,version=version+1,updated_at=now() where id=s.id;
   -- Charges of later cycles already issued by Asaas move to the new monthly
   -- (the worker sends updatePendingPayments); paid cycles never change.
   update private.eva_finance_asaas_payment_correlations k set expected_amount_cents=u.to_monthly_cents
    from private.eva_patient_plan_subscription_periods p join public.eva_finance_installments n on n.id=p.installment_id
    where k.installment_id=n.id and p.subscription_id=s.id and p.status='PENDING' and n.status in ('pending','overdue')
     and n.due_date>=u.cycle_end and not exists(select 1 from public.eva_finance_payments pay where pay.installment_id=n.id and pay.status='confirmed');
   update public.eva_finance_installments n set amount_cents=u.to_monthly_cents,updated_at=now()
    from private.eva_patient_plan_subscription_periods p
    where p.installment_id=n.id and p.subscription_id=s.id and p.status='PENDING' and n.status in ('pending','overdue')
     and n.due_date>=u.cycle_end and not exists(select 1 from public.eva_finance_payments pay where pay.installment_id=n.id and pay.status='confirmed');
   insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
   values(cmd,u.empresa_id,u.product_id,'patient.plan.upgrade.apply','finance.contract',u.contract_id,'patient-plan-upgrade-apply:'||u.id,
    jsonb_build_object('upgradeId',u.id,'toPlanCode',u.to_plan_code,'monthlyCents',u.to_monthly_cents),'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',u.requested_by);
   insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
   values(u.empresa_id,u.product_id,'finance.contract',u.contract_id,'patient.plan.upgrade.applied','FINANCE_CONTROL',
    jsonb_build_object('upgradeId',u.id,'fromPlanCode',u.from_plan_code,'toPlanCode',u.to_plan_code,'totalLives',u.to_total_lives,
     'providerPlanId',u.to_provider_plan_id,'monthlyCents',u.to_monthly_cents,'prorataCents',u.prorata_cents),cmd,u.requested_by);
   perform private.eva_patient_plan_subscription_record(s.id,'upgrade-applied',jsonb_build_object('upgradeId',u.id,'amountCents',u.to_monthly_cents));
   perform private.eva_patient_plan_project_contract(c.id);
   return;
  exception when others then
   get stacked diagnostics v_state=returned_sqlstate;
   if left(v_state,2) in ('40','53','54','55','57','58','XX') then raise; end if;
   reason:='apply_failed_'||lower(v_state);
  end;
 end if;
 update private.eva_patient_plan_upgrades set status='REVIEW',review_reason=reason,closed_at=coalesce(closed_at,now()),updated_at=now() where id=u.id;
 insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
 values(u.empresa_id,u.product_id,'patient.plan.upgrade',u.id,'patient_plan_upgrade_paid_not_applied','ERROR',
  jsonb_build_object('contractId',u.contract_id,'installmentId',u.installment_id,'prorataCents',u.prorata_cents,'reason',reason))
 on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
end; $$;
revoke all on function private.eva_patient_plan_upgrade_apply(uuid) from public,anon,authenticated,service_role;

-- SECURITY DEFINER: fired by the receivable posting (service role) and must
-- write private finance records no API role can reach.
create function private.eva_patient_plan_upgrade_paid()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 perform private.eva_patient_plan_upgrade_apply(u.id) from private.eva_patient_plan_upgrades u where u.installment_id=new.id;
 return new;
end; $$;
revoke all on function private.eva_patient_plan_upgrade_paid() from public,anon,authenticated,service_role;
create trigger eva_patient_plan_upgrade_paid after update of status on public.eva_finance_installments
 for each row when (new.legacy_source='eva_patient_plan_upgrade' and new.status='paid' and old.status is distinct from 'paid')
 execute function private.eva_patient_plan_upgrade_paid();

-- Worker (asaas-payment-inbox-worker): expire stale requests, then lease the
-- Asaas subscription value updates of applied upgrades. The value sent is the
-- subscription's current monthly, so two upgrades end with the latest value.
create function public.eva_patient_plan_upgrade_provider_claim(p_empresa_id uuid,p_product_id uuid,p_account_ref text,p_limit integer default 10)
returns jsonb language plpgsql security definer set search_path='' as $$
declare expired integer; tasks jsonb:='[]'::jsonb; u private.eva_patient_plan_upgrades; s private.eva_patient_plan_subscriptions; v_lease uuid;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
 if p_empresa_id is null or p_product_id is null or coalesce(p_account_ref,'') !~ '^[^[:space:][:cntrl:]]{1,255}$'
  or p_limit is null or p_limit not between 1 and 50 then
  raise exception 'plan_upgrade_claim_invalid' using errcode='22023'; end if;
 expired:=private.eva_patient_plan_upgrade_expire(p_empresa_id,null);
 update private.eva_patient_plan_upgrades set provider_sync_status='REVIEW',provider_lease_id=null,provider_lease_until=null,
  provider_error_code=coalesce(provider_error_code,'attempts_exhausted'),updated_at=now()
 where empresa_id=p_empresa_id and provider_attempts>=10
  and (provider_sync_status='PENDING' or (provider_sync_status='DISPATCHING' and provider_lease_until<now()));
 for u in select x.* from private.eva_patient_plan_upgrades x
  join private.eva_patient_plan_subscriptions sub on sub.id=x.subscription_id
  where x.empresa_id=p_empresa_id and x.product_id=p_product_id and sub.account_ref=p_account_ref
   and (x.provider_sync_status='PENDING' or (x.provider_sync_status='DISPATCHING' and x.provider_lease_until<now()))
  order by x.applied_at,x.id for update of x skip locked limit p_limit
 loop
  select * into strict s from private.eva_patient_plan_subscriptions where id=u.subscription_id;
  if s.status='CANCELLED' or s.provider_subscription_id is null then
   update private.eva_patient_plan_upgrades set provider_sync_status='REVIEW',provider_error_code='subscription_unavailable',updated_at=now() where id=u.id;
   continue;
  end if;
  v_lease:=gen_random_uuid();
  update private.eva_patient_plan_upgrades set provider_sync_status='DISPATCHING',provider_lease_id=v_lease,
   provider_lease_until=now()+interval '5 minutes',provider_attempts=provider_attempts+1,updated_at=now() where id=u.id;
  tasks:=tasks||jsonb_build_array(jsonb_build_object('taskId',u.id,'leaseId',v_lease,'providerSubscriptionId',s.provider_subscription_id,
   'providerCustomerId',s.provider_customer_id,'externalReference',s.external_reference,'amountCents',s.amount_cents));
 end loop;
 return jsonb_build_object('expired',expired,'subscriptions',tasks,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_upgrade_provider_claim(uuid,uuid,text,integer) from public,anon,authenticated;
grant execute on function public.eva_patient_plan_upgrade_provider_claim(uuid,uuid,text,integer) to service_role;

-- UPDATED: Asaas echoed the subscription's current monthly. RETRY: send
-- again on the next run (the same value is harmless). MANUAL: Asaas
-- contradicts Eva's record; a person decides.
create function public.eva_patient_plan_upgrade_provider_finish(p_task_id uuid,p_lease_id uuid,p_outcome text,p_receipt jsonb default null,p_error_code text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u private.eva_patient_plan_upgrades; s private.eva_patient_plan_subscriptions;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
 if p_outcome is null or p_outcome not in ('UPDATED','RETRY','MANUAL')
  or (p_error_code is not null and p_error_code !~ '^[a-z0-9_]{1,80}$') then
  raise exception 'plan_upgrade_finish_invalid' using errcode='22023'; end if;
 select * into u from private.eva_patient_plan_upgrades where id=p_task_id for update;
 if u.id is not null and u.provider_sync_status='DONE' and p_outcome='UPDATED' then
  return jsonb_build_object('taskId',u.id,'status','DONE','replayed',true,'externalEffects',false); end if;
 if u.id is null or u.provider_sync_status<>'DISPATCHING' or u.provider_lease_id is distinct from p_lease_id then
  raise exception 'plan_upgrade_lease_lost' using errcode='42501'; end if;
 select * into strict s from private.eva_patient_plan_subscriptions where id=u.subscription_id;
 if p_outcome='UPDATED' then
  if jsonb_typeof(p_receipt) is distinct from 'object' or p_receipt->>'subscriptionId' is distinct from s.provider_subscription_id then
   raise exception 'plan_upgrade_receipt_invalid' using errcode='22023'; end if;
  -- Another upgrade was applied after the lease: send the newer value next run.
  if (p_receipt->>'amountCents')::bigint is distinct from s.amount_cents then
   update private.eva_patient_plan_upgrades set provider_sync_status='PENDING',provider_lease_id=null,provider_lease_until=null,
    provider_error_code='value_superseded',updated_at=now() where id=u.id;
  else
   update private.eva_patient_plan_upgrades set provider_sync_status='DONE',provider_lease_id=null,provider_lease_until=null,
    provider_error_code=null,provider_synced_at=now(),updated_at=now()
   where subscription_id=s.id and status='APPLIED' and provider_sync_status in ('PENDING','DISPATCHING')
    and (id=u.id or provider_sync_status='PENDING');
   perform private.eva_patient_plan_subscription_record(s.id,'provider-value-updated',jsonb_build_object('upgradeId',u.id,'amountCents',s.amount_cents));
  end if;
 elsif p_outcome='RETRY' then
  update private.eva_patient_plan_upgrades set provider_sync_status='PENDING',provider_lease_id=null,provider_lease_until=null,
   provider_error_code=p_error_code,updated_at=now() where id=u.id;
 else
  update private.eva_patient_plan_upgrades set provider_sync_status='REVIEW',provider_lease_id=null,provider_lease_until=null,
   provider_error_code=coalesce(p_error_code,'provider_review'),updated_at=now() where id=u.id;
  insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
  values(u.empresa_id,u.product_id,'patient.plan.upgrade',u.id,'patient_plan_upgrade_subscription_value_review','ERROR',
   jsonb_build_object('contractId',u.contract_id,'subscriptionId',s.id,'amountCents',s.amount_cents,'errorCode',p_error_code))
  on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
 end if;
 select * into u from private.eva_patient_plan_upgrades where id=u.id;
 return jsonb_build_object('taskId',u.id,'status',u.provider_sync_status,'replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_upgrade_provider_finish(uuid,uuid,text,jsonb,text) from public,anon,authenticated;
grant execute on function public.eva_patient_plan_upgrade_provider_finish(uuid,uuid,text,jsonb,text) to service_role;

-- Readers of the plan move to the effective plan. Exact fragments; OID,
-- owner, grants and security attributes must stay the same.
create function private.eva_patient_plan_upgrade_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'patient_plan_upgrade_definition_mismatch: %',p_target; end if;
 execute replace(d,p_old,p_new);
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'patient_plan_upgrade_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_patient_plan_upgrade_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

-- Capacity: dependent vacancy, dependent claim, coverage projection.
select private.eva_patient_plan_upgrade_patch('public.eva_patient_plan_dependent_slot_assign(uuid,integer,text,text)',
 $old$if p_slot_no>=(c.commercial_snapshot#>>'{patientPlan,totalLives}')::integer$old$,
 $new$if p_slot_no>=(private.eva_patient_plan_effective(c.id)->>'totalLives')::integer$new$);
select private.eva_patient_plan_upgrade_patch('public.eva_patient_plan_claim_dependent()',
 $old$or s.slot_no>=(contract.commercial_snapshot#>>'{patientPlan,totalLives}')::integer then$old$,
 $new$or s.slot_no>=(private.eva_patient_plan_effective(contract.id)->>'totalLives')::integer then$new$);
select private.eva_patient_plan_upgrade_patch('private.eva_patient_plan_project_contract(uuid)',
 $old$capacity:=(c.commercial_snapshot#>>'{patientPlan,totalLives}')::integer;$old$,
 $new$capacity:=(private.eva_patient_plan_effective(c.id)->>'totalLives')::integer;$new$);

-- Portal: plan and vacancies of the holder's contracts.
select private.eva_patient_plan_upgrade_patch('public.eva_patient_plan_self_context()',
 $old$'contracts',coalesce((select jsonb_agg(jsonb_build_object('contractId',c.id,'planCode',c.commercial_snapshot#>>'{patientPlan,planCode}',
  'dependentSlots',(c.commercial_snapshot#>>'{patientPlan,totalLives}')::integer-1,'status',c.status))$old$,
 $new$'contracts',coalesce((select jsonb_agg(jsonb_build_object('contractId',c.id,'planCode',private.eva_patient_plan_effective(c.id)->>'planCode',
  'dependentSlots',(private.eva_patient_plan_effective(c.id)->>'totalLives')::integer-1,'status',c.status))$new$);
select private.eva_patient_plan_upgrade_patch('public.eva_patient_plan_financial_context()',
 $old$select coalesce(jsonb_agg(jsonb_build_object('contractId',c.id,'planCode',c.commercial_snapshot#>>'{patientPlan,planCode}',$old$,
 $new$select coalesce(jsonb_agg(jsonb_build_object('contractId',c.id,'planCode',private.eva_patient_plan_effective(c.id)->>'planCode',$new$);
select private.eva_patient_plan_upgrade_patch('public.eva_patient_plan_financial_context()',
 $old$'amountCents',c.gross_amount_cents,$old$,
 $new$'amountCents',case when private.eva_patient_plan_effective(c.id)->>'upgradeId' is not null
   then (private.eva_patient_plan_effective(c.id)->>'monthlyCents')::bigint else c.gross_amount_cents end,$new$);
-- The prorated PIX is not the next monthly due date.
select private.eva_patient_plan_upgrade_patch('public.eva_patient_plan_financial_context()',
 $old$(select min(n.due_date) from public.eva_finance_installments n where n.contract_id=c.id and n.status in ('pending','overdue','partial'))$old$,
 $new$(select min(n.due_date) from public.eva_finance_installments n where n.contract_id=c.id and n.status in ('pending','overdue','partial')
    and n.legacy_source is distinct from 'eva_patient_plan_upgrade')$new$);

-- Finance state: an unpaid prorated PIX never makes the holder late (it
-- expires instead); the applied upgrade is the plan sent to LSX.
select private.eva_patient_plan_upgrade_patch('private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)',
 $old$n.due_date<(pg_catalog.now() at time zone 'America/Sao_Paulo')::date and n.status in ('pending','overdue','partial'))$old$,
 $new$n.due_date<(pg_catalog.now() at time zone 'America/Sao_Paulo')::date and n.status in ('pending','overdue','partial')
    and n.legacy_source is distinct from 'eva_patient_plan_upgrade')$new$);

-- Next-cycle change (20261023142000) starts from the effective plan.
select private.eva_patient_plan_upgrade_patch('private.eva_patient_plan_change_options(uuid)',
 $old$from_lives:=(c.commercial_snapshot#>>'{patientPlan,totalLives}')::integer;$old$,
 $new$from_lives:=(private.eva_patient_plan_effective(c.id)->>'totalLives')::integer;$new$);
select private.eva_patient_plan_upgrade_patch('private.eva_patient_plan_change_options(uuid)',
 $old$when t.plan_code=c.commercial_snapshot#>>'{patientPlan,planCode}' then 'CURRENT_PLAN'$old$,
 $new$when t.plan_code=private.eva_patient_plan_effective(c.id)->>'planCode' then 'CURRENT_PLAN'$new$);
select private.eva_patient_plan_upgrade_patch('public.eva_patient_plan_change_context(uuid)',
 $old$'currentPlanCode',c.commercial_snapshot#>>'{patientPlan,planCode}',$old$,
 $new$'currentPlanCode',private.eva_patient_plan_effective(c.id)->>'planCode',$new$);
select private.eva_patient_plan_upgrade_patch('public.eva_patient_plan_change_request(uuid,text,text)',
 $old$values(c.empresa_id,product,c.id,c.commercial_snapshot#>>'{patientPlan,planCode}',p_plan_code,$old$,
 $new$values(c.empresa_id,product,c.id,private.eva_patient_plan_effective(c.id)->>'planCode',p_plan_code,$new$);

-- The worker reconciles or issues an upgrade PIX with the same phone fallback.
select private.eva_patient_plan_upgrade_patch('public.eva_finance_contract_provider_claim(uuid,uuid,text,integer)',
 $old$    if cu.id is null or nullif(btrim(cu.legal_name),'') is null or v_doc !~ '^([0-9]{11}|[0-9]{14})$' or v_phone is null then$old$,
 $new$    if v_phone is null and g.kind='PLAN_UPGRADE' then v_phone:=private.eva_patient_plan_holder_phone(c.id); end if;
    if cu.id is null or nullif(btrim(cu.legal_name),'') is null or v_doc !~ '^([0-9]{11}|[0-9]{14})$' or v_phone is null then$new$);

-- Subscription events: a charge issued before the upgrade keeps the amount of
-- its own installment (a late refund of an old cycle is not a mismatch).
select private.eva_patient_plan_upgrade_patch('private.eva_patient_plan_subscription_inbox(uuid)',
 $old$or s.amount_cents is distinct from (i.normalized_event->>'grossAmountCents')::bigint$old$,
 $new$or (s.amount_cents is distinct from (i.normalized_event->>'grossAmountCents')::bigint
   and not exists(select 1 from private.eva_patient_plan_subscription_periods op
    join public.eva_finance_installments oi on oi.id=op.installment_id
    where op.subscription_id=s.id and op.account_ref=i.account_ref and op.provider_payment_id=i.normalized_event->>'paymentId'
     and oi.amount_cents=(i.normalized_event->>'grossAmountCents')::bigint))$new$);

drop function private.eva_patient_plan_upgrade_patch(regprocedure,text,text);

-- Clinical finance state: the plan of an upgraded contract is the applied
-- upgrade (LSX 204/206); the version changes so the reconciliation sends it.
-- A dependent on vacancy 3 or 4 of an upgraded Familiar + 1/+ 2 is an extra
-- person (eva.patient_plan_family_extra_lsx still decides the LSX enrollment).
alter function private.eva_patient_plan_financial_state(uuid,uuid,uuid) rename to eva_patient_plan_financial_state_before_upgrade;
revoke all on function private.eva_patient_plan_financial_state_before_upgrade(uuid,uuid,uuid) from public,anon,authenticated,service_role;
create function private.eva_patient_plan_financial_state(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb:=private.eva_patient_plan_financial_state_before_upgrade(p_empresa_id,p_product_id,p_client_id);
 u private.eva_patient_plan_upgrades;
begin
 if state->>'contractId' is null or state->>'financialStatus'='CANCELADO' then return state; end if;
 select * into u from private.eva_patient_plan_upgrades where contract_id=(state->>'contractId')::uuid and status='APPLIED'
  order by applied_at desc,id desc limit 1;
 if u.id is null then return state; end if;
 state:=state||jsonb_build_object('planCode',u.to_plan_code,'upgradeId',u.id,
  'version',encode(extensions.digest(jsonb_build_object('upgradeId',u.id,'innerVersion',state->>'version')::text,'sha256'),'hex'));
 if state->'providerPlanId' is not null and state->'providerPlanId'<>'null'::jsonb then
  state:=state||jsonb_build_object('providerPlanId',u.to_provider_plan_id); end if;
 if state->>'role'='dependent' and u.to_plan_code like 'FAMILY_PLUS_%' and exists(select 1 from private.eva_patient_plan_slots slot
  where slot.contract_id=u.contract_id and slot.beneficiary_client_id=p_client_id and slot.slot_no>=3) then
  state:=state||jsonb_build_object('extraLife',true); end if;
 return state;
end; $$;
revoke all on function private.eva_patient_plan_financial_state(uuid,uuid,uuid) from public,anon,authenticated,service_role;

notify pgrst,'reload schema';
commit;
