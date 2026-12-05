-- DRE gerencial: provisão do imposto quando o recebível chega sem imposto
-- (20261026170000). Synthetic only; no provider call.
begin;

create extension if not exists pgtap with schema extensions;
select plan(12);

insert into public.crm_empresas (id, name, slug, active) values
  ('d7e00000-0000-4000-8000-000000000010', 'DRE tax tenant', 'dre-tax-tenant', true),
  ('d7e00000-0000-4000-8000-000000000020', 'DRE no tax reference', 'dre-no-tax-ref', true)
on conflict (id) do update set active = true;

-- Synthetic finance fixtures. Ordinary triggers/FKs are off only while inserting them.
set local session_replication_role = replica;
insert into private.eva_finance_chart_accounts(empresa_id,code,name,active,version,dre_section,account_group)
select 'd7e00000-0000-4000-8000-000000000010','2.01','Impostos sobre receita',true,1,'deductions','deduction'
where not exists (select 1 from private.eva_finance_chart_accounts
                   where empresa_id='d7e00000-0000-4000-8000-000000000010' and code='2.01');
insert into private.eva_franchise_tax_references(id,empresa_id,version,tax_regime,regime_detail,rate_bps,effective_from,reason,command_id,approved_by) values
  ('d7e00000-0000-4000-8000-000000000101','d7e00000-0000-4000-8000-000000000010','tax-old','SIMPLES_NACIONAL','old',600,'2026-01-01','older reference','d7e00000-0000-4000-8000-000000000901','d7e00000-0000-4000-8000-000000000902'),
  ('d7e00000-0000-4000-8000-000000000102','d7e00000-0000-4000-8000-000000000010','tax-current','SIMPLES_NACIONAL','Anexo V faixa 1',1550,'2026-10-01','current reference','d7e00000-0000-4000-8000-000000000903','d7e00000-0000-4000-8000-000000000902');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,legacy_source,legacy_id) values
  ('d7e00000-0000-4000-8000-000000000301','d7e00000-0000-4000-8000-000000000010','person','DRE customer','test','dre-customer'),
  ('d7e00000-0000-4000-8000-000000000302','d7e00000-0000-4000-8000-000000000020','person','DRE customer 2','test','dre-customer-2');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id,commercial_snapshot) values
  ('d7e00000-0000-4000-8000-000000000401','d7e00000-0000-4000-8000-000000000010','d7e00000-0000-4000-8000-000000000301','DRE-1','active',3990,'test','dre-1','{}'),
  ('d7e00000-0000-4000-8000-000000000402','d7e00000-0000-4000-8000-000000000020','d7e00000-0000-4000-8000-000000000302','DRE-2','active',3990,'test','dre-2','{}');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at) values
  ('d7e00000-0000-4000-8000-000000000501','d7e00000-0000-4000-8000-000000000010','d7e00000-0000-4000-8000-000000000591','fixture','dre-pay-1','confirmed',3990,'2026-10-24 03:00:00+00'),
  ('d7e00000-0000-4000-8000-000000000502','d7e00000-0000-4000-8000-000000000010','d7e00000-0000-4000-8000-000000000592','fixture','dre-pay-2','confirmed',3990,'2026-10-24 03:00:00+00'),
  ('d7e00000-0000-4000-8000-000000000503','d7e00000-0000-4000-8000-000000000020','d7e00000-0000-4000-8000-000000000593','fixture','dre-pay-3','confirmed',3990,'2026-10-24 03:00:00+00');
insert into public.eva_finance_receivables(id,empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,provider_fee_amount_cents,status,available_at,source_contract_id) values
  ('d7e00000-0000-4000-8000-000000000601','d7e00000-0000-4000-8000-000000000010','d7e00000-0000-4000-8000-000000000501',3990,0,3791,199,'available','2026-10-24 03:00:00+00','d7e00000-0000-4000-8000-000000000401'),
  ('d7e00000-0000-4000-8000-000000000602','d7e00000-0000-4000-8000-000000000010','d7e00000-0000-4000-8000-000000000502',3990,239,3552,199,'available','2026-10-24 03:00:00+00','d7e00000-0000-4000-8000-000000000401'),
  ('d7e00000-0000-4000-8000-000000000603','d7e00000-0000-4000-8000-000000000020','d7e00000-0000-4000-8000-000000000503',3990,0,3791,199,'available','2026-10-24 03:00:00+00','d7e00000-0000-4000-8000-000000000402');
set local session_replication_role = origin;

select ok(not has_function_privilege('authenticated', 'private.eva_finance_receivable_tax_provision_cents(uuid,bigint,date)', 'execute'),
  'authenticated cannot call the provision helper');
select ok(not has_function_privilege('service_role', 'private.eva_finance_post_receivable(uuid)', 'execute'),
  'service_role cannot post directly');

-- R$ 39,90 without tax: provision of round(3990 x 15,5%) = 618 at the current reference.
select lives_ok($$select private.eva_finance_post_receivable('d7e00000-0000-4000-8000-000000000501')$$, 'posting a receivable without tax works');
select is((select amount_cents from private.eva_finance_management_entries
            where event_key='receivable:d7e00000-0000-4000-8000-000000000601' and line_key='tax_provision'),
  618::bigint, 'provision is gross x the reference rate in force on the receipt day');
select is((select account_code||'/'||direction from private.eva_finance_management_entries
            where event_key='receivable:d7e00000-0000-4000-8000-000000000601' and line_key='tax_provision'),
  '2.01/debit', 'provision is a debit to Impostos sobre receita');
select is((select metadata->>'version' from private.eva_finance_management_entries
            where event_key='receivable:d7e00000-0000-4000-8000-000000000601' and line_key='tax_provision'),
  'tax-current', 'the entry records the reference version used');
select is((select -sum(signed_cents)::bigint from private.eva_finance_monthly_aggregates
            where empresa_id='d7e00000-0000-4000-8000-000000000010' and competence_month='2026-10-01' and dre_section='deductions'),
  618::bigint, 'the DRE deductions of October carry the provision');

-- Replay is idempotent.
select private.eva_finance_post_receivable('d7e00000-0000-4000-8000-000000000501');
select is((select count(*)::integer from private.eva_finance_management_entries
            where event_key='receivable:d7e00000-0000-4000-8000-000000000601' and line_key like 'tax%'),
  1, 'a replay does not post the provision twice');

-- A receivable with its own tax keeps the real tax and gets no provision.
select private.eva_finance_post_receivable('d7e00000-0000-4000-8000-000000000502');
select is((select string_agg(line_key||':'||amount_cents, ',' order by line_key) from private.eva_finance_management_entries
            where event_key='receivable:d7e00000-0000-4000-8000-000000000602' and line_key like 'tax%'),
  'tax:239', 'a receivable with tax posts only its real tax');

-- The real tax arrives later: the provision is released, never counted twice.
set local session_replication_role = replica;
update public.eva_finance_receivables set tax_amount_cents=600, net_amount_cents=3191 where id='d7e00000-0000-4000-8000-000000000601';
set local session_replication_role = origin;
select private.eva_finance_post_receivable('d7e00000-0000-4000-8000-000000000501');
select is((select sum(case direction when 'debit' then amount_cents else -amount_cents end) from private.eva_finance_management_entries
            where event_key='receivable:d7e00000-0000-4000-8000-000000000601' and account_code='2.01')::bigint,
  600::bigint, 'after the real tax only the real tax remains in 2.01');

-- Reversal credits back what is still open.
set local session_replication_role = replica;
update public.eva_finance_receivables set reversed_at='2026-10-25 15:00:00+00', reversal_reason='test reversal' where id='d7e00000-0000-4000-8000-000000000601';
set local session_replication_role = origin;
select private.eva_finance_post_receivable('d7e00000-0000-4000-8000-000000000501');
select is((select sum(case direction when 'debit' then amount_cents else -amount_cents end) from private.eva_finance_management_entries
            where source_entity_id='d7e00000-0000-4000-8000-000000000601' and account_code='2.01')::bigint,
  0::bigint, 'a reversal leaves no tax in 2.01');

-- Fail closed: no tax reference, no provision.
select private.eva_finance_post_receivable('d7e00000-0000-4000-8000-000000000503');
select is((select count(*)::integer from private.eva_finance_management_entries
            where event_key='receivable:d7e00000-0000-4000-8000-000000000603' and line_key like 'tax%'),
  0, 'without a tax reference nothing is provisioned');

select * from finish();
rollback;
