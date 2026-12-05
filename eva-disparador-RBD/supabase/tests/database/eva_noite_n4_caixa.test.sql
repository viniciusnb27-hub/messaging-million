-- 20261027190000_eva_noite_n4_caixa: régua sem cobrar quem não paga, conciliação diária
-- Asaas × contratos × LSX, extrato de todas as revendas e fechamento do mês.
-- Fixtures sintéticas, desfeitas no rollback; nenhum envio, nenhuma chamada externa.
-- O status do cliente é simulado (eva_client_status_resolve trocada só dentro da transação).
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

create function pg_temp.at_sp(p_days integer, p_hour integer) returns timestamptz language sql as $$
  select (((now() at time zone 'America/Sao_Paulo')::date + p_days)::timestamp
          + make_interval(hours => p_hour)) at time zone 'America/Sao_Paulo'
$$;
create function pg_temp.today_sp(p_days integer) returns date language sql as $$
  select (now() at time zone 'America/Sao_Paulo')::date + p_days
$$;

-- ── Fixtures ──
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
  ('a4000000-0000-4000-8000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','n4-owner@example.test','not-used',now(),'{"provider":"email"}','{}'::jsonb,now(),now()),
  ('a4000000-0000-4000-8000-000000000002','00000000-0000-0000-0000-000000000000','authenticated','authenticated','n4-outsider@example.test','not-used',now(),'{"provider":"email"}','{}'::jsonb,now(),now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('a4000000-0000-4000-8000-000000000001','N4 Owner','n4-owner@example.test',true),
  ('a4000000-0000-4000-8000-000000000002','N4 Outsider','n4-outsider@example.test',true)
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('a4100000-0000-4000-8000-000000000001','N4 Tenant','n4-tenant',true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('a4100000-0000-4000-8000-000000000001','a4000000-0000-4000-8000-000000000001','admin','{}'::jsonb,true)
on conflict (empresa_id, user_id) do update set active = true;
insert into public.user_roles (user_id, role) values ('a4000000-0000-4000-8000-000000000001','c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true,'a4000000-0000-4000-8000-000000000001',true,'a4000000-0000-4000-8000-000000000001','n4 pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;
insert into private.eva_business_units (id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent,
  external_share_bps, supervisor_user_id, franchise_owner_user_id, active) values
  ('a4200000-0000-4000-8000-000000000001','a4100000-0000-4000-8000-000000000001','N4-REV','Revenda N4',
   'franchise_external','management_only',0,3000,'a4000000-0000-4000-8000-000000000001','a4000000-0000-4000-8000-000000000001',true)
on conflict (id) do update set active = true;
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('a4300000-0000-4000-8000-000000000001','a4000000-0000-4000-8000-000000000001',
   'a4100000-0000-4000-8000-000000000001','Agente N4','receptive','active');
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('a4300000-0000-4000-8000-000000000002','a4000000-0000-4000-8000-000000000001',
   'Chip N4','n4-a','uazapi','connected','5541900004001');

-- Leads (status simulado): 1 PAGANTE, 2 CORTESIA, 3 SUSPENSO (LSX ainda ativa), 4 PAGANTE sem LSX,
-- 5 CANCELADO.
set local session_replication_role = replica;
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name) values
  ('a4400000-0000-4000-8000-000000000001','a4100000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),'Lead 1'),
  ('a4400000-0000-4000-8000-000000000002','a4100000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),'Lead 2'),
  ('a4400000-0000-4000-8000-000000000003','a4100000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),'Lead 3'),
  ('a4400000-0000-4000-8000-000000000004','a4100000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),'Lead 4'),
  ('a4400000-0000-4000-8000-000000000005','a4100000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),'Lead 5');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, phone, legacy_source, legacy_id, source_lead_id) values
  ('a4500000-0000-4000-8000-000000000001','a4100000-0000-4000-8000-000000000001','person','Cliente Um','5541988884001','n4','c1','a4400000-0000-4000-8000-000000000001'),
  ('a4500000-0000-4000-8000-000000000002','a4100000-0000-4000-8000-000000000001','person','Cliente Dois','5541988884002','n4','c2','a4400000-0000-4000-8000-000000000002'),
  ('a4500000-0000-4000-8000-000000000005','a4100000-0000-4000-8000-000000000001','person','Cliente Cinco','5541988884005','n4','c5','a4400000-0000-4000-8000-000000000005');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents,
  legacy_source, legacy_id, business_unit_id, commercial_snapshot, cancelled_at, activated_at) values
  ('a4600000-0000-4000-8000-000000000001','a4100000-0000-4000-8000-000000000001','a4500000-0000-4000-8000-000000000001','N4-1','active',3990,'n4','k1',
   'a4200000-0000-4000-8000-000000000001','{"patientPlan":{"totalLives":1}}',null,'2026-09-01'),
  ('a4600000-0000-4000-8000-000000000002','a4100000-0000-4000-8000-000000000001','a4500000-0000-4000-8000-000000000002','N4-2','active',3990,'n4','k2',
   'a4200000-0000-4000-8000-000000000001','{"patientPlan":{"totalLives":1}}',null,'2026-09-01'),
  ('a4600000-0000-4000-8000-000000000005','a4100000-0000-4000-8000-000000000001','a4500000-0000-4000-8000-000000000005','N4-5','cancelled',3990,'n4','k5',
   null,'{"patientPlan":{"totalLives":1}}','2026-10-01','2026-09-01');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id, external_charge_id) values
  -- D0 de hoje para PAGANTE e CORTESIA (régua).
  ('a4700000-0000-4000-8000-000000000001','a4100000-0000-4000-8000-000000000001','a4600000-0000-4000-8000-000000000001',2,pg_temp.today_sp(0),3990,'pending','n4','i1',null),
  ('a4700000-0000-4000-8000-000000000002','a4100000-0000-4000-8000-000000000001','a4600000-0000-4000-8000-000000000002',2,pg_temp.today_sp(0),3990,'pending','n4','i2',null),
  -- Setembro pagos (fechamento e extrato).
  ('a4700000-0000-4000-8000-000000000011','a4100000-0000-4000-8000-000000000001','a4600000-0000-4000-8000-000000000001',1,'2026-09-10',3990,'paid','n4','i11',null),
  ('a4700000-0000-4000-8000-000000000012','a4100000-0000-4000-8000-000000000001','a4600000-0000-4000-8000-000000000002',1,'2026-09-10',3990,'paid','n4','i12',null),
  -- Pago no Asaas, parcela ainda aberta.
  ('a4700000-0000-4000-8000-000000000013','a4100000-0000-4000-8000-000000000001','a4600000-0000-4000-8000-000000000001',3,pg_temp.today_sp(20),3990,'pending','n4','i13',null),
  -- Contrato cancelado com cobrança viva no Asaas.
  ('a4700000-0000-4000-8000-000000000015','a4100000-0000-4000-8000-000000000001','a4600000-0000-4000-8000-000000000005',2,pg_temp.today_sp(5),3990,'pending','n4','i15','pay_n4_live');
insert into public.eva_finance_payments(id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at) values
  ('a4800000-0000-4000-8000-000000000011','a4100000-0000-4000-8000-000000000001','a4700000-0000-4000-8000-000000000011','fixture','n4-p11','confirmed',3990,'2026-09-10 15:00:00+00'),
  ('a4800000-0000-4000-8000-000000000012','a4100000-0000-4000-8000-000000000001','a4700000-0000-4000-8000-000000000012','fixture','n4-p12','confirmed',3990,'2026-09-10 15:00:00+00'),
  ('a4800000-0000-4000-8000-000000000013','a4100000-0000-4000-8000-000000000001','a4700000-0000-4000-8000-000000000013','fixture','n4-p13','confirmed',3990,pg_temp.at_sp(0,9) - interval '3 hours');
insert into public.eva_finance_receivables(empresa_id, payment_id, gross_amount_cents, tax_amount_cents, net_amount_cents, status, available_at, source_contract_id, provider_fee_amount_cents) values
  ('a4100000-0000-4000-8000-000000000001','a4800000-0000-4000-8000-000000000011',3990,0,3990,'available','2026-09-10 15:00:00+00','a4600000-0000-4000-8000-000000000001',199),
  ('a4100000-0000-4000-8000-000000000001','a4800000-0000-4000-8000-000000000012',3990,0,3990,'available','2026-09-10 15:00:00+00','a4600000-0000-4000-8000-000000000002',199);
-- LSX: lead 3 com cadastro ativo e última sync PAGANTE; lead 1 com cadastro ativo.
insert into public.eva_clinic_provider_bindings(empresa_id, product_id, client_id, provider_key, provider_client_ref_hash, status) values
  ('a4100000-0000-4000-8000-000000000001',gen_random_uuid(),'a4400000-0000-4000-8000-000000000003','MOBIMEDICAL',repeat('a',64),'ACTIVE'),
  ('a4100000-0000-4000-8000-000000000001',gen_random_uuid(),'a4400000-0000-4000-8000-000000000001','MOBIMEDICAL',repeat('b',64),'ACTIVE');
insert into private.eva_clinic_financial_syncs(empresa_id, product_id, client_id, actor_user_id, native_session_id, proof_hash,
  cpf_sha256, config_sha256, financial_version, financial_state, status, consent_command_id, dispatch_command_id,
  receipt_command_id, provider_patient_id, tag_id, receipt_hash, updated_at) values
  ('a4100000-0000-4000-8000-000000000001',gen_random_uuid(),'a4400000-0000-4000-8000-000000000003',gen_random_uuid(),gen_random_uuid(),
   repeat('c',64),repeat('d',64),repeat('e',64),repeat('f',64),'{"financialStatus":"PAGANTE"}','VERIFIED',gen_random_uuid(),gen_random_uuid(),
   gen_random_uuid(),'123','45',repeat('1',64),now() - interval '5 days');
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, last_message_at) values
  ('a4900000-0000-4000-8000-000000000001','a4300000-0000-4000-8000-000000000001','a4300000-0000-4000-8000-000000000002',
   'a4100000-0000-4000-8000-000000000001','5541988884001','active',now()),
  ('a4900000-0000-4000-8000-000000000002','a4300000-0000-4000-8000-000000000001','a4300000-0000-4000-8000-000000000002',
   'a4100000-0000-4000-8000-000000000001','5541988884002','active',now());
set local session_replication_role = origin;

create or replace function public.eva_client_status_resolve(p_empresa uuid, p_client_id uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select case p_client_id
    when 'a4400000-0000-4000-8000-000000000001' then '{"status":"PAGANTE","statusSince":"2026-09-01T00:00:00Z"}'
    when 'a4400000-0000-4000-8000-000000000002' then '{"status":"CORTESIA","statusSince":"2026-09-01T00:00:00Z"}'
    when 'a4400000-0000-4000-8000-000000000003' then '{"status":"SUSPENSO","statusSince":"2026-10-01T00:00:00Z"}'
    when 'a4400000-0000-4000-8000-000000000004' then '{"status":"PAGANTE","statusSince":"2026-09-01T00:00:00Z"}'
    when 'a4400000-0000-4000-8000-000000000005' then '{"status":"CANCELADO","statusSince":"2026-10-01T00:00:00Z"}'
  end::jsonb
$$;

-- ── Flags e acesso ──
select extensions.is(
  (select string_agg(flag_key||'='||enabled, ',' order by flag_key) from private.eva_feature_flag_defaults
    where flag_key in ('eva.finance_daily_reconciliation','eva.finance_month_close')),
  'eva.finance_daily_reconciliation=false,eva.finance_month_close=false', 'new flags are born off');
select extensions.ok(
  not has_function_privilege('authenticated','public.eva_finance_daily_reconciliation_tick(integer,timestamptz)','EXECUTE')
  and not has_function_privilege('anon','public.eva_finance_daily_reconciliation_report(uuid,date)','EXECUTE')
  and has_function_privilege('authenticated','public.eva_finance_daily_reconciliation_report(uuid,date)','EXECUTE')
  and not has_function_privilege('anon','public.eva_finance_month_close_report(uuid,date)','EXECUTE')
  and not has_function_privilege('service_role','public.eva_finance_month_close_freeze(uuid,date,text)','EXECUTE')
  and not has_function_privilege('anon','public.eva_franchise_month_statements(uuid,date)','EXECUTE')
  and not has_function_privilege('authenticated','private.eva_billing_client_status_excluded(uuid,uuid)','EXECUTE'),
  'each new RPC is reachable only by the role that needs it');
select extensions.ok(
  (select bool_and(relrowsecurity) from pg_class where oid in (
    'private.eva_finance_daily_reconciliations'::regclass,'private.eva_finance_month_closes'::regclass)),
  'new tables keep RLS on');
select extensions.is(
  (select column_default from information_schema.columns where table_schema='private'
     and table_name='eva_billing_dunning_settings' and column_name='suspend_after_days'),
  '10', 'suspension default is the 10-day grace decided by the owner');

-- ── 11. Régua: cortesia nunca é cobrada ──
select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('a4100000-0000-4000-8000-000000000001','eva.billing_dunning',true);
select extensions.is(
  (public.eva_billing_dunning_plan('a4100000-0000-4000-8000-000000000001', pg_temp.at_sp(0,12))->>'planned')::integer >= 2,
  true, 'plan creates the D0 steps');
create temp table n4_claim as
select public.eva_billing_dunning_claim('a4100000-0000-4000-8000-000000000001', 10, pg_temp.at_sp(0,12)) as r;
select extensions.is(
  (select string_agg(i->>'idempotencyKey', ',') from n4_claim, jsonb_array_elements(r->'items') i) like 'billing-dunning:%',
  true, 'the paying client receives the reminder');
select extensions.is(
  (select jsonb_array_length(r->'items') from n4_claim), 1, 'only one message goes out');
select extensions.is(
  (select m.status||':'||m.skip_reason from private.eva_billing_dunning_messages m
    where m.installment_id='a4700000-0000-4000-8000-000000000002' and m.step='D0'),
  'CANCELLED:client_status_excluded', 'the courtesy client is never charged');
select extensions.ok(
  exists(select 1 from public.eva_event_ledger e where e.empresa_id='a4100000-0000-4000-8000-000000000001'
    and e.event_type='billing.dunning.skipped' and e.payload->>'reason'='client_status_excluded'),
  'the skip goes to the history');
select extensions.ok(private.eva_billing_client_status_excluded('a4100000-0000-4000-8000-000000000001','a4400000-0000-4000-8000-000000000005'),
  'CANCELADO is excluded');
select extensions.ok(not private.eva_billing_client_status_excluded('a4100000-0000-4000-8000-000000000001','a4400000-0000-4000-8000-000000000001'),
  'PAGANTE is charged');
select extensions.ok(not private.eva_billing_client_status_excluded('a4100000-0000-4000-8000-000000000001',null),
  'no lead: the other dunning guards decide');

-- ── 12. Conciliação diária ──
select extensions.is(
  jsonb_array_length(public.eva_finance_daily_reconciliation_tick(20, pg_temp.at_sp(0,9))->'processed'), 0,
  'flag off: no report');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('a4100000-0000-4000-8000-000000000001','eva.finance_daily_reconciliation',true);
create temp table n4_tick as select public.eva_finance_daily_reconciliation_tick(20, pg_temp.at_sp(0,9)) as r;
select extensions.is((select jsonb_array_length(r->'processed') from n4_tick), 1, 'one report at the opening of the day');
create temp table n4_rep as
select summary from private.eva_finance_daily_reconciliations
 where empresa_id='a4100000-0000-4000-8000-000000000001' and report_date=pg_temp.today_sp(0);
select extensions.is((select (summary#>>'{counts,payment_confirmed_installment_open}')::integer from n4_rep), 1,
  'paid in Asaas with the installment still open');
select extensions.is((select (summary#>>'{counts,charge_open_excluded_status}')::integer from n4_rep), 2,
  'open charges for courtesy and cancelled clients');
select extensions.is((select (summary#>>'{counts,charge_open_cancelled_contract}')::integer from n4_rep), 1,
  'a live Asaas charge on a cancelled contract');
select extensions.is((select (summary#>>'{counts,lsx_access_without_paying}')::integer from n4_rep), 1,
  'LSX still active for a suspended client');
select extensions.ok((select summary#>'{counts,lsx_paying_without_access}' is null from n4_rep),
  'the paying client with an LSX record is fine');
select extensions.is(
  (select count(*)::integer from public.eva_data_quality_issues q
    where q.empresa_id='a4100000-0000-4000-8000-000000000001' and q.entity_type='finance.daily_reconciliation'),
  (select count(*)::integer from n4_rep, jsonb_object_keys(summary->'counts')),
  'one alert per kind of divergence');
select extensions.ok(
  not exists(select 1 from private.eva_finance_daily_reconciliations r, jsonb_array_elements(r.items) it
    where r.empresa_id='a4100000-0000-4000-8000-000000000001'
      and exists(select 1 from jsonb_object_keys(it) k where k not in ('code','severity','paymentId','installmentId','contractId','clientId'))),
  'items carry only ids, no personal data');
select extensions.is(
  jsonb_array_length(public.eva_finance_daily_reconciliation_tick(20, pg_temp.at_sp(0,9) + interval '30 minutes')->'processed'), 0,
  'the report runs once per hour');

-- ── Diretoria lê o relatório; quem é de fora, não ──
select set_config('request.jwt.claims','{"sub":"a4000000-0000-4000-8000-000000000001","role":"authenticated"}',true);
select set_config('request.jwt.claim.role','authenticated',true);
set local role authenticated;
select extensions.ok(public.eva_finance_daily_reconciliation_report('a4100000-0000-4000-8000-000000000001')->'report' is not null,
  'the board reads today''s report');
select lives_ok($$select public.eva_franchise_lsx_reference_register('a4100000-0000-4000-8000-000000000001','lsx-n4-v1','UNDER_500',0,499,690,'2026-09-01','owner decision','lsx-n4-key-01')$$,
  'LSX reference: R$ 6,90 per life');
select lives_ok($$select public.eva_franchise_tax_reference_register('a4100000-0000-4000-8000-000000000001','tax-n4-v1','SIMPLES_NACIONAL','Anexo V faixa 1',1550,'2026-09-01','owner approved','tax-n4-key-01')$$,
  'reference tax 15.5%');

-- ── 14. Extrato de todas as revendas ──
create temp table n4_fr as select public.eva_franchise_month_statements('a4100000-0000-4000-8000-000000000001','2026-09-01') as r;
select extensions.is((select jsonb_array_length(r->'units') from n4_fr), 1, 'one reseller in the statement');
-- Pagante: 30% x (3990 - 618 - 690) = 805. Cortesia: fora do repasse.
select extensions.is((select (r#>>'{totals,shareCents}')::bigint from n4_fr), 805::bigint,
  'the share counts only the paying client');
select extensions.is((select (r#>>'{totals,excludedShareCents}')::bigint from n4_fr), 805::bigint,
  'the courtesy payment is left out of the share');

-- ── 15. Fechamento do mês ──
create temp table n4_mc as select public.eva_finance_month_close_report('a4100000-0000-4000-8000-000000000001','2026-09-01') as r;
select extensions.is((select (r#>>'{dre,grossRevenueCents}')::bigint from n4_mc), 7980::bigint, 'gross revenue of the month');
select extensions.is((select (r#>>'{dre,taxCents}')::bigint from n4_mc), 1236::bigint, 'tax provision by the reference');
select extensions.is((select (r#>>'{dre,providerFeesCents}')::bigint from n4_mc), 398::bigint, 'Asaas fees');
select extensions.is((select (r#>>'{dre,franchiseShareCents}')::bigint from n4_mc), 805::bigint, 'franchise share');
select extensions.is((select jsonb_array_length(r->'lines') from n4_mc), 2, 'one line per payment for the accountant');
select extensions.is(
  (select (r#>>'{dre,resultCents}')::bigint
        = (r#>>'{dre,netRevenueCents}')::bigint - (r#>>'{dre,providerFeesCents}')::bigint
          - coalesce((r#>>'{dre,lsxCostCents}')::bigint,0) - (r#>>'{dre,franchiseShareCents}')::bigint from n4_mc),
  true, 'the result closes the simple DRE');
select throws_ok($$select public.eva_finance_month_close_freeze('a4100000-0000-4000-8000-000000000001','2026-09-01','fechamento setembro')$$,
  '55000', null, 'closing the month waits for the flag');
reset role;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('a4100000-0000-4000-8000-000000000001','eva.finance_month_close',true);
set local role authenticated;
select throws_ok(format($$select public.eva_finance_month_close_freeze('a4100000-0000-4000-8000-000000000001',%L,'fechamento cedo')$$,
    date_trunc('month', now() at time zone 'America/Sao_Paulo')::date),
  '22023', null, 'the current month cannot be closed');
select extensions.is(
  (public.eva_finance_month_close_freeze('a4100000-0000-4000-8000-000000000001','2026-09-01','fechamento setembro')->>'version')::integer,
  1, 'September is closed (version 1)');
select extensions.is(
  (public.eva_finance_month_close_freeze('a4100000-0000-4000-8000-000000000001','2026-09-01','reabertura com ajuste')->>'version')::integer,
  2, 'closing again creates a new version');
reset role;
select throws_ok($$update private.eva_finance_month_closes set reason='x' where empresa_id='a4100000-0000-4000-8000-000000000001'$$,
  '42501', null, 'a month close is never edited');

select set_config('request.jwt.claims','{"sub":"a4000000-0000-4000-8000-000000000002","role":"authenticated"}',true);
set local role authenticated;
select throws_ok($$select public.eva_finance_daily_reconciliation_report('a4100000-0000-4000-8000-000000000001')$$,
  '42501', null, 'an outsider cannot read the reconciliation');
select throws_ok($$select public.eva_finance_month_close_report('a4100000-0000-4000-8000-000000000001','2026-09-01')$$,
  '42501', null, 'an outsider cannot read the month close');
reset role;

select * from extensions.finish();
rollback;
