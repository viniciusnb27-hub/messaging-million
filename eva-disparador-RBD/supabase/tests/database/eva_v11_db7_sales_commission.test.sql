begin;
create extension if not exists pgtap with schema extensions;
select plan(32);

-- DB7 surface and authority boundary.
select has_column('private','eva_sales_compensation_plans','production_metric','DB7 plan records the production metric');
select has_column('private','eva_sales_compensation_plans','max_multiplier_bps','DB7 plan requires an explicit multiplier cap');
select has_table('private','eva_sales_period_closings','DB7 period closing snapshot exists');
select has_table('private','eva_sales_commission_adjustments','DB7 reversal adjustment ledger exists');
select has_function('public','eva_sales_preview_seller_period',array['uuid','uuid','date','uuid'],'DB7 seller preview command exists');
select has_function('public','eva_sales_close_seller_period',array['uuid','uuid','date','uuid','text'],'DB7 seller close command exists');
select has_function('private','eva_sales_accrue_settlement_for_payment',array['uuid'],'DB7 settlement accrual helper exists');
select has_function('private','eva_sales_reverse_settlement_for_payment',array['uuid','text'],'DB7 reversal helper exists');
select has_trigger('public','eva_finance_receivables','trg_eva_sales_receivable_commission','DB7 receivable trigger is installed');
select ok(not has_function_privilege('authenticated','private.eva_sales_accrue_settlement_for_payment(uuid)','EXECUTE'),'browser cannot invoke private commission accrual');
select ok(not has_function_privilege('service_role','private.eva_sales_accrue_settlement_for_payment(uuid)','EXECUTE'),'service role cannot bypass checked DB7 command/trigger path');

-- Local-only deterministic fixtures. FK/trigger replication is disabled only while building the fixture;
-- all engine calls below execute with normal trigger semantics. Nothing leaves the disposable local DB.
set local session_replication_role = replica;

insert into auth.users(id) values
('00000000-0000-0000-0000-000000000702')
on conflict (id) do nothing;

insert into public.crm_empresas(id,name,slug,active) values (
  '00000000-0000-0000-0000-000000000701','DB7 Commission Test','db7-commission-test',true
) on conflict (id) do update set active=true;

insert into public.crm_empresa_members(empresa_id,user_id,role,active) values (
  '00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000702','seller',true
) on conflict (empresa_id,user_id) do update set role='seller',active=true;

insert into private.eva_sales_compensation_plans(
  id,empresa_id,code,name,version,employment_type,calculation_basis,base_rate_bps,
  threshold_cents,tier_step_cents,tier_step_multiplier_bps,settlement_receivable_count,
  payout_mode,status,active_from,production_metric,max_multiplier_bps
) values (
  '00000000-0000-0000-0000-000000000703','00000000-0000-0000-0000-000000000701',
  'golden','Golden seller plan',1,'clt','new_paid_mrr',0,1000000,500000,500,3,
  'receivable','active','2026-01-01','new_paid_mrr',11500
);

insert into private.eva_sales_seller_profiles(
  empresa_id,seller_user_id,employment_type,compensation_plan_id,active
) values (
  '00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000702',
  'clt','00000000-0000-0000-0000-000000000703',true
);

-- R$12k new paid MRR in January.
insert into public.eva_finance_contracts(
  id,empresa_id,customer_id,seller_user_id,contract_number,status,gross_amount_cents,billing_interval,payment_terms,legacy_source,legacy_id
) values (
  '00000000-0000-0000-0000-000000000712','00000000-0000-0000-0000-000000000701',
  '00000000-0000-0000-0000-000000000711','00000000-0000-0000-0000-000000000702',
  'GOLDEN-12K','active',1200000,'monthly','recurring','db7-golden',gen_random_uuid()::text
);
insert into public.eva_finance_payments(
  id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at
) values (
  '00000000-0000-0000-0000-000000000713','00000000-0000-0000-0000-000000000701',
  '00000000-0000-0000-0000-000000000714','fixture','golden-12k-1','confirmed',1200000,'2026-01-05 12:00:00+00'
);
insert into public.eva_finance_receivables(
  empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,status,available_at,source_contract_id
) values (
  '00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000713',
  1200000,0,1200000,'available','2026-01-05 12:00:00+00','00000000-0000-0000-0000-000000000712'
);

-- R$17k new paid MRR in February.
insert into public.eva_finance_contracts(
  id,empresa_id,customer_id,seller_user_id,contract_number,status,gross_amount_cents,billing_interval,payment_terms,legacy_source,legacy_id
) values (
  '00000000-0000-0000-0000-000000000722','00000000-0000-0000-0000-000000000701',
  '00000000-0000-0000-0000-000000000721','00000000-0000-0000-0000-000000000702',
  'GOLDEN-17K','active',1700000,'monthly','recurring','db7-golden',gen_random_uuid()::text
);
insert into public.eva_finance_payments(
  id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at
) values (
  '00000000-0000-0000-0000-000000000723','00000000-0000-0000-0000-000000000701',
  '00000000-0000-0000-0000-000000000724','fixture','golden-17k-1','confirmed',1700000,'2026-02-05 12:00:00+00'
);
insert into public.eva_finance_receivables(
  empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,status,available_at,source_contract_id
) values (
  '00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000723',
  1700000,0,1700000,'available','2026-02-05 12:00:00+00','00000000-0000-0000-0000-000000000722'
);

-- Cap case: R$30k new paid MRR would imply 120%, but this plan caps at 115%.
insert into public.eva_finance_contracts(
  id,empresa_id,customer_id,seller_user_id,contract_number,status,gross_amount_cents,billing_interval,payment_terms,legacy_source,legacy_id
) values (
  '00000000-0000-0000-0000-000000000732','00000000-0000-0000-0000-000000000701',
  '00000000-0000-0000-0000-000000000731','00000000-0000-0000-0000-000000000702',
  'GOLDEN-CAP','active',3000000,'monthly','recurring','db7-golden',gen_random_uuid()::text
);
insert into public.eva_finance_payments(
  id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at
) values (
  '00000000-0000-0000-0000-000000000733','00000000-0000-0000-0000-000000000701',
  '00000000-0000-0000-0000-000000000734','fixture','golden-cap-1','confirmed',3000000,'2026-03-05 12:00:00+00'
);
insert into public.eva_finance_receivables(
  empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,status,available_at,source_contract_id
) values (
  '00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000733',
  3000000,0,3000000,'available','2026-03-05 12:00:00+00','00000000-0000-0000-0000-000000000732'
);

-- Settlement fixture with four confirmed receivables; only the first three may vest entitlement.
insert into public.eva_finance_contracts(
  id,empresa_id,customer_id,seller_user_id,contract_number,status,gross_amount_cents,billing_interval,payment_terms,legacy_source,legacy_id
) values (
  '00000000-0000-0000-0000-000000000740','00000000-0000-0000-0000-000000000701',
  '00000000-0000-0000-0000-000000000739','00000000-0000-0000-0000-000000000702',
  'GOLDEN-3X','active',1200000,'monthly','recurring','db7-golden',gen_random_uuid()::text
);
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at) values
('00000000-0000-0000-0000-000000000741','00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000751','fixture','golden-3x-1','confirmed',1200000,'2026-04-01 12:00:00+00'),
('00000000-0000-0000-0000-000000000742','00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000752','fixture','golden-3x-2','confirmed',1200000,'2026-05-01 12:00:00+00'),
('00000000-0000-0000-0000-000000000743','00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000753','fixture','golden-3x-3','confirmed',1200000,'2026-06-01 12:00:00+00'),
('00000000-0000-0000-0000-000000000744','00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000754','fixture','golden-3x-4','confirmed',1200000,'2026-07-01 12:00:00+00');
insert into public.eva_finance_receivables(empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,status,available_at,source_contract_id) values
('00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000741',1200000,0,1200000,'available','2026-04-01 12:00:00+00','00000000-0000-0000-0000-000000000740'),
('00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000742',1200000,0,1200000,'available','2026-05-01 12:00:00+00','00000000-0000-0000-0000-000000000740'),
('00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000743',1200000,0,1200000,'available','2026-06-01 12:00:00+00','00000000-0000-0000-0000-000000000740'),
('00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000744',1200000,0,1200000,'available','2026-07-01 12:00:00+00','00000000-0000-0000-0000-000000000740');
insert into private.eva_sales_commission_entitlements(
  id,empresa_id,seller_user_id,period_month,plan_id,plan_version,production_cents,excess_cents,multiplier_bps,
  entitlement_cents,settlement_receivable_count,status,contract_id,source_first_payment_id,first_payment_at,
  contract_production_cents,contract_excess_cents,production_sequence
) values (
  '00000000-0000-0000-0000-000000000745','00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000702',
  '2026-04-01','00000000-0000-0000-0000-000000000703',1,1200000,200000,10000,200000,3,'vesting',
  '00000000-0000-0000-0000-000000000740','00000000-0000-0000-0000-000000000741','2026-04-01 12:00:00+00',
  1200000,200000,1
);

-- keep session_replication_role=replica for synthetic DB7 fixtures
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000702',true);

-- Golden R$12k case: R$2k excess at 100% => R$2k entitlement.
select is((public.eva_sales_preview_seller_period('00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000702','2026-01-01','00000000-0000-0000-0000-000000000703')->>'totalProductionCents')::bigint,1200000::bigint,'R$12k production is measured as new paid MRR');
select is((public.eva_sales_preview_seller_period('00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000702','2026-01-01','00000000-0000-0000-0000-000000000703')->>'excessCents')::bigint,200000::bigint,'R$12k leaves R$2k commissionable excess after R$10k threshold');
select is((public.eva_sales_preview_seller_period('00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000702','2026-01-01','00000000-0000-0000-0000-000000000703')->>'multiplierBps')::integer,10000,'R$12k uses 100% multiplier');
select is((public.eva_sales_preview_seller_period('00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000702','2026-01-01','00000000-0000-0000-0000-000000000703')->>'totalEntitlementCents')::bigint,200000::bigint,'[HIGH_RISK:seller_commission_payable_after_reconciled_payment] R$12k yields R$2k entitlement');

-- Golden R$17k case: R$7k excess, one full R$5k tier => 105% => R$7,350.
select is((public.eva_sales_preview_seller_period('00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000702','2026-02-01','00000000-0000-0000-0000-000000000703')->>'excessCents')::bigint,700000::bigint,'R$17k leaves R$7k commissionable excess');
select is((public.eva_sales_preview_seller_period('00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000702','2026-02-01','00000000-0000-0000-0000-000000000703')->>'multiplierBps')::integer,10500,'R$17k uses 105% multiplier');
select is((public.eva_sales_preview_seller_period('00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000702','2026-02-01','00000000-0000-0000-0000-000000000703')->>'totalEntitlementCents')::bigint,735000::bigint,'R$17k yields R$7,350 entitlement');
select is((public.eva_sales_preview_seller_period('00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000702','2026-03-01','00000000-0000-0000-0000-000000000703')->>'multiplierBps')::integer,11500,'explicit max multiplier caps the seller tier');

delete from public.crm_empresa_members
where empresa_id='00000000-0000-0000-0000-000000000701'
  and user_id='00000000-0000-0000-0000-000000000702';
select throws_ok(
  $$select public.eva_sales_preview_seller_period('00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000702','2026-01-01','00000000-0000-0000-0000-000000000703')$$,
  '42501', 'Sem acesso ao preview de comissao',
  'missing company membership is denied by the commission preview guard'
);

insert into public.crm_empresa_members(empresa_id,user_id,role,active) values (
  '00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000702','seller',false
);
select throws_ok(
  $$select public.eva_sales_preview_seller_period('00000000-0000-0000-0000-000000000701','00000000-0000-0000-0000-000000000702','2026-01-01','00000000-0000-0000-0000-000000000703')$$,
  '42501', 'Sem acesso ao preview de comissao',
  'inactive company membership is denied by the commission preview guard'
);

update public.crm_empresa_members set active=true
where empresa_id='00000000-0000-0000-0000-000000000701'
  and user_id='00000000-0000-0000-0000-000000000702';

-- Exactly three receivables, deterministic remainder on the third.
select ok((private.eva_sales_accrue_settlement_for_payment('00000000-0000-0000-0000-000000000741')->>'accrued')::boolean,'first receivable accrues seller settlement');
select ok((private.eva_sales_accrue_settlement_for_payment('00000000-0000-0000-0000-000000000742')->>'accrued')::boolean,'second receivable accrues seller settlement');
select ok((private.eva_sales_accrue_settlement_for_payment('00000000-0000-0000-0000-000000000743')->>'accrued')::boolean,'third receivable accrues seller settlement');
select is((select count(*)::integer from private.eva_sales_commission_settlements where entitlement_id='00000000-0000-0000-0000-000000000745'),3,'exactly three seller settlements are persisted');
select is((select array_agg(amount_cents order by sequence_number) from private.eva_sales_commission_settlements where entitlement_id='00000000-0000-0000-0000-000000000745'),array[66666::bigint,66666::bigint,66668::bigint],'R$2k entitlement splits across exactly three receivables with deterministic remainder');
select is((private.eva_sales_accrue_settlement_for_payment('00000000-0000-0000-0000-000000000744')->>'reason'),'outside_first_three_receivables','fourth receivable cannot accrue seller commission');
select is((select status from private.eva_sales_commission_entitlements where id='00000000-0000-0000-0000-000000000745'),'earned','[HIGH_RISK:seller_commission_payable_after_reconciled_payment] entitlement becomes earned only after the third receivable');

-- Reversal is compensating and idempotent: second attempt adds nothing.
select ok((private.eva_sales_reverse_settlement_for_payment('00000000-0000-0000-0000-000000000742','golden reversal')->>'reversed')::boolean,'first payment reversal creates compensating state');
select is((private.eva_sales_reverse_settlement_for_payment('00000000-0000-0000-0000-000000000742','duplicate reversal')->>'reason'),'settlement_not_found','second reversal is a no-op');
select is((select count(*)::integer from private.eva_sales_commission_adjustments where settlement_id=(select id from private.eva_sales_commission_settlements where entitlement_id='00000000-0000-0000-0000-000000000745' and sequence_number=2)),1,'reversal adjustment is idempotent');
select is((select count(*)::integer from private.eva_finance_management_entries where event_key like 'seller_commission_reversal:%' and contract_id='00000000-0000-0000-0000-000000000740'),1,'[HIGH_RISK:financial_unknown_reserve_and_reconcile_no_blind_retry] DRE compensating reversal entry is posted exactly once');

select * from finish();
rollback;
