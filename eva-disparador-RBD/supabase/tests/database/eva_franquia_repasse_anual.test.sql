-- Synthetic, rollback-only (20261026751000, decisão do dono de 26/10): no plano anual o
-- repasse da franquia desconta 12 meses de LSX; no mensal, 1 mês. Repasse = 30% x
-- max(0, recebido - imposto - vidas x custo LSX x meses). Sem provedor, sem dado real.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
  ('e8080000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','anual-owner@example.test','not-used',now(),'{"provider":"email"}','{}'::jsonb,now(),now()),
  ('e8080000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000000','authenticated','authenticated','anual-leader@example.test','not-used',now(),'{"provider":"email"}','{}'::jsonb,now(),now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('e8080000-0000-0000-0000-000000000001','Anual Owner','anual-owner@example.test',true),
  ('e8080000-0000-0000-0000-000000000002','Anual Leader','anual-leader@example.test',true)
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('e8080000-0000-0000-0000-000000000010','Anual Tenant','anual-tenant',true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('e8080000-0000-0000-0000-000000000010','e8080000-0000-0000-0000-000000000001','admin','{}'::jsonb,true),
  ('e8080000-0000-0000-0000-000000000010','e8080000-0000-0000-0000-000000000002','operator','{}'::jsonb,true)
on conflict (empresa_id, user_id) do update set active = true;
insert into public.user_roles (user_id, role) values
  ('e8080000-0000-0000-0000-000000000001','c_level'),
  ('e8080000-0000-0000-0000-000000000002','franchise_manager')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true,'e8080000-0000-0000-0000-000000000001',true,'e8080000-0000-0000-0000-000000000001','anual pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;
insert into private.eva_business_units (id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent,
  external_share_bps, supervisor_user_id, franchise_owner_user_id, active) values
  ('e8080000-0000-0000-0000-000000000201','e8080000-0000-0000-0000-000000000010','ANUAL-A','Franquia Anual',
   'franchise_external','management_only',0,3000,'e8080000-0000-0000-0000-000000000002','e8080000-0000-0000-0000-000000000002',true)
on conflict (id) do update set active = true;

-- Um contrato de 1 vida; um pagamento mensal (R$ 39,90) e um PIX anual (12 x 39,90 x 0,8 = R$ 383,04).
set local session_replication_role = replica;
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,legacy_source,legacy_id) values
  ('e8080000-0000-0000-0000-000000000301','e8080000-0000-0000-0000-000000000010','person','Cliente anual','test','anual-customer');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id,business_unit_id,commercial_snapshot) values
  ('e8080000-0000-0000-0000-000000000401','e8080000-0000-0000-0000-000000000010','e8080000-0000-0000-0000-000000000301','ANUAL-1','active',3990,'test','anual-1','e8080000-0000-0000-0000-000000000201','{"patientPlan":{"planCode":"INDIVIDUAL","totalLives":1}}');
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id) values
  ('e8080000-0000-0000-0000-000000000591','e8080000-0000-0000-0000-000000000010','e8080000-0000-0000-0000-000000000401',1,'2026-10-10',3990,'paid','test','mensal-1'),
  ('e8080000-0000-0000-0000-000000000592','e8080000-0000-0000-0000-000000000010','e8080000-0000-0000-0000-000000000401',100001,'2026-10-12',38304,'paid','eva_patient_plan_annual','anual-1');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at) values
  ('e8080000-0000-0000-0000-000000000501','e8080000-0000-0000-0000-000000000010','e8080000-0000-0000-0000-000000000591','fixture','anual-pay-1','confirmed',3990,'2026-10-10 15:00:00+00'),
  ('e8080000-0000-0000-0000-000000000502','e8080000-0000-0000-0000-000000000010','e8080000-0000-0000-0000-000000000592','fixture','anual-pay-2','confirmed',38304,'2026-10-12 15:00:00+00');
insert into public.eva_finance_receivables(empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,status,available_at,source_contract_id) values
  ('e8080000-0000-0000-0000-000000000010','e8080000-0000-0000-0000-000000000501',3990,0,3990,'available','2026-10-10 15:00:00+00','e8080000-0000-0000-0000-000000000401'),
  ('e8080000-0000-0000-0000-000000000010','e8080000-0000-0000-0000-000000000502',38304,0,38304,'available','2026-10-12 15:00:00+00','e8080000-0000-0000-0000-000000000401');
set local session_replication_role = origin;

select set_config('request.jwt.claims','{"sub":"e8080000-0000-0000-0000-000000000001","role":"authenticated"}',true);
set local role authenticated;
select lives_ok($$select public.eva_franchise_lsx_reference_register('e8080000-0000-0000-0000-000000000010','lsx-anual-v1','UNDER_500',0,499,690,'2026-10-01','owner decision','lsx-anual-key-01')$$,
  'LSX reference: R$ 6,90 per life per month');
select lives_ok($$select public.eva_franchise_tax_reference_register('e8080000-0000-0000-0000-000000000010','tax-anual-v1','SIMPLES_NACIONAL','Anexo V faixa 1',1550,'2026-10-01','owner approved','tax-anual-key-01')$$,
  'reference tax 15.5%');
reset role;

select is(private.eva_franchise_payment_lsx_months('e8080000-0000-0000-0000-000000000501'),1,'a monthly payment covers 1 month of LSX');
select is(private.eva_franchise_payment_lsx_months('e8080000-0000-0000-0000-000000000502'),12,'the annual PIX covers 12 months of LSX');
select is(private.eva_franchise_payment_lsx_months(gen_random_uuid()),1,'an unknown payment counts 1 month');

-- Prévia do extrato (antes de congelar): o anual já desconta 12 meses.
select set_config('request.jwt.claims','{"sub":"e8080000-0000-0000-0000-000000000002","role":"authenticated"}',true);
set local role authenticated;
select set_config('anual.statement',public.eva_revenda_share_statement('e8080000-0000-0000-0000-000000000010',null,'2026-10-01')::text,true);
reset role;
select is((select (l->>'lsxCents')::bigint from jsonb_array_elements(current_setting('anual.statement')::jsonb->'lines') l
  where l->>'paymentId'='e8080000-0000-0000-0000-000000000501'),690::bigint,'statement preview: monthly deducts 1 month of LSX');
select is((select (l->>'lsxCents')::bigint from jsonb_array_elements(current_setting('anual.statement')::jsonb->'lines') l
  where l->>'paymentId'='e8080000-0000-0000-0000-000000000502'),8280::bigint,'statement preview: annual deducts 12 months of LSX');
select is((select (l->>'shareCents')::bigint from jsonb_array_elements(current_setting('anual.statement')::jsonb->'lines') l
  where l->>'paymentId'='e8080000-0000-0000-0000-000000000502'),7226::bigint,'statement preview: annual share is 30% of the base');

-- Mensal: 30% x (3990 - 618 - 1 x 690) = 30% x 2682 = 805.
select isnt(private.eva_franchise_accrue_share_for_payment('e8080000-0000-0000-0000-000000000501'),null,'the monthly payment accrues');
select is((select lsx_cost_cents from private.eva_franchise_share_entries where payment_id='e8080000-0000-0000-0000-000000000501'),690::bigint,
  'monthly: LSX of 1 month');
select is((select share_cents from private.eva_franchise_share_entries where payment_id='e8080000-0000-0000-0000-000000000501'),805::bigint,
  'monthly: share unchanged (805)');
select is((select basis_snapshot->>'lsxMonths' from private.eva_franchise_share_entries where payment_id='e8080000-0000-0000-0000-000000000501'),'1',
  'monthly snapshot records 1 month');

-- Anual: imposto round(38304 x 15,5%) = 5937; LSX 1 x 690 x 12 = 8280;
-- base 38304 - 5937 - 8280 = 24087; repasse round(24087 x 30%) = 7226.
select isnt(private.eva_franchise_accrue_share_for_payment('e8080000-0000-0000-0000-000000000502'),null,'the annual payment accrues');
select is((select tax_cents from private.eva_franchise_share_entries where payment_id='e8080000-0000-0000-0000-000000000502'),5937::bigint,
  'annual: tax on what was received');
select is((select lsx_cost_cents from private.eva_franchise_share_entries where payment_id='e8080000-0000-0000-0000-000000000502'),8280::bigint,
  'annual: LSX of 12 months, not 1');
select is((select eligible_base_cents from private.eva_franchise_share_entries where payment_id='e8080000-0000-0000-0000-000000000502'),24087::bigint,
  'annual: base is received - tax - 12 months of LSX');
select is((select share_cents from private.eva_franchise_share_entries where payment_id='e8080000-0000-0000-0000-000000000502'),7226::bigint,
  'annual: share is 30% of the base (7226, not 9503 with 1 month)');
select is((select basis_snapshot->>'lsxMonths' from private.eva_franchise_share_entries where payment_id='e8080000-0000-0000-0000-000000000502'),'12',
  'annual snapshot records 12 months');
select ok((select basis_snapshot->>'formula' from private.eva_franchise_share_entries where payment_id='e8080000-0000-0000-0000-000000000502')
  like '%lives x lsxReferencePerLife x lsxMonths)%','the snapshot formula names the months');
select is(private.eva_franchise_accrue_share_for_payment('e8080000-0000-0000-0000-000000000502'),
  (select id from private.eva_franchise_share_entries where payment_id='e8080000-0000-0000-0000-000000000502'),'a replay returns the frozen entry');

select ok(not has_function_privilege('authenticated','private.eva_franchise_payment_lsx_months(uuid)','execute')
  and not has_function_privilege('anon','private.eva_franchise_payment_lsx_months(uuid)','execute')
  and not has_function_privilege('service_role','private.eva_franchise_payment_lsx_months(uuid)','execute'),
  'the months helper has no API grant');
select is((select count(*)::integer from pg_proc where proname='eva_franquia_anual_patch'),0,'the patch helper was dropped');

select * from finish();
rollback;
