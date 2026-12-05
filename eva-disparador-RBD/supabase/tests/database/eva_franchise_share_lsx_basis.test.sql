begin;

create extension if not exists pgtap with schema extensions;
select plan(28);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('e6060000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'lsx-owner@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('e6060000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'lsx-leader-a@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('e6060000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'lsx-leader-b@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('e6060000-0000-0000-0000-000000000001', 'LSX Owner', 'lsx-owner@example.test', true),
  ('e6060000-0000-0000-0000-000000000002', 'LSX Leader A', 'lsx-leader-a@example.test', true),
  ('e6060000-0000-0000-0000-000000000003', 'LSX Leader B', 'lsx-leader-b@example.test', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('e6060000-0000-0000-0000-000000000010', 'LSX Tenant', 'lsx-tenant', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('e6060000-0000-0000-0000-000000000010', 'e6060000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('e6060000-0000-0000-0000-000000000010', 'e6060000-0000-0000-0000-000000000002', 'operator', '{}'::jsonb, true),
  ('e6060000-0000-0000-0000-000000000010', 'e6060000-0000-0000-0000-000000000003', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;
insert into public.user_roles (user_id, role) values
  ('e6060000-0000-0000-0000-000000000001', 'c_level'),
  ('e6060000-0000-0000-0000-000000000002', 'franchise_manager'),
  ('e6060000-0000-0000-0000-000000000003', 'franchise_manager')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'e6060000-0000-0000-0000-000000000001', true, 'e6060000-0000-0000-0000-000000000001', 'lsx pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;
insert into private.eva_business_units (
  id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent, external_share_bps,
  supervisor_user_id, franchise_owner_user_id, active
) values
  ('e6060000-0000-0000-0000-000000000201', 'e6060000-0000-0000-0000-000000000010', 'LSX-A', 'LSX Franquia A',
   'franchise_external', 'management_only', 0, 3000, 'e6060000-0000-0000-0000-000000000002', 'e6060000-0000-0000-0000-000000000002', true),
  ('e6060000-0000-0000-0000-000000000202', 'e6060000-0000-0000-0000-000000000010', 'LSX-B', 'LSX Franquia B',
   'franchise_external', 'management_only', 0, 3000, 'e6060000-0000-0000-0000-000000000003', 'e6060000-0000-0000-0000-000000000003', true)
on conflict (id) do update set active = true;

select has_table('private', 'eva_franchise_lsx_cost_references', 'LSX reference table exists');
select has_column('private', 'eva_franchise_share_entries', 'basis_snapshot', 'share entries store the calculation snapshot');
select has_column('private', 'eva_franchise_share_entries', 'lsx_reference_id', 'share entries point at the LSX reference used');
select ok(not has_table_privilege('authenticated', 'private.eva_franchise_lsx_cost_references', 'select'),
  'authenticated users cannot read the LSX table directly');
select ok(not has_function_privilege('anon', 'public.eva_franchise_lsx_reference_register(uuid,text,text,integer,integer,bigint,date,text,text)', 'execute'),
  'anon cannot register an LSX reference');

-- Synthetic finance fixtures. Ordinary triggers/FKs are off only while inserting them.
set local session_replication_role = replica;
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,legacy_source,legacy_id) values
  ('e6060000-0000-0000-0000-000000000301','e6060000-0000-0000-0000-000000000010','person','LSX customer A','test','lsx-customer-a');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id,business_unit_id,commercial_snapshot) values
  ('e6060000-0000-0000-0000-000000000401','e6060000-0000-0000-0000-000000000010','e6060000-0000-0000-0000-000000000301','LSX-1','active',3990,'test','lsx-1','e6060000-0000-0000-0000-000000000201','{"patientPlan":{"planCode":"INDIVIDUAL","totalLives":1}}'),
  ('e6060000-0000-0000-0000-000000000402','e6060000-0000-0000-0000-000000000010','e6060000-0000-0000-0000-000000000301','LSX-2','active',3990,'test','lsx-2','e6060000-0000-0000-0000-000000000201','{"patientPlan":{"planCode":"INDIVIDUAL","totalLives":10}}'),
  ('e6060000-0000-0000-0000-000000000403','e6060000-0000-0000-0000-000000000010','e6060000-0000-0000-0000-000000000301','LSX-3','active',3990,'test','lsx-3','e6060000-0000-0000-0000-000000000201','{}');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at) values
  ('e6060000-0000-0000-0000-000000000501','e6060000-0000-0000-0000-000000000010','e6060000-0000-0000-0000-000000000591','fixture','lsx-pay-1','confirmed',3990,'2026-10-10 15:00:00+00'),
  ('e6060000-0000-0000-0000-000000000502','e6060000-0000-0000-0000-000000000010','e6060000-0000-0000-0000-000000000592','fixture','lsx-pay-2','confirmed',3990,'2026-10-10 15:00:00+00'),
  ('e6060000-0000-0000-0000-000000000503','e6060000-0000-0000-0000-000000000010','e6060000-0000-0000-0000-000000000593','fixture','lsx-pay-3','confirmed',3990,'2026-10-10 15:00:00+00'),
  ('e6060000-0000-0000-0000-000000000504','e6060000-0000-0000-0000-000000000010','e6060000-0000-0000-0000-000000000594','fixture','lsx-pay-4','confirmed',3990,'2026-09-10 15:00:00+00');
insert into public.eva_finance_receivables(empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,status,available_at,source_contract_id) values
  ('e6060000-0000-0000-0000-000000000010','e6060000-0000-0000-0000-000000000501',3990,239,3751,'available','2026-10-10 15:00:00+00','e6060000-0000-0000-0000-000000000401'),
  ('e6060000-0000-0000-0000-000000000010','e6060000-0000-0000-0000-000000000502',3990,0,3990,'available','2026-10-10 15:00:00+00','e6060000-0000-0000-0000-000000000402'),
  ('e6060000-0000-0000-0000-000000000010','e6060000-0000-0000-0000-000000000503',3990,0,3990,'available','2026-10-10 15:00:00+00','e6060000-0000-0000-0000-000000000403'),
  ('e6060000-0000-0000-0000-000000000010','e6060000-0000-0000-0000-000000000504',3990,0,3990,'available','2026-09-10 15:00:00+00','e6060000-0000-0000-0000-000000000401');
set local session_replication_role = origin;

-- Fail closed: no LSX configuration, no entry.
select is(private.eva_franchise_accrue_share_for_payment('e6060000-0000-0000-0000-000000000501'), null,
  'without an LSX reference the accrual returns nothing');
select is((select count(*)::integer from private.eva_franchise_share_entries where empresa_id='e6060000-0000-0000-0000-000000000010'), 0,
  'without an LSX reference no share entry exists');

select set_config('request.jwt.claims', '{"sub":"e6060000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_franchise_lsx_reference_register('e6060000-0000-0000-0000-000000000010','lsx-test-v1','UNDER_500',0,499,690,'2026-10-01','leader attempt','lsx-leader-key-01')$$,
  '42501', 'revenda_owner_required', 'a franchise leader cannot set the LSX reference'
);
select throws_ok(
  $$select public.eva_franchise_tax_reference_register('e6060000-0000-0000-0000-000000000010','tax-test-v1','SIMPLES_NACIONAL','Anexo V faixa 1',1550,'2026-10-01','leader attempt','tax-leader-key-01')$$,
  '42501', 'revenda_owner_required', 'a franchise leader cannot set the reference tax'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"e6060000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  $$select public.eva_franchise_lsx_reference_register('e6060000-0000-0000-0000-000000000010','lsx-test-v1','UNDER_500',0,499,690,'2026-10-01','owner decision 2026-10-15','lsx-owner-key-01')$$,
  'owner registers R$ 6,90 per life below 500 lives'
);
select throws_ok(
  $$select public.eva_franchise_lsx_reference_register('e6060000-0000-0000-0000-000000000010','lsx-test-v2','OVERLAP',100,200,700,'2026-10-01','overlapping tier','lsx-owner-key-02')$$,
  '23505', 'lsx_reference_tier_overlap', 'overlapping tiers on the same date are rejected'
);
reset role;

-- LSX alone is not enough: the reference tax must be approved too.
select is(private.eva_franchise_accrue_share_for_payment('e6060000-0000-0000-0000-000000000501'), null,
  'without a reference tax the accrual still fails closed');

select set_config('request.jwt.claims', '{"sub":"e6060000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  $$select public.eva_franchise_tax_reference_register('e6060000-0000-0000-0000-000000000010','tax-test-v1','SIMPLES_NACIONAL','Anexo V faixa 1',1550,'2026-10-01','owner approved reference','tax-owner-key-01')$$,
  'owner approves 15.5% Simples Nacional as the reference tax'
);
reset role;

-- 30% x max(0, 3990 - round(3990 x 15.5%) - 1 x 690) = 30% x (3990 - 618 - 690) = 30% x 2682 = 805.
select isnt(private.eva_franchise_accrue_share_for_payment('e6060000-0000-0000-0000-000000000501'), null,
  'with tax and LSX references the payment accrues');
select is((select share_cents from private.eva_franchise_share_entries where payment_id='e6060000-0000-0000-0000-000000000501'), 805::bigint,
  'share is 30% of received minus reference tax minus lives x LSX');
select is((select tax_cents from private.eva_franchise_share_entries where payment_id='e6060000-0000-0000-0000-000000000501'), 618::bigint,
  'tax comes from the reference rate, not the receivable estimate');
select is((select eligible_base_cents from private.eva_franchise_share_entries where payment_id='e6060000-0000-0000-0000-000000000501'), 2682::bigint,
  'eligible base is the profit after tax and LSX');
select is((select lsx_cost_cents from private.eva_franchise_share_entries where payment_id='e6060000-0000-0000-0000-000000000501'), 690::bigint,
  'LSX cost is lives x reference, never the monthly minimum');
select is((select basis_snapshot->>'lsxMinimumGap' from private.eva_franchise_share_entries where payment_id='e6060000-0000-0000-0000-000000000501'),
  'mobimedical_cost_not_deducted', 'snapshot records that the LSX minimum gap is a MobiMedical cost');
select is((select basis_snapshot->'lsxReference'->>'version' from private.eva_franchise_share_entries where payment_id='e6060000-0000-0000-0000-000000000501'),
  'lsx-test-v1', 'snapshot freezes the LSX reference version');
select is(
  private.eva_franchise_accrue_share_for_payment('e6060000-0000-0000-0000-000000000501'),
  (select id from private.eva_franchise_share_entries where payment_id='e6060000-0000-0000-0000-000000000501'),
  'a replay returns the same frozen entry'
);

-- max(0, ...): ten lives cost more than the payment.
select isnt(private.eva_franchise_accrue_share_for_payment('e6060000-0000-0000-0000-000000000502'), null,
  'a loss-making payment still records its snapshot');
select is((select share_cents from private.eva_franchise_share_entries where payment_id='e6060000-0000-0000-0000-000000000502'), 0::bigint,
  'a negative profit never produces a negative share');
select is(private.eva_franchise_accrue_share_for_payment('e6060000-0000-0000-0000-000000000503'), null,
  'a contract without covered-lives evidence fails closed');
select is(private.eva_franchise_accrue_share_for_payment('e6060000-0000-0000-0000-000000000504'), null,
  'a payment before the reference effective date fails closed');

select throws_ok(
  $$update private.eva_franchise_lsx_cost_references set cost_per_life_cents=1 where empresa_id='e6060000-0000-0000-0000-000000000010'$$,
  '42501', 'lsx_reference_immutable', 'an LSX reference cannot be edited'
);

-- Isolation: franchise A never sees franchise B or the company LSX table.
select set_config('request.jwt.claims', '{"sub":"e6060000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_franchise_bi_summary('e6060000-0000-0000-0000-000000000010','e6060000-0000-0000-0000-000000000202','2026-10-01','2026-10-31')$$,
  '42501', 'Sem acesso BI da unidade', 'franchise A cannot read franchise B BI'
);
select throws_ok(
  $$select public.eva_franchise_lsx_references('e6060000-0000-0000-0000-000000000010')$$,
  '42501', 'Sem acesso referencia LSX', 'a franchise leader cannot list company LSX references'
);
reset role;

select * from finish();
rollback;
