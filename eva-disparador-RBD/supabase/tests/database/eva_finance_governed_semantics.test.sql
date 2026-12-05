begin;

create extension if not exists pgtap with schema extensions;

select plan(27);

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values
  ('a1580000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'finance-semantic-maker@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('a1580000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'finance-semantic-checker@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('a1580000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'finance-semantic-c-level-without-manage@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
values
  ('a1580000-0000-0000-0000-000000000001', 'Finance semantic maker', 'finance-semantic-maker@example.test', true),
  ('a1580000-0000-0000-0000-000000000002', 'Finance semantic checker', 'finance-semantic-checker@example.test', true),
  ('a1580000-0000-0000-0000-000000000003', 'Finance semantic C-Level without manage', 'finance-semantic-c-level-without-manage@example.test', true)
on conflict (id) do update set active=true;

insert into public.crm_empresas (id,name,slug,active)
values ('a1580000-0000-0000-0000-000000000101','Finance governed semantics proof','finance-governed-semantics-proof',true)
on conflict (id) do update set active=true;

insert into public.crm_empresa_members (empresa_id,user_id,role,permissions,active)
values
  ('a1580000-0000-0000-0000-000000000101','a1580000-0000-0000-0000-000000000001','admin','{}'::jsonb,true),
  ('a1580000-0000-0000-0000-000000000101','a1580000-0000-0000-0000-000000000002','admin','{}'::jsonb,true),
  ('a1580000-0000-0000-0000-000000000101','a1580000-0000-0000-0000-000000000003','admin','{}'::jsonb,true)
on conflict (empresa_id,user_id) do update set active=true;

insert into public.user_roles(user_id,role)
values
  ('a1580000-0000-0000-0000-000000000001','c_level'),
  ('a1580000-0000-0000-0000-000000000002','c_level'),
  ('a1580000-0000-0000-0000-000000000003','c_level')
on conflict do nothing;

-- This isolated fixture switches the one audited owner between the distinct
-- maker/checker principals; production never receives this test-only helper.
create function pg_temp.select_fixture_owner(p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
  values (true, p_user_id, true, p_user_id, 'isolated finance semantics fixture owner')
  on conflict (singleton) do update set
    user_id = excluded.user_id,
    active = true,
    appointed_by = excluded.appointed_by,
    appointment_reason = excluded.appointment_reason;
end;
$$;

select pg_temp.select_fixture_owner('a1580000-0000-0000-0000-000000000001');

insert into private.eva_user_capability_overrides(empresa_id,user_id,capability,effect,reason)
values
  ('a1580000-0000-0000-0000-000000000101','a1580000-0000-0000-0000-000000000001','finance.management.manage','grant','isolated governed finance semantics maker fixture'),
  ('a1580000-0000-0000-0000-000000000101','a1580000-0000-0000-0000-000000000002','finance.management.manage','grant','isolated governed finance semantics checker fixture')
on conflict (empresa_id,user_id,capability) do update set effect=excluded.effect,reason=excluded.reason;

insert into public.eva_operational_records(
  id,empresa_id,domain,record_type,title,status,metadata
) values (
  'a1580000-0000-0000-0000-000000000201',
  'a1580000-0000-0000-0000-000000000101',
  'CRM','PROPOSAL','Unrelated CRM record','OPEN','{"fixture":"must-not-be-mutated-by-finance-semantics"}'::jsonb
)
on conflict (id) do update set
  domain=excluded.domain,record_type=excluded.record_type,title=excluded.title,status=excluded.status,metadata=excluded.metadata;

create function pg_temp.submit_and_approve(p_payload jsonb,p_key text)
returns jsonb
language plpgsql
as $$
declare v_submit jsonb; v_command_id uuid;
begin
  perform pg_temp.select_fixture_owner('a1580000-0000-0000-0000-000000000001');
  perform set_config('request.jwt.claims','{"sub":"a1580000-0000-0000-0000-000000000001","role":"authenticated"}',true);
  v_submit:=public.eva_command_submit(
    'a1580000-0000-0000-0000-000000000101',
    'finance.governed-semantics.upsert',
    'finance.governed_semantics',
    null,null,p_payload,'CLEVEL_DECISION',p_key,false
  );
  v_command_id:=(v_submit->'command'->>'id')::uuid;
  perform pg_temp.select_fixture_owner('a1580000-0000-0000-0000-000000000002');
  perform set_config('request.jwt.claims','{"sub":"a1580000-0000-0000-0000-000000000002","role":"authenticated"}',true);
  v_submit:=public.eva_command_approve(v_command_id,'independent checker approved canonical Eden finance semantics');
  perform pg_temp.select_fixture_owner('a1580000-0000-0000-0000-000000000001');
  return v_submit;
end;
$$;

select set_config('request.jwt.claims','{"sub":"a1580000-0000-0000-0000-000000000001","role":"authenticated"}',true);
set local role authenticated;

select is(
  (public.eva_command_submit(
    'a1580000-0000-0000-0000-000000000101','finance.governed-semantics.upsert','finance.governed_semantics',null,null,
    '{"title":"Maker checker proof","metadata":{"semanticKey":"YATTA_EQUITY","classification":"EQUITY_OWNERSHIP","status":"ACTIVE","sourceRef":"EDEN-FINANCE-BUSINESS-SEMANTICS-YATTA-MOBIPEDIDOS-20260817","version":1,"externalEffects":false,"definition":{"owners":[{"partyCode":"EDERSON_JUNIOR","shareBps":7500},{"partyCode":"DANIEL_ELIAS_FERREIRA","shareBps":2500}],"createsPayable":false}}}'::jsonb,
    'CLEVEL_DECISION','semantics-maker-checker-proof',false
  )->'command'->>'status'),
  'PENDING_APPROVAL',
  'governed finance semantics require approval even when the maker is C-Level'
);

select throws_ok(
  $$select public.eva_command_approve((select id from public.eva_commands where idempotency_key='semantics-maker-checker-proof'),'self approval')$$,
  '42501',
  'Finance governed semantics require a distinct maker and checker',
  '[HIGH_RISK:distribution_requires_close_reconciliation_tax_obligations_reserve_debt_maker_checker] maker cannot approve their own governed finance semantic'
);

select set_config('request.jwt.claims','{"sub":"a1580000-0000-0000-0000-000000000003","role":"authenticated"}',true);
select throws_ok(
  $$select public.eva_command_approve((select id from public.eva_commands where idempotency_key='semantics-maker-checker-proof'),'unprivileged C-Level approval')$$,
  '42501',
  'C-Level approval required in the same company context',
  -- Desde 20261026800000 a Diretoria (c_level membro) tem executive.read e enxerga
  -- o comando pela RLS de eva_commands; aprovar continua proibido.
  'a non-owner C-Level member cannot resolve a governed finance approval'
);

select pg_temp.select_fixture_owner('a1580000-0000-0000-0000-000000000001');
select set_config('request.jwt.claims','{"sub":"a1580000-0000-0000-0000-000000000001","role":"authenticated"}',true);
select is(
  (public.eva_command_submit(
    'a1580000-0000-0000-0000-000000000101','finance.governed-semantics.upsert','finance.governed_semantics',
    'a1580000-0000-0000-0000-000000000201',null,
    '{"title":"Attempt to overwrite CRM through aggregate id","metadata":{"semanticKey":"YATTA_EQUITY","classification":"EQUITY_OWNERSHIP","status":"ACTIVE","sourceRef":"test","version":1,"externalEffects":false,"definition":{"owners":[{"partyCode":"EDERSON_JUNIOR","shareBps":7500},{"partyCode":"DANIEL_ELIAS_FERREIRA","shareBps":2500}],"createsPayable":false}}}'::jsonb,
    'CLEVEL_DECISION','semantics-cross-domain-aggregate-id',false
  )->'command'->>'status'),
  'PENDING_APPROVAL',
  'a governed semantic targeting a cross-domain aggregate still requires an independent checker before any mutation'
);

select pg_temp.select_fixture_owner('a1580000-0000-0000-0000-000000000002');
select set_config('request.jwt.claims','{"sub":"a1580000-0000-0000-0000-000000000002","role":"authenticated"}',true);
select throws_ok(
  $$select public.eva_command_approve((select id from public.eva_commands where idempotency_key='semantics-cross-domain-aggregate-id'),'reject aggregate-id cross-domain target')$$,
  '42501',
  'Governed finance semantics may only mutate FINANCE/GOVERNED_SEMANTICS records in the same company',
  'governed finance semantics cannot overwrite a same-company CRM record through aggregate id'
);

select pg_temp.select_fixture_owner('a1580000-0000-0000-0000-000000000001');
select set_config('request.jwt.claims','{"sub":"a1580000-0000-0000-0000-000000000001","role":"authenticated"}',true);
select is(
  (public.eva_command_submit(
    'a1580000-0000-0000-0000-000000000101','finance.governed-semantics.upsert','finance.governed_semantics',null,null,
    '{"id":"a1580000-0000-0000-0000-000000000201","title":"Attempt to overwrite CRM through payload id","metadata":{"semanticKey":"YATTA_EQUITY","classification":"EQUITY_OWNERSHIP","status":"ACTIVE","sourceRef":"test","version":1,"externalEffects":false,"definition":{"owners":[{"partyCode":"EDERSON_JUNIOR","shareBps":7500},{"partyCode":"DANIEL_ELIAS_FERREIRA","shareBps":2500}],"createsPayable":false}}}'::jsonb,
    'CLEVEL_DECISION','semantics-cross-domain-payload-id',false
  )->'command'->>'status'),
  'PENDING_APPROVAL',
  'a governed semantic payload id is held for independent approval before mutation'
);

select pg_temp.select_fixture_owner('a1580000-0000-0000-0000-000000000002');
select set_config('request.jwt.claims','{"sub":"a1580000-0000-0000-0000-000000000002","role":"authenticated"}',true);
select throws_ok(
  $$select public.eva_command_approve((select id from public.eva_commands where idempotency_key='semantics-cross-domain-payload-id'),'reject payload-id cross-domain target')$$,
  '42501',
  'Governed finance semantics may only mutate FINANCE/GOVERNED_SEMANTICS records in the same company',
  'governed finance semantics cannot overwrite a same-company CRM record through payload id'
);

select is(
  (pg_temp.submit_and_approve(
    '{"title":"Yatta equity 75/25","metadata":{"semanticKey":"YATTA_EQUITY","classification":"EQUITY_OWNERSHIP","status":"ACTIVE","sourceRef":"EDEN-FINANCE-BUSINESS-SEMANTICS-YATTA-MOBIPEDIDOS-20260817","version":1,"externalEffects":false,"definition":{"owners":[{"partyCode":"EDERSON_JUNIOR","shareBps":7500},{"partyCode":"DANIEL_ELIAS_FERREIRA","shareBps":2500}],"createsPayable":false}}}'::jsonb,
    'semantics-yatta-equity'
  )->'command'->>'status'),
  'EXECUTED',
  '[HIGH_RISK:yatta_equity_ederson_75_daniel_25] only the canonical 75/25 ownership semantic is materialized through the Command Bus'
);

select throws_ok(
  $$select pg_temp.submit_and_approve('{
    "title":"Invalid Yatta equity","metadata":{"semanticKey":"YATTA_EQUITY","classification":"EQUITY_OWNERSHIP","status":"ACTIVE","sourceRef":"test","version":1,"externalEffects":false,"definition":{"owners":[{"partyCode":"EDERSON_JUNIOR","shareBps":5000},{"partyCode":"DANIEL_ELIAS_FERREIRA","shareBps":5000}],"createsPayable":false}}}'::jsonb,'semantics-yatta-equity-invalid')$$,
  '22023',
  'Invalid Yatta equity governed definition',
  'invalid Yatta ownership cannot be approved into the internal control plane'
);

select is(
  (pg_temp.submit_and_approve(
    '{"title":"Yatta distributable profit","metadata":{"semanticKey":"YATTA_DISTRIBUTABLE_PROFIT","classification":"PROFIT_DISTRIBUTION","status":"INTERNAL_PREPARATION_ONLY","sourceRef":"EDEN-FINANCE-BUSINESS-SEMANTICS-YATTA-MOBIPEDIDOS-20260817","version":1,"externalEffects":false,"definition":{"financialReserveBps":5000,"shareholderPoolBps":5000,"shareholderPoolSplit":{"edersonJuniorBps":7500,"danielEliasFerreiraBps":2500},"externalSettlementAllowed":false}}}'::jsonb,
    'semantics-yatta-distributable-profit'
  )->>'externalEffects')::boolean,
  false,
  '[HIGH_RISK:yatta_distributable_profit_50_reserve_50_shareholder_pool] 50/50 allocation remains an internal-only governed control'
);

select is(
  (pg_temp.submit_and_approve(
    '{"title":"MobiPedidos ownership","metadata":{"semanticKey":"MOBIPEDIDOS_OWNERSHIP","classification":"EQUITY_OWNERSHIP","status":"ACTIVE","sourceRef":"EDEN-FINANCE-BUSINESS-SEMANTICS-YATTA-MOBIPEDIDOS-20260817","version":1,"externalEffects":false,"definition":{"yatta":{"numerator":2,"denominator":3},"michael":{"numerator":1,"denominator":3},"createsPayable":false}}}'::jsonb,
    'semantics-mobipedidos-ownership'
  )->'command'->>'status'),
  'EXECUTED',
  '[HIGH_RISK:mobipedidos_yatta_two_thirds_michael_one_third] MobiPedidos ownership is stored as exact fractions, not a payment'
);

select is(
  (pg_temp.submit_and_approve(
    '{"title":"MobiPedidos debt to Yatta","metadata":{"semanticKey":"MOBIPEDIDOS_DEBT_TO_YATTA","classification":"INTERCOMPANY_REIMBURSABLE_CONTRIBUTION","status":"OPEN","sourceRef":"EDEN-FINANCE-BUSINESS-SEMANTICS-YATTA-MOBIPEDIDOS-20260817","version":1,"externalEffects":false,"definition":{"principalCents":1000000,"origin":{"edersonJuniorCents":500000,"danielEliasFerreiraCents":500000},"creditorScope":"YATTA","priorityBeforeProfitDistribution":true,"automaticSettlementAllowed":false}}}'::jsonb,
    'semantics-mobipedidos-debt'
  )->'command'->>'status'),
  'EXECUTED',
  '[HIGH_RISK:mobipedidos_debt_to_yatta_10000_5000_each_origin] the R$10k debt preserves its two R$5k origins and forbids automatic settlement'
);

select throws_ok(
  $$select pg_temp.submit_and_approve('{
    "title":"Invalid MobiPedidos debt","metadata":{"semanticKey":"MOBIPEDIDOS_DEBT_TO_YATTA","classification":"INTERCOMPANY_REIMBURSABLE_CONTRIBUTION","status":"OPEN","sourceRef":"test","version":1,"externalEffects":false,"definition":{"principalCents":1000000,"origin":{"edersonJuniorCents":1000000,"danielEliasFerreiraCents":0},"creditorScope":"YATTA","priorityBeforeProfitDistribution":true,"automaticSettlementAllowed":false}}}'::jsonb,'semantics-mobipedidos-debt-invalid')$$,
  '22023',
  'Invalid MobiPedidos debt governed definition',
  'a debt origin that does not preserve 5k plus 5k is rejected'
);

select is(
  (pg_temp.submit_and_approve(
    '{"title":"MobiMedical received net policy","metadata":{"semanticKey":"MOBIMEDICAL_RECEIVED_NET_30_70","classification":"REVENUE_ALLOCATION_POLICY","status":"APPROVED_PRINCIPLE","sourceRef":"EVA-FINAL-BUSINESS-RULES-20260818","version":1,"externalEffects":false,"definition":{"calculationBase":"CASH_RECEIVED_NET_OF_TAXES_AND_APPROVED_DEDUCTIONS","beforePaymentReconciliation":"PROJECTION_ONLY","afterReconciliation":"FREEZE_CALCULATION_SNAPSHOT","partyMapping":"APPROVED_PRODUCT_CONTRACT_CONFIGURATION","partyMappingEffectiveDatesRequired":true,"postingWithoutPartyMapping":false}}}'::jsonb,
    'semantics-mobimedical-received-net'
  )->'command'->>'status'),
  'EXECUTED',
  '[HIGH_RISK:mobimedical_30_70_net_received_principle_with_effective_party_mapping] 30/70 stays projection-only before reconciliation and requires effective party mapping'
);

select throws_ok(
  $$select pg_temp.submit_and_approve('{
    "title":"Invalid received net policy","metadata":{"semanticKey":"MOBIMEDICAL_RECEIVED_NET_30_70","classification":"REVENUE_ALLOCATION_POLICY","status":"APPROVED_PRINCIPLE","sourceRef":"test","version":1,"externalEffects":false,"definition":{"calculationBase":"CASH_RECEIVED_NET_OF_TAXES_AND_APPROVED_DEDUCTIONS","beforePaymentReconciliation":"PROJECTION_ONLY","afterReconciliation":"FREEZE_CALCULATION_SNAPSHOT","partyMapping":"UNRESOLVED","partyMappingEffectiveDatesRequired":true,"postingWithoutPartyMapping":false}}}'::jsonb,'semantics-mobimedical-received-net-invalid')$$,
  '22023',
  'Invalid MobiMedical received-net 30/70 governed definition',
  '30/70 policy cannot be approved with unknown party mapping'
);

select is(
  (pg_temp.submit_and_approve(
    '{"title":"Distribution waterfall","metadata":{"semanticKey":"DISTRIBUTION_WATERFALL","classification":"PROFIT_DISTRIBUTION","status":"INTERNAL_PREPARATION_ONLY","sourceRef":"EVA-FINAL-BUSINESS-RULES-20260818","version":1,"externalEffects":false,"definition":{"periodCloseRequired":true,"reconciliationRequired":true,"taxObligationsRequired":true,"reserveRequired":true,"debtRequired":true,"makerCheckerRequired":true,"externalSettlementAllowed":false}}}'::jsonb,
    'semantics-distribution-waterfall'
  )->'result'->'record'->>'record_type'),
  'GOVERNED_SEMANTICS',
  '[HIGH_RISK:distribution_requires_close_reconciliation_tax_obligations_reserve_debt_maker_checker] distribution control requires every close gate and produces only an internal record'
);

select throws_ok(
  $$select pg_temp.submit_and_approve('{
    "title":"Invalid distribution waterfall","metadata":{"semanticKey":"DISTRIBUTION_WATERFALL","classification":"PROFIT_DISTRIBUTION","status":"INTERNAL_PREPARATION_ONLY","sourceRef":"test","version":1,"externalEffects":false,"definition":{"periodCloseRequired":true,"reconciliationRequired":true,"taxObligationsRequired":true,"reserveRequired":true,"debtRequired":false,"makerCheckerRequired":true,"externalSettlementAllowed":false}}}'::jsonb,'semantics-distribution-waterfall-invalid')$$,
  '22023',
  'Invalid governed distribution waterfall definition',
  'distribution cannot bypass the debt gate'
);

select is(
  (pg_temp.submit_and_approve(
    '{"title":"MobiMedical manager compensation","metadata":{"semanticKey":"MOBIMEDICAL_MANAGER_COMPENSATION","classification":"MANAGEMENT_VARIABLE_COMPENSATION","status":"BASIS_DEFINITION_PENDING","sourceRef":"EDEN-FINANCE-BUSINESS-SEMANTICS-YATTA-MOBIPEDIDOS-20260817","version":1,"externalEffects":false,"definition":{"beneficiaryCode":"MICHAEL","roleCode":"GERENTE_COMERCIAL","rateBps":1000,"basis":"NET_PROFIT_MOBIMEDICAL","roleActiveRequired":true,"equity":false,"salesCommission":false,"definitivePostingAllowed":false}}}'::jsonb,
    'semantics-mobimedical-manager-compensation'
  )->'command'->>'status'),
  'EXECUTED',
  '[HIGH_RISK:michael_mobimedical_10_percent_net_profit_not_equity_not_commission][HIGH_RISK:michael_accounting_tax_base_pending_fail_closed] Michael rule is classified as role compensation; its accounting/tax basis is pending and definitive posting remains false'
);

select throws_ok(
  $$select pg_temp.submit_and_approve('{
    "title":"Invalid manager compensation","metadata":{"semanticKey":"MOBIMEDICAL_MANAGER_COMPENSATION","classification":"SALES_COMMISSION","status":"BASIS_DEFINITION_PENDING","sourceRef":"test","version":1,"externalEffects":false,"definition":{"beneficiaryCode":"MICHAEL","roleCode":"GERENTE_COMERCIAL","rateBps":1000,"basis":"NET_PROFIT_MOBIMEDICAL","roleActiveRequired":true,"equity":false,"salesCommission":true,"definitivePostingAllowed":false}}}'::jsonb,'semantics-manager-compensation-invalid')$$,
  '22023',
  'Invalid MobiMedical management compensation governed definition',
  'manager compensation cannot be reclassified as a sales commission'
);

select is(
  (pg_temp.submit_and_approve(
    '{"title":"Business financing pending details","metadata":{"semanticKey":"BUSINESS_FINANCING_40000","classification":"EXTERNAL_FINANCING_DEBT","status":"PENDING_DETAILS","sourceRef":"EVA-FINAL-BUSINESS-RULES-20260818","version":1,"externalEffects":false,"definition":{"principalInformedCents":4000000,"termsInvented":false,"definitivePostingAllowed":false,"externalSettlementAllowed":false}}}'::jsonb,
    'semantics-business-financing'
  )->'command'->>'status'),
  'EXECUTED',
  '[HIGH_RISK:business_financing_40000_pending_fail_closed] R$40k financing is representable only with pending details and no definitive posting'
);

select throws_ok(
  $$select pg_temp.submit_and_approve('{
    "title":"Invented financing terms","metadata":{"semanticKey":"BUSINESS_FINANCING_40000","classification":"EXTERNAL_FINANCING_DEBT","status":"PENDING_DETAILS","sourceRef":"test","version":1,"externalEffects":false,"definition":{"principalInformedCents":4000000,"termsInvented":true,"definitivePostingAllowed":false,"externalSettlementAllowed":false}}}'::jsonb,'semantics-business-financing-invalid')$$,
  '22023',
  'Invalid business financing governed definition',
  'R$40k financing rejects invented terms'
);

select is(
  (pg_temp.submit_and_approve(
    '{"title":"Seller closing cycles","metadata":{"semanticKey":"SELLER_CLOSING_CYCLES","classification":"SELLER_REMUNERATION_CLOSING_POLICY","status":"INTERNAL_PREPARATION_ONLY","sourceRef":"docs/eden/specs/eva-final-business-rules-20260818.yaml#seller_governance.closure_cycles","version":1,"externalEffects":false,"definition":{"pj":{"cycle":"MONDAY_TO_SUNDAY","closeDay":"MONDAY","payDay":"WEDNESDAY"},"clt":{"cycle":"MONTHLY","closeDay":"MONTH_END","payDay":"FIFTH_BUSINESS_DAY"},"paymentInstructionCreationAllowed":false,"externalSettlementAllowed":false}}}'::jsonb,
    'semantics-seller-closing-cycles'
  )->'command'->>'status'),
  'EXECUTED',
  '[HIGH_RISK:seller_pj_cycle_mon_sun_close_mon_pay_wed][HIGH_RISK:seller_clt_monthly_fifth_business_day] PJ and CLT closure cycles are versioned internal-only Command Bus semantics'
);

select throws_ok(
  $$select pg_temp.submit_and_approve('{
    "title":"Invalid seller cycle","metadata":{"semanticKey":"SELLER_CLOSING_CYCLES","classification":"SELLER_REMUNERATION_CLOSING_POLICY","status":"INTERNAL_PREPARATION_ONLY","sourceRef":"test","version":1,"externalEffects":false,"definition":{"pj":{"cycle":"MONDAY_TO_SUNDAY","closeDay":"MONDAY","payDay":"FRIDAY"},"clt":{"cycle":"MONTHLY","closeDay":"MONTH_END","payDay":"FIFTH_BUSINESS_DAY"},"paymentInstructionCreationAllowed":false,"externalSettlementAllowed":false}}}'::jsonb,'semantics-seller-closing-cycles-invalid')$$,
  '22023',
  'Invalid seller closing-cycle governed definition',
  'seller closing-cycle semantics reject a changed PJ pay day rather than creating a payment instruction'
);

select ok(
  not has_table_privilege('authenticated','public.eva_operational_records','INSERT')
  and not has_schema_privilege('authenticated','private','USAGE'),
  'browser cannot bypass the Command Bus or private semantic validator'
);

select is(
  (select external_effect from public.eva_command_catalog where command_type='finance.governed-semantics.upsert'),
  false,
  '[HIGH_RISK:sales_commission_real_off] governed finance semantics never authorize a commission payout or other external effect'
);

select is(
  (select count(*)::integer from public.eva_operational_records
   where empresa_id='a1580000-0000-0000-0000-000000000101'
     and record_type='GOVERNED_SEMANTICS'
     and amount_cents is not null),
  0,
  'governed semantics never create monetary amounts or a parallel ledger'
);

reset role;
select is(
  (select domain||'/'||record_type||'/'||title from public.eva_operational_records where id='a1580000-0000-0000-0000-000000000201'),
  'CRM/PROPOSAL/Unrelated CRM record',
  'cross-domain aggregate-id and payload-id denials leave the unrelated CRM record unchanged'
);
select * from finish();
rollback;
