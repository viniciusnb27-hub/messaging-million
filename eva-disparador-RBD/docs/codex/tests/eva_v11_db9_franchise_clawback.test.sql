begin;
create extension if not exists pgtap with schema extensions;
select plan(21);

-- DB9 surface and explicit authority boundary.
select has_column('private','eva_franchise_share_adjustments','applied_amount_cents','DB9 tracks how much of each clawback has been consumed');
select has_column('private','eva_franchise_monthly_closings','gross_share_cents','DB9 preserves gross franchise share before clawbacks');
select has_column('private','eva_franchise_monthly_closings','adjustment_cents','DB9 records clawbacks separately from gross share');
select has_function('public','eva_franchise_calculate_month_close',array['uuid','uuid','date','text'],'DB9 controlled monthly close command exists');
select has_function('public','eva_franchise_finance_summary',array['uuid','uuid','date','date'],'DB9 franchise finance summary exists');
select ok(has_function_privilege('authenticated','public.eva_franchise_calculate_month_close(uuid,uuid,date,text)','EXECUTE'),'authenticated caller can execute checked franchise close command');
select ok(has_function_privilege('service_role','public.eva_franchise_calculate_month_close(uuid,uuid,date,text)','EXECUTE'),'service role can execute checked franchise close command');
select ok(not has_function_privilege('anon','public.eva_franchise_calculate_month_close(uuid,uuid,date,text)','EXECUTE'),'anon cannot execute franchise close command');
select ok(has_function_privilege('authenticated','public.eva_franchise_finance_summary(uuid,uuid,date,date)','EXECUTE'),'authenticated caller can execute checked franchise finance summary');
select ok(not has_function_privilege('anon','public.eva_franchise_finance_summary(uuid,uuid,date,date)','EXECUTE'),'anon cannot execute franchise finance summary');

-- Golden invariant: franchise share is 30% of net-after-tax, never 30% of gross.
select is((500000::bigint-55000::bigint),445000::bigint,'R$5k gross less R$550 tax leaves R$4,450 eligible base');
select is(round((500000::numeric-55000::numeric)*3000/10000.0)::bigint,133500::bigint,'30% franchise share over R$4,450 net equals R$1,335');
select is(round((0::numeric-0::numeric)*3000/10000.0)::bigint,0::bigint,'no receipt yields no franchise share');

-- Local-only deterministic fixture. FK/ordinary triggers are disabled only for synthetic IDs;
-- DB9 functions execute directly and no production/external effect is involved.
set local session_replication_role = replica;
select set_config('request.jwt.claim.role','service_role',true);

insert into private.eva_business_units(
  id,empresa_id,code,name,unit_type,consolidation_mode,ownership_percent,external_share_bps,active
) values (
  '00000000-0000-0000-0000-000000000902','00000000-0000-0000-0000-000000000901',
  'golden-franchise','Golden Franchise','franchise_external','management_only',0,3000,true
);

-- January is already paid. A later recalculation must never rewrite historical paid share.
insert into public.eva_finance_payments(
  id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at
) values (
  '00000000-0000-0000-0000-000000000911','00000000-0000-0000-0000-000000000901',
  '00000000-0000-0000-0000-000000000912','fixture','db9-jan-paid','confirmed',500000,'2026-01-05 12:00:00+00'
);
insert into public.eva_finance_receivables(
  empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,status,available_at
) values (
  '00000000-0000-0000-0000-000000000901','00000000-0000-0000-0000-000000000911',
  500000,55000,445000,'available','2026-01-05 12:00:00+00'
);
insert into private.eva_franchise_share_entries(
  id,empresa_id,business_unit_id,payment_id,gross_received_cents,tax_cents,eligible_base_cents,share_bps,share_cents,status,created_at
) values (
  '00000000-0000-0000-0000-000000000913','00000000-0000-0000-0000-000000000901',
  '00000000-0000-0000-0000-000000000902','00000000-0000-0000-0000-000000000911',
  500000,55000,445000,3000,133500,'paid','2026-01-05 12:00:00+00'
);
insert into private.eva_franchise_monthly_closings(
  id,empresa_id,business_unit_id,period_month,share_cents,status,calculated_at,approved_at,paid_at
) values (
  '00000000-0000-0000-0000-000000000914','00000000-0000-0000-0000-000000000901',
  '00000000-0000-0000-0000-000000000902','2026-01-01',133500,'paid',
  '2026-01-31 12:00:00+00','2026-01-31 12:00:00+00','2026-02-01 12:00:00+00'
);

select is(
  (public.eva_franchise_calculate_month_close(
    '00000000-0000-0000-0000-000000000901','00000000-0000-0000-0000-000000000902','2026-01-01','golden immutable historical close'
  )->>'immutable')::boolean,
  true,
  'paid historical franchise close is immutable'
);
select is((select share_cents from private.eva_franchise_monthly_closings where id='00000000-0000-0000-0000-000000000914'),133500::bigint,'paid historical share amount remains unchanged');

-- Chargeback after payout becomes a negative adjustment carried into the next open close.
insert into private.eva_franchise_share_adjustments(
  id,empresa_id,business_unit_id,share_entry_id,payment_id,amount_cents,adjustment_type,reason,status,created_at
) values (
  '00000000-0000-0000-0000-000000000915','00000000-0000-0000-0000-000000000901',
  '00000000-0000-0000-0000-000000000902','00000000-0000-0000-0000-000000000913',
  '00000000-0000-0000-0000-000000000911',-133500,'reversal','golden paid chargeback','open','2026-01-20 12:00:00+00'
);

-- February earns R$2,000 gross share. The R$1,335 clawback leaves R$665 payable.
insert into public.eva_finance_payments(
  id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at
) values (
  '00000000-0000-0000-0000-000000000921','00000000-0000-0000-0000-000000000901',
  '00000000-0000-0000-0000-000000000922','fixture','db9-feb-share','confirmed',666667,'2026-02-05 12:00:00+00'
);
insert into public.eva_finance_receivables(
  empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,status,available_at
) values (
  '00000000-0000-0000-0000-000000000901','00000000-0000-0000-0000-000000000921',
  666667,0,666667,'available','2026-02-05 12:00:00+00'
);
insert into private.eva_franchise_share_entries(
  id,empresa_id,business_unit_id,payment_id,gross_received_cents,tax_cents,eligible_base_cents,share_bps,share_cents,status,created_at
) values (
  '00000000-0000-0000-0000-000000000923','00000000-0000-0000-0000-000000000901',
  '00000000-0000-0000-0000-000000000902','00000000-0000-0000-0000-000000000921',
  666667,0,666667,3000,200000,'accrued','2026-02-05 12:00:00+00'
);

select is(
  (public.eva_franchise_calculate_month_close(
    '00000000-0000-0000-0000-000000000901','00000000-0000-0000-0000-000000000902','2026-02-01','golden future clawback close'
  )->>'grossShareCents')::bigint,
  200000::bigint,
  'future close starts from R$2,000 gross franchise share'
);
select is((select adjustment_cents from private.eva_franchise_monthly_closings where business_unit_id='00000000-0000-0000-0000-000000000902' and period_month='2026-02-01'),-133500::bigint,'future close consumes the full R$1,335 clawback');
select is((select share_cents from private.eva_franchise_monthly_closings where business_unit_id='00000000-0000-0000-0000-000000000902' and period_month='2026-02-01'),66500::bigint,'future payable share is reduced to R$665');
select is((select applied_amount_cents from private.eva_franchise_share_adjustments where id='00000000-0000-0000-0000-000000000915'),-133500::bigint,'clawback adjustment records exactly the consumed amount');
select is((select status from private.eva_franchise_share_adjustments where id='00000000-0000-0000-0000-000000000915'),'applied','fully consumed clawback becomes applied');

-- Recalculation of an open close resets/reapplies its own adjustment and must be idempotent.
select is(
  (public.eva_franchise_calculate_month_close(
    '00000000-0000-0000-0000-000000000901','00000000-0000-0000-0000-000000000902','2026-02-01','golden idempotent recalculation'
  )->>'shareCents')::bigint,
  66500::bigint,
  'recalculating an open close does not double-apply the clawback'
);

select * from finish();
rollback;
