-- 20261028280000_eva_conciliacao_hora_em_hora: a conciliação roda de hora em hora, sem alerta
-- duplicado, e os alertas abertos chegam à Diretoria e ao Financeiro. Fixtures sintéticas,
-- desfeitas no rollback; nenhum envio e nenhuma chamada externa (o Asaas é lido do banco).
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
  ('ab000000-0000-4000-8000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','hr-owner@example.test','not-used',now(),'{"provider":"email"}','{}'::jsonb,now(),now()),
  ('ab000000-0000-4000-8000-000000000002','00000000-0000-0000-0000-000000000000','authenticated','authenticated','hr-outsider@example.test','not-used',now(),'{"provider":"email"}','{}'::jsonb,now(),now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('ab000000-0000-4000-8000-000000000001','N4 Owner','hr-owner@example.test',true),
  ('ab000000-0000-4000-8000-000000000002','N4 Outsider','hr-outsider@example.test',true)
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('ab100000-0000-4000-8000-000000000001','N4 Tenant','hr-tenant',true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('ab100000-0000-4000-8000-000000000001','ab000000-0000-4000-8000-000000000001','admin','{}'::jsonb,true)
on conflict (empresa_id, user_id) do update set active = true;
insert into public.user_roles (user_id, role) values ('ab000000-0000-4000-8000-000000000001','c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true,'ab000000-0000-4000-8000-000000000001',true,'ab000000-0000-4000-8000-000000000001','n4 pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;
insert into private.eva_business_units (id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent,
  external_share_bps, supervisor_user_id, franchise_owner_user_id, active) values
  ('ab200000-0000-4000-8000-000000000001','ab100000-0000-4000-8000-000000000001','N4-REV','Revenda N4',
   'franchise_external','management_only',0,3000,'ab000000-0000-4000-8000-000000000001','ab000000-0000-4000-8000-000000000001',true)
on conflict (id) do update set active = true;
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('ab300000-0000-4000-8000-000000000001','ab000000-0000-4000-8000-000000000001',
   'ab100000-0000-4000-8000-000000000001','Agente N4','receptive','active');
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('ab300000-0000-4000-8000-000000000002','ab000000-0000-4000-8000-000000000001',
   'Chip N4','n4-a','uazapi','connected','5541900004001');

-- Leads (status simulado): 1 PAGANTE, 2 CORTESIA, 3 SUSPENSO (LSX ainda ativa), 4 PAGANTE sem LSX,
-- 5 CANCELADO.
set local session_replication_role = replica;
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name) values
  ('ab400000-0000-4000-8000-000000000001','ab100000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),'Lead 1'),
  ('ab400000-0000-4000-8000-000000000002','ab100000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),'Lead 2'),
  ('ab400000-0000-4000-8000-000000000003','ab100000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),'Lead 3'),
  ('ab400000-0000-4000-8000-000000000004','ab100000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),'Lead 4'),
  ('ab400000-0000-4000-8000-000000000005','ab100000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),'Lead 5');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, phone, legacy_source, legacy_id, source_lead_id) values
  ('ab500000-0000-4000-8000-000000000001','ab100000-0000-4000-8000-000000000001','person','Cliente Um','5541988884001','n4','c1','ab400000-0000-4000-8000-000000000001'),
  ('ab500000-0000-4000-8000-000000000002','ab100000-0000-4000-8000-000000000001','person','Cliente Dois','5541988884002','n4','c2','ab400000-0000-4000-8000-000000000002'),
  ('ab500000-0000-4000-8000-000000000005','ab100000-0000-4000-8000-000000000001','person','Cliente Cinco','5541988884005','n4','c5','ab400000-0000-4000-8000-000000000005');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents,
  legacy_source, legacy_id, business_unit_id, commercial_snapshot, cancelled_at, activated_at) values
  ('ab600000-0000-4000-8000-000000000001','ab100000-0000-4000-8000-000000000001','ab500000-0000-4000-8000-000000000001','N4-1','active',3990,'n4','k1',
   'ab200000-0000-4000-8000-000000000001','{"patientPlan":{"totalLives":1}}',null,'2026-09-01'),
  ('ab600000-0000-4000-8000-000000000002','ab100000-0000-4000-8000-000000000001','ab500000-0000-4000-8000-000000000002','N4-2','active',3990,'n4','k2',
   'ab200000-0000-4000-8000-000000000001','{"patientPlan":{"totalLives":1}}',null,'2026-09-01'),
  ('ab600000-0000-4000-8000-000000000005','ab100000-0000-4000-8000-000000000001','ab500000-0000-4000-8000-000000000005','N4-5','cancelled',3990,'n4','k5',
   null,'{"patientPlan":{"totalLives":1}}','2026-10-01','2026-09-01');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id, external_charge_id) values
  -- D0 de hoje para PAGANTE e CORTESIA (régua).
  ('ab700000-0000-4000-8000-000000000001','ab100000-0000-4000-8000-000000000001','ab600000-0000-4000-8000-000000000001',2,pg_temp.today_sp(0),3990,'pending','n4','i1',null),
  ('ab700000-0000-4000-8000-000000000002','ab100000-0000-4000-8000-000000000001','ab600000-0000-4000-8000-000000000002',2,pg_temp.today_sp(0),3990,'pending','n4','i2',null),
  -- Setembro pagos (fechamento e extrato).
  ('ab700000-0000-4000-8000-000000000011','ab100000-0000-4000-8000-000000000001','ab600000-0000-4000-8000-000000000001',1,'2026-09-10',3990,'paid','n4','i11',null),
  ('ab700000-0000-4000-8000-000000000012','ab100000-0000-4000-8000-000000000001','ab600000-0000-4000-8000-000000000002',1,'2026-09-10',3990,'paid','n4','i12',null),
  -- Pago no Asaas, parcela ainda aberta.
  ('ab700000-0000-4000-8000-000000000013','ab100000-0000-4000-8000-000000000001','ab600000-0000-4000-8000-000000000001',3,pg_temp.today_sp(20),3990,'pending','n4','i13',null),
  -- Contrato cancelado com cobrança viva no Asaas.
  ('ab700000-0000-4000-8000-000000000015','ab100000-0000-4000-8000-000000000001','ab600000-0000-4000-8000-000000000005',2,pg_temp.today_sp(5),3990,'pending','n4','i15','pay_n4_live');
insert into public.eva_finance_payments(id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at) values
  ('ab800000-0000-4000-8000-000000000011','ab100000-0000-4000-8000-000000000001','ab700000-0000-4000-8000-000000000011','fixture','n4-p11','confirmed',3990,'2026-09-10 15:00:00+00'),
  ('ab800000-0000-4000-8000-000000000012','ab100000-0000-4000-8000-000000000001','ab700000-0000-4000-8000-000000000012','fixture','n4-p12','confirmed',3990,'2026-09-10 15:00:00+00'),
  ('ab800000-0000-4000-8000-000000000013','ab100000-0000-4000-8000-000000000001','ab700000-0000-4000-8000-000000000013','asaas','hr-p13','confirmed',3990,pg_temp.at_sp(0,1));
insert into public.eva_finance_receivables(empresa_id, payment_id, gross_amount_cents, tax_amount_cents, net_amount_cents, status, available_at, source_contract_id, provider_fee_amount_cents) values
  ('ab100000-0000-4000-8000-000000000001','ab800000-0000-4000-8000-000000000011',3990,0,3990,'available','2026-09-10 15:00:00+00','ab600000-0000-4000-8000-000000000001',199),
  ('ab100000-0000-4000-8000-000000000001','ab800000-0000-4000-8000-000000000012',3990,0,3990,'available','2026-09-10 15:00:00+00','ab600000-0000-4000-8000-000000000002',199);
-- LSX: lead 3 com cadastro ativo e última sync PAGANTE; lead 1 com cadastro ativo.
insert into public.eva_clinic_provider_bindings(empresa_id, product_id, client_id, provider_key, provider_client_ref_hash, status) values
  ('ab100000-0000-4000-8000-000000000001',gen_random_uuid(),'ab400000-0000-4000-8000-000000000003','MOBIMEDICAL',repeat('a',64),'ACTIVE'),
  ('ab100000-0000-4000-8000-000000000001',gen_random_uuid(),'ab400000-0000-4000-8000-000000000001','MOBIMEDICAL',repeat('b',64),'ACTIVE');
insert into private.eva_clinic_financial_syncs(empresa_id, product_id, client_id, actor_user_id, native_session_id, proof_hash,
  cpf_sha256, config_sha256, financial_version, financial_state, status, consent_command_id, dispatch_command_id,
  receipt_command_id, provider_patient_id, tag_id, receipt_hash, updated_at) values
  ('ab100000-0000-4000-8000-000000000001',gen_random_uuid(),'ab400000-0000-4000-8000-000000000003',gen_random_uuid(),gen_random_uuid(),
   repeat('c',64),repeat('d',64),repeat('e',64),repeat('f',64),'{"financialStatus":"PAGANTE"}','VERIFIED',gen_random_uuid(),gen_random_uuid(),
   gen_random_uuid(),'123','45',repeat('1',64),now() - interval '5 days');
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, last_message_at) values
  ('ab900000-0000-4000-8000-000000000001','ab300000-0000-4000-8000-000000000001','ab300000-0000-4000-8000-000000000002',
   'ab100000-0000-4000-8000-000000000001','5541988884001','active',now()),
  ('ab900000-0000-4000-8000-000000000002','ab300000-0000-4000-8000-000000000001','ab300000-0000-4000-8000-000000000002',
   'ab100000-0000-4000-8000-000000000001','5541988884002','active',now());
set local session_replication_role = origin;

create or replace function public.eva_client_status_resolve(p_empresa uuid, p_client_id uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select case p_client_id
    when 'ab400000-0000-4000-8000-000000000001' then '{"status":"PAGANTE","statusSince":"2026-09-01T00:00:00Z"}'
    when 'ab400000-0000-4000-8000-000000000002' then '{"status":"CORTESIA","statusSince":"2026-09-01T00:00:00Z"}'
    when 'ab400000-0000-4000-8000-000000000003' then '{"status":"SUSPENSO","statusSince":"2026-10-01T00:00:00Z"}'
    when 'ab400000-0000-4000-8000-000000000004' then '{"status":"PAGANTE","statusSince":"2026-09-01T00:00:00Z"}'
    when 'ab400000-0000-4000-8000-000000000005' then '{"status":"CANCELADO","statusSince":"2026-10-01T00:00:00Z"}'
  end::jsonb
$$;

-- ── Acesso ──
select extensions.ok(
  not has_function_privilege('authenticated','public.eva_finance_daily_reconciliation_tick(integer,timestamptz)','EXECUTE')
  and not has_function_privilege('anon','public.eva_finance_reconciliation_alerts(uuid)','EXECUTE')
  and not has_function_privilege('service_role','public.eva_finance_reconciliation_alerts(uuid)','EXECUTE')
  and has_function_privilege('authenticated','public.eva_finance_reconciliation_alerts(uuid)','EXECUTE')
  and has_function_privilege('service_role','public.eva_finance_daily_reconciliation_tick(integer,timestamptz)','EXECUTE'),
  'the tick is for the scheduler; the alert list is for the board and finance only');
select extensions.ok(
  (select bool_and(prosecdef) from pg_proc where proname in ('eva_finance_reconciliation_alerts','eva_diretoria_atencao')
    and pronamespace='public'::regnamespace),
  'the patched board function stays SECURITY DEFINER');

select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select extensions.is(
  jsonb_array_length(public.eva_finance_daily_reconciliation_tick(20, pg_temp.at_sp(0,3))->'processed'), 0,
  'flag off: nothing runs');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('ab100000-0000-4000-8000-000000000001','eva.finance_daily_reconciliation',true);

-- ── 1ª rodada do dia (3h): já roda de madrugada ──
create temp table hr_t1 as select public.eva_finance_daily_reconciliation_tick(20, pg_temp.at_sp(0,3)) as r;
select extensions.is((select jsonb_array_length(r->'processed') from hr_t1), 1, 'it also runs before 6h');
select extensions.ok(
  (select summary#>'{counts,asaas_reconciliation_not_running}' is null from private.eva_finance_daily_reconciliations
    where empresa_id='ab100000-0000-4000-8000-000000000001' and report_date=pg_temp.today_sp(0)),
  'before 6h the missing Asaas close of yesterday is not yet a divergence');
create temp table hr_n1 as
select count(*)::integer as n from public.eva_data_quality_issues
 where empresa_id='ab100000-0000-4000-8000-000000000001' and entity_type='finance.daily_reconciliation' and status='OPEN';
select extensions.ok((select n from hr_n1) >= 4, 'alerts opened for the divergences');
select extensions.is(
  (select (r#>>'{processed,0,alertsOpened}')::integer from hr_t1), (select n from hr_n1),
  'the tick reports the alerts it opened');
select extensions.is(
  jsonb_array_length(public.eva_finance_daily_reconciliation_tick(20, pg_temp.at_sp(0,3) + interval '30 minutes')->'processed'), 0,
  'one run per hour');

-- ── Hora seguinte, nada mudou: nenhum alerta novo, nenhum evento novo ──
create temp table hr_ev as
select count(*)::integer as n from public.eva_event_ledger
 where empresa_id='ab100000-0000-4000-8000-000000000001' and event_type='finance.daily_reconciliation.generated';
create temp table hr_t2 as select public.eva_finance_daily_reconciliation_tick(20, pg_temp.at_sp(0,4)) as r;
select extensions.is((select r#>>'{processed,0,run}' from hr_t2), '2', 'the second run of the day');
select extensions.is(
  (select (r#>>'{processed,0,alertsOpened}')||'/'||(r#>>'{processed,0,alertsChanged}')||'/'||(r#>>'{processed,0,alertsResolved}') from hr_t2),
  '0/0/0', 'same divergences: no new, changed or closed alert');
select extensions.is(
  (select count(*)::integer from public.eva_data_quality_issues
    where empresa_id='ab100000-0000-4000-8000-000000000001' and entity_type='finance.daily_reconciliation' and status='OPEN'),
  (select n from hr_n1), 'no duplicated alert');
select extensions.is(
  (select count(*)::integer from public.eva_event_ledger
    where empresa_id='ab100000-0000-4000-8000-000000000001' and event_type='finance.daily_reconciliation.generated'),
  (select n from hr_ev), 'a quiet hour writes no event');

-- ── Mudou: o alerta existente é atualizado, não duplicado ──
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id, external_charge_id) values
  ('ab700000-0000-4000-8000-000000000016','ab100000-0000-4000-8000-000000000001','ab600000-0000-4000-8000-000000000005',3,pg_temp.today_sp(6),3990,'pending','hr','i16','pay_hr_live2');
create temp table hr_t3 as select public.eva_finance_daily_reconciliation_tick(20, pg_temp.at_sp(0,5)) as r;
select extensions.ok((select (r#>>'{processed,0,alertsChanged}')::integer >= 1 from hr_t3), 'a changed divergence updates its alert');
select extensions.is(
  (select (evidence->>'count')::integer from public.eva_data_quality_issues
    where empresa_id='ab100000-0000-4000-8000-000000000001' and issue_code='finance_recon_charge_open_cancelled_contract' and status='OPEN'),
  2, 'the alert now counts two live charges');
select extensions.is(
  (select count(*)::integer from public.eva_data_quality_issues
    where empresa_id='ab100000-0000-4000-8000-000000000001' and entity_type='finance.daily_reconciliation' and status='OPEN'),
  (select n from hr_n1), 'still one alert per kind');

-- ── Sumiu: o alerta fecha sozinho (só o alerta; nada é corrigido) ──
delete from public.eva_finance_installments
 where id in ('ab700000-0000-4000-8000-000000000015','ab700000-0000-4000-8000-000000000016');
create temp table hr_t4 as select public.eva_finance_daily_reconciliation_tick(20, pg_temp.at_sp(0,6)) as r;
select extensions.ok((select (r#>>'{processed,0,alertsResolved}')::integer >= 1 from hr_t4), 'a gone divergence closes its alert');
select extensions.is(
  (select count(*)::integer from public.eva_data_quality_issues
    where empresa_id='ab100000-0000-4000-8000-000000000001' and issue_code='finance_recon_charge_open_cancelled_contract' and status='OPEN'),
  0, 'no open alert for the divergence that is gone');
select extensions.ok(
  (select summary#>'{counts,asaas_reconciliation_not_running}' is not null from private.eva_finance_daily_reconciliations
    where empresa_id='ab100000-0000-4000-8000-000000000001' and report_date=pg_temp.today_sp(0)),
  'from 6h on, a missing Asaas close counts');

-- ── Novo dia: o alerta de ontem fecha e o de hoje abre ──
create temp table hr_t5 as select public.eva_finance_daily_reconciliation_tick(20, pg_temp.at_sp(1,9)) as r;
select extensions.is((select r#>>'{processed,0,run}' from hr_t5), '1', 'a new day starts a new report');
select extensions.is(
  (select count(distinct entity_id)::integer from public.eva_data_quality_issues
    where empresa_id='ab100000-0000-4000-8000-000000000001' and entity_type='finance.daily_reconciliation' and status='OPEN'),
  1, 'only today''s report keeps open alerts');
select extensions.ok(
  not exists(select 1 from public.eva_data_quality_issues q, private.eva_finance_daily_reconciliations r
    where q.entity_id=r.id and q.entity_type='finance.daily_reconciliation' and q.status='OPEN'
      and r.report_date <> pg_temp.today_sp(1)),
  'yesterday''s alerts are closed');

-- ── Nenhum efeito externo ──
select extensions.ok(
  not exists(select 1 from public.eva_data_quality_issues q
    where q.entity_type='finance.daily_reconciliation' and (q.evidence->>'externalEffects')::boolean is distinct from false),
  'alerts say there is no external effect');
select extensions.is(
  (select count(*)::integer from public.eva_finance_installments where id='ab700000-0000-4000-8000-000000000013' and status='pending'),
  1, 'the reconciliation corrects nothing: the open installment stays open');

-- ── Diretoria e Financeiro leem os alertas; quem é de fora, não ──
select set_config('request.jwt.claims','{"sub":"ab000000-0000-4000-8000-000000000001","role":"authenticated"}',true);
select set_config('request.jwt.claim.role','authenticated',true);
set local role authenticated;
select extensions.is(
  (public.eva_finance_reconciliation_alerts('ab100000-0000-4000-8000-000000000001')->>'open')::integer,
  (select count(*)::integer from public.eva_data_quality_issues
    where empresa_id='ab100000-0000-4000-8000-000000000001' and entity_type='finance.daily_reconciliation' and status='OPEN'),
  'the finance list counts the open alerts');
select extensions.ok(
  (public.eva_finance_reconciliation_alerts('ab100000-0000-4000-8000-000000000001')->>'enabled')::boolean
  and (public.eva_finance_reconciliation_alerts('ab100000-0000-4000-8000-000000000001')->>'lastRunAt') is not null,
  'the list says the check is on and when it last ran');
select extensions.ok(
  not exists(select 1 from jsonb_array_elements(public.eva_finance_reconciliation_alerts('ab100000-0000-4000-8000-000000000001')->'alerts') a,
    jsonb_object_keys(a) k where k not in ('id','code','severity','label','action','count','reportDate','detectedAt','changedAt','sample')),
  'the list carries no personal data');
select extensions.is(
  (public.eva_diretoria_atencao('ab100000-0000-4000-8000-000000000001')#>>'{finance_reconciliation,open}')::integer,
  (public.eva_finance_reconciliation_alerts('ab100000-0000-4000-8000-000000000001')->>'open')::integer,
  'the board''s "needs attention" counts the same alerts');
select extensions.ok(
  public.eva_diretoria_atencao('ab100000-0000-4000-8000-000000000001') ? 'data_quality_open',
  'the board keeps its other counts');
reset role;

select set_config('request.jwt.claims','{"sub":"ab000000-0000-4000-8000-000000000002","role":"authenticated"}',true);
set local role authenticated;
select throws_ok($$select public.eva_finance_reconciliation_alerts('ab100000-0000-4000-8000-000000000001')$$,
  '42501', null, 'an outsider cannot read the alerts');
reset role;

select * from extensions.finish();
rollback;
