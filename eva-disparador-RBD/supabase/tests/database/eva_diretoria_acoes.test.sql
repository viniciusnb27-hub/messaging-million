-- Synthetic database contract only: no patient, provider, or production data.
-- Ações da Diretoria (20261027070000, 20261027070100): cancelar plano, cortesia cancelada
-- como CANCELADO, mesclar duplicados, arquivar lead e encerrar vínculo.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- 1. Grants, definer settings and the new flag.
select ok((select bool_and(p.prosecdef and p.proconfig=array['search_path=""']
    and has_function_privilege('authenticated',p.oid,'execute') and not has_function_privilege('anon',p.oid,'execute')
    and not has_function_privilege('service_role',p.oid,'execute'))
  from pg_proc p where p.oid in ('public.eva_diretoria_cancel_plan(uuid,uuid,text,boolean)'::regprocedure,
    'public.eva_diretoria_cancel_plan_quote(uuid,uuid)'::regprocedure,'public.eva_diretoria_merge_leads(uuid,uuid,uuid,text)'::regprocedure,
    'public.eva_diretoria_archive_lead(uuid,uuid,text)'::regprocedure,'public.eva_diretoria_end_link(uuid,uuid,text)'::regprocedure)),
  'the Diretoria RPCs are definers with an empty search_path, for signed-in users only');
select ok((select bool_and(not has_function_privilege('authenticated',p.oid,'execute') and not has_function_privilege('service_role',p.oid,'execute'))
  from pg_proc p where p.oid in ('private.eva_finance_contract_cancel_apply(uuid,uuid,text,jsonb,boolean,boolean,boolean,text,uuid,text,text)'::regprocedure,
    'private.eva_diretoria_cancel_target(uuid,uuid,uuid)'::regprocedure,'private.eva_diretoria_actor_assert(uuid)'::regprocedure,
    'private.eva_diretoria_lead_archive_apply(uuid,uuid,uuid,text,text,jsonb)'::regprocedure)),
  'the helpers have no API access');
select ok((select relrowsecurity from pg_class where oid='private.eva_diretoria_client_cancellations'::regclass)
  and not has_table_privilege('authenticated','private.eva_diretoria_client_cancellations','select')
  and not has_table_privilege('service_role','private.eva_diretoria_client_cancellations','select'),
  'the Diretoria decision table is private');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.diretoria_cancel_asaas'),false,
  'the Asaas effect flag starts off');
select is((select count(*)::integer from pg_proc where proname='eva_f7_patch'),0,'the patch helper is removed');
select ok(has_function_privilege('authenticated','public.eva_patient_plan_cancel(uuid,text,text,text)','execute')
  and not has_function_privilege('service_role','public.eva_patient_plan_cancel(uuid,text,text,text)','execute')
  and (select prosecdef and proconfig=array['search_path=""'] from pg_proc where oid='public.eva_patient_plan_cancel(uuid,text,text,text)'::regprocedure),
  'the patient cancel keeps its grants and settings');

-- 2. Fixture: the owner (Diretoria), a seller, a patient and a MobiMedical company.
insert into auth.users(id,aud,role,email,phone,phone_confirmed_at,created_at,updated_at) values
 ('f7010000-0000-4000-8000-000000000001','authenticated','authenticated','owner.f7@example.invalid',null,null,now(),now()),
 ('f7010000-0000-4000-8000-000000000002','authenticated','authenticated','seller.f7@example.invalid',null,null,now(),now()),
 ('f7010000-0000-4000-8000-000000000003','authenticated','authenticated',null,'5511999007003',now(),now(),now());
insert into public.profiles(id,name,active) values
 ('f7010000-0000-4000-8000-000000000001','Synthetic owner',true),
 ('f7010000-0000-4000-8000-000000000002','Synthetic seller',true),
 ('f7010000-0000-4000-8000-000000000003','Synthetic patient',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('f7010000-0000-4000-8000-000000000001','c_level'),('f7010000-0000-4000-8000-000000000002','seller'),
 ('f7010000-0000-4000-8000-000000000003','client') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'f7010000-0000-4000-8000-000000000001','f7010000-0000-4000-8000-000000000001','Synthetic F7 certification; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('f7010000-0000-4000-8000-000000000001','Synthetic owner','owner.f7@example.invalid',null,null,'c_level','active','supabase'),
 ('f7010000-0000-4000-8000-000000000002','Synthetic seller','seller.f7@example.invalid','5511999007002',null,'seller','active','supabase'),
 ('f7010000-0000-4000-8000-000000000003','Synthetic patient',null,'5511999007003','52998224725','client','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('f7020000-0000-4000-8000-000000000001','F7 Test','f7-test',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('f7020000-0000-4000-8000-000000000001','f7010000-0000-4000-8000-000000000001','admin',true),
 ('f7020000-0000-4000-8000-000000000001','f7010000-0000-4000-8000-000000000002','admin',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
select set_config('test.terms_sha',(select content_sha256 from private.eva_patient_terms_versions where version_id='portal-paciente-termos-v3'),true);
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('f7030000-0000-4000-8000-000000000001','f7010000-0000-4000-8000-000000000001','f7020000-0000-4000-8000-000000000001','Synthetic agent','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('f7020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','f7030000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('f7040000-0000-4000-8000-000000000001','Synthetic F7','f7010000-0000-4000-8000-000000000001','f7020000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('f7050000-0000-4000-8000-000000000001','f7040000-0000-4000-8000-000000000001','Synthetic','f7020000-0000-4000-8000-000000000001');
-- 01 courtesy cancelled by the Diretoria, 02 courtesy closed as CANCELADA earlier, 03 courtesy that only
-- expired, 04 plan with fine, 05 plan with the fine waived, 06 lead without anything.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number)
select ('f7060000-0000-4000-8000-00000000000'||n)::uuid,'f7020000-0000-4000-8000-000000000001','f7040000-0000-4000-8000-000000000001',
  'f7050000-0000-4000-8000-000000000001','Synthetic F7 '||n,'551199900710'||n from generate_series(1,6) n;
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('f7020000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'f7010000-0000-4000-8000-000000000001');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('f7020000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('f7070000-0000-4000-8000-000000000001','f7020000-0000-4000-8000-000000000001','mobimedical','Individual','monthly',3990,true,'f7-fixture','pa_individual');
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id) values
 ('f7070000-0000-4000-8000-000000000002','f7020000-0000-4000-8000-000000000001','mobimedical','Synthetic Dual','monthly',5990,true,'f7-fixture','dual',current_setting('test.product')::uuid);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select set_config('request.jwt.claim.role','service_role',true);
select is(public.eva_finance_approve_patient_plan_offer('f7020000-0000-4000-8000-000000000001','f7010000-0000-4000-8000-000000000001',
  'f7070000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'INDIVIDUAL','synthetic laboratory','f7-individual',
  now()-interval '1 day',now()+interval '1 year','f7-approval-1','Synthetic approval; no provider effects')->>'totalLives','1','Individual offer approved');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values('f7020000-0000-4000-8000-000000000001','eva.clinic_courtesy',true);
select is(public.eva_clinic_courtesy_grant(('f7060000-0000-4000-8000-00000000000'||n)::uuid,30,'Fixture F7')->>'outcome','GRANTED',
  'courtesy fixture '||n) from generate_series(1,3) n;
-- 03: the courtesy only expired (sweep), it stays an opportunity.
update private.eva_clinic_courtesies set ends_at=starts_at where client_id='f7060000-0000-4000-8000-000000000003';
select private.eva_clinic_courtesy_expiry_sweep('f7020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid);
select set_config('request.jwt.claim.role','',true);

create function pg_temp.st(p_n integer) returns text language sql as $$
  select status from public.eva_client_status('f7020000-0000-4000-8000-000000000001',
    array[('f7060000-0000-4000-8000-00000000000'||p_n)::uuid]) $$;

-- Patient Terms and two prepaid plans with an Asaas subscription, fidelity started 40 days ago.
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
 values ('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000004','f7010000-0000-4000-8000-000000000003','ACTIVE');
insert into auth.sessions(id,user_id,aal,created_at,updated_at)
 values ('f7080000-0000-4000-8000-000000000001','f7010000-0000-4000-8000-000000000003','aal1',now(),now());
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 values ('f7010000-0000-4000-8000-000000000003','f7020000-0000-4000-8000-000000000001');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash)
 values (repeat('7',64),'f7010000-0000-4000-8000-000000000003','f7080000-0000-4000-8000-000000000001',
  encode(extensions.digest(repeat('1',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('2',64));
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id,legacy_source,legacy_id) values
 ('f7090000-0000-4000-8000-000000000004','f7020000-0000-4000-8000-000000000001','person','Synthetic F7 4','52998224725','f7060000-0000-4000-8000-000000000004','f7-fixture','p4'),
 ('f7090000-0000-4000-8000-000000000005','f7020000-0000-4000-8000-000000000001','person','Synthetic F7 5','11144477735','f7060000-0000-4000-8000-000000000005','f7-fixture','p5');
select set_config('test.snapshot',jsonb_build_object('patientPlan',jsonb_build_object('planCode','DUAL','totalLives',2),
  'offer',jsonb_build_object('sale_product_id',current_setting('test.product')))::text,true);
select set_config('request.jwt.claims','{"role":"authenticated","sub":"f7010000-0000-4000-8000-000000000003","session_id":"f7080000-0000-4000-8000-000000000001"}',true);
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('1',64))::text,true);
set local role authenticated;
select is(public.eva_patient_terms_accept('portal-paciente-termos-v3',current_setting('test.terms_sha'),'UA',null)->>'accepted','true','fixture accepts the Terms');
reset role;
insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,source_lead_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id,commercial_snapshot)
select ('f70a0000-0000-4000-8000-00000000000'||n)::uuid,'f7020000-0000-4000-8000-000000000001',('f7090000-0000-4000-8000-00000000000'||n)::uuid,
  'f7070000-0000-4000-8000-000000000002',('f7060000-0000-4000-8000-00000000000'||n)::uuid,'f7-contract-'||n,'draft',5990,'eva_patient_plan','f7-c-'||n,
  current_setting('test.snapshot')::jsonb from generate_series(4,5) n;
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
select ('f70b0000-0000-4000-8000-00000000000'||n)::uuid,'f7020000-0000-4000-8000-000000000001',('f70a0000-0000-4000-8000-00000000000'||n)::uuid,
  1,current_date-40,5990,'paid','f7-fixture','prepaid:'||n from generate_series(4,5) n;
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
  required_capability,risk_class,external_effect,reason_code,actor_user_id)
select ('f70c0000-0000-4000-8000-00000000000'||n)::uuid,'f7020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  'patient.plan.subscription.transition','finance.contract',('f70a0000-0000-4000-8000-00000000000'||n)::uuid,'f7-command-'||n,'{}','EXECUTED',
  'patient.plan.self','HIGH',false,'FINANCE_CONTROL','f7010000-0000-4000-8000-000000000003' from generate_series(4,5) n;
insert into private.eva_finance_accepted_sale_checkout_intents(id,empresa_id,contract_id,installment_id,product_id,actor_user_id,preparation_command_id,
  idempotency_key,request_hash,external_reference,account_ref,provider_customer_id,provider_payment_id,status)
select ('f70d0000-0000-4000-8000-00000000000'||n)::uuid,'f7020000-0000-4000-8000-000000000001',('f70a0000-0000-4000-8000-00000000000'||n)::uuid,
  ('f70b0000-0000-4000-8000-00000000000'||n)::uuid,current_setting('test.product')::uuid,'f7010000-0000-4000-8000-000000000003',
  ('f70c0000-0000-4000-8000-00000000000'||n)::uuid,'f7-intent-'||n,repeat('a',64),'f7-ref-'||n,'acct-f7','cus_f7_'||n,'pay_f7_'||n,'CREATED'
  from generate_series(4,5) n;
insert into private.eva_patient_plan_subscriptions(id,contract_id,intent_id,empresa_id,product_id,actor_user_id,external_reference,
  amount_cents,first_due_date,account_ref,provider_subscription_id,provider_customer_id,status)
select ('f70e0000-0000-4000-8000-00000000000'||n)::uuid,('f70a0000-0000-4000-8000-00000000000'||n)::uuid,('f70d0000-0000-4000-8000-00000000000'||n)::uuid,
  'f7020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'f7010000-0000-4000-8000-000000000003',
  'f7-ref-'||n,5990,current_date-40,'acct-f7','sub_f7_'||n,'cus_f7_'||n,'CREATED' from generate_series(4,5) n;
select set_config('eva.contract_fidelity_writer','on',true);
update public.eva_finance_contracts set fidelity_months=12,fidelity_starts_on=(now() at time zone 'America/Sao_Paulo')::date-40,
  fidelity_ends_on=((now() at time zone 'America/Sao_Paulo')::date-40+interval '12 months')::date
 where id in ('f70a0000-0000-4000-8000-000000000004','f70a0000-0000-4000-8000-000000000005');
select set_config('eva.contract_fidelity_writer','off',true);
select set_config('request.headers','',true);

-- 3. Who may cancel: only the Diretoria.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"f7010000-0000-4000-8000-000000000002"}',true);
set local role authenticated;
select throws_ok($$select public.eva_diretoria_cancel_plan('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000001','Pedido do cliente')$$,
  '42501',null,'a seller cannot cancel');
select throws_ok($$select public.eva_diretoria_merge_leads('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000001',
  'f7060000-0000-4000-8000-000000000006','Duplicado')$$,'42501',null,'a seller cannot merge');
select throws_ok($$select public.eva_diretoria_archive_lead('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000006','Teste')$$,
  '42501',null,'a seller cannot archive');
reset role;

select set_config('request.jwt.claims','{"role":"authenticated","sub":"f7010000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(pg_temp.st(1),'CORTESIA','01 starts as a courtesy');
select is(pg_temp.st(3),'OPORTUNIDADE','an expired courtesy is an opportunity');
select throws_ok($$select public.eva_diretoria_cancel_plan('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000001',' ')$$,
  '22023','Escreva o motivo do cancelamento.','a reason is required');
select throws_ok($$select public.eva_diretoria_cancel_plan('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000006','Pedido do cliente')$$,
  '22023','Este cliente não tem plano nem cortesia para cancelar.','nothing to cancel is refused');
select throws_ok($$select public.eva_diretoria_cancel_plan('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000003','Pedido do cliente')$$,
  '22023','Este cliente não tem plano nem cortesia para cancelar.','an expired courtesy is not cancelled');
select ok((select (q->>'canCancel')::boolean and q->>'courtesyStatus'='ATIVA' and q->>'statusNow'='CORTESIA'
  from public.eva_diretoria_cancel_plan_quote('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000001') q),
  'the quote shows the active courtesy');

-- 4. Courtesy cancelled by the Diretoria: CANCELADO, one status.changed.
select ok((select r->>'status'='CANCELADO' and r->>'statusBefore'='CORTESIA' and r->>'statusAfter'='CANCELADO'
    and r->>'lsx'='FILA_CORTESIA' and r->>'asaas'='NAO_PRECISA' and r->>'replayed'='false'
  from public.eva_diretoria_cancel_plan('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000001','Pedido do cliente') r),
  'the Diretoria cancels a courtesy');
select is(pg_temp.st(1),'CANCELADO','a courtesy cancelled by the Diretoria is CANCELADO');
select is(public.eva_diretoria_cancel_plan('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000001','Pedido do cliente')->>'replayed',
  'true','cancelling again is a replay');
reset role;
select is((select status from private.eva_clinic_courtesies where client_id='f7060000-0000-4000-8000-000000000001'),'CANCELADA',
  'the courtesy is closed as CANCELADA');
select is((select count(*)::integer from public.eva_event_ledger where aggregate_id='f7060000-0000-4000-8000-000000000001'
  and event_type='status.changed' and payload->>'status_after'='CANCELADO'),1,'one status.changed to CANCELADO');
select is((select count(*)::integer from public.eva_event_ledger where aggregate_id='f7060000-0000-4000-8000-000000000001'
  and event_type='plan.cancelled' and reason_code='DIRETORIA_PLAN_CANCEL' and not payload ? 'reason'),1,'one plan.cancelled without free text');
select ok((select status='CANCELADO' and detail->>'lsx_active'='false' from public.eva_client_status('f7020000-0000-4000-8000-000000000001',
  array['f7060000-0000-4000-8000-000000000001']::uuid[])),'CANCELADO is inactive in LSX');

-- 5. A courtesy closed as CANCELADA without the Diretoria cancel stays an opportunity; the
-- Diretoria cancel afterwards (the "não contatar" case) turns it into CANCELADO.
reset role;
select set_config('test.k2',(select id::text from private.eva_clinic_courtesies where client_id='f7060000-0000-4000-8000-000000000002'),true);
select set_config('test.fine',private.eva_finance_contract_fidelity_quote('f70a0000-0000-4000-8000-000000000005',now())->>'fineCents',true);
select set_config('request.jwt.claims','{"role":"authenticated","sub":"f7010000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(public.eva_clinic_courtesy_close('f7020000-0000-4000-8000-000000000001',
  current_setting('test.k2')::uuid,'Concedida por engano','CANCELADA')->>'status',
  'CANCELADA','a courtesy is closed as CANCELADA');
select is(pg_temp.st(2),'OPORTUNIDADE','closing alone keeps an opportunity');
select is(public.eva_diretoria_cancel_plan('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000002','Não contatar')->>'lsx',
  'JA_ENCERRADO','the Diretoria cancels a closed courtesy');
select is(pg_temp.st(2),'CANCELADO','and the client is CANCELADO');
select is(pg_temp.st(3),'OPORTUNIDADE','an expired courtesy is still an opportunity');

-- 6. Plan with fine: fidelity rule, access cut now, Asaas held behind the flag.
select isnt(pg_temp.st(4),'CANCELADO','04 is not cancelled yet');
select ok((select (q->>'fineCents')::bigint>0 and q->>'fineReason'='EARLY_CANCELLATION'
  from public.eva_diretoria_cancel_plan_quote('f7020000-0000-4000-8000-000000000001','f70a0000-0000-4000-8000-000000000004') q),
  'the quote has the fidelity fine');
select set_config('test.r4',public.eva_diretoria_cancel_plan('f7020000-0000-4000-8000-000000000001',
  'f7060000-0000-4000-8000-000000000004','Pedido do cliente por telefone')::text,true);
select ok((select (r->>'fineCents')::bigint=current_setting('test.fine')::bigint and (r->>'fineCents')::bigint>0
    and r->>'asaas'='RETIDO_FLAG' and r->>'statusAfter'='CANCELADO' and r->>'feeWaived'='false'
  from (select current_setting('test.r4')::jsonb r) x),'the fine follows the rule and Asaas is held');
select is(pg_temp.st(4),'CANCELADO','04 is CANCELADO');
reset role;
select ok((select c.channel='DIRETORIA' and c.access_until=c.cancelled_at and not c.provider_cancellation_pending
    and c.fine_installment_id is not null and c.cancel_reason is not null and c.requested_by_user_id='f7010000-0000-4000-8000-000000000001'
  from private.eva_finance_contract_cancellations c where c.contract_id='f70a0000-0000-4000-8000-000000000004'),
  'the cancellation record: Diretoria channel, access ends now, fine installment, no provider cancel');
select ok((select status='cancelled' and cancellation_reason='DIRETORIA' from public.eva_finance_contracts
  where id='f70a0000-0000-4000-8000-000000000004'),'the contract is cancelled by the Diretoria');
select is((select status from private.eva_patient_plan_subscriptions where id='f70e0000-0000-4000-8000-000000000004'),'CANCELLED',
  'the subscription is cancelled in Eva');
select is((select count(*)::integer from private.eva_finance_contract_provider_cancels where contract_id='f70a0000-0000-4000-8000-000000000004'),0,
  'nothing in the Asaas queue with the flag off');
select is((select count(*)::integer from public.eva_data_quality_issues where issue_code='diretoria_cancel_asaas_retido'
  and empresa_id='f7020000-0000-4000-8000-000000000001' and status='OPEN'),1,'the finance team is warned');
-- Turning the flag on and repeating releases the existing Asaas queue.
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values('f7020000-0000-4000-8000-000000000001','eva.diretoria_cancel_asaas',true);
set local role authenticated;
select ok((select r->>'replayed'='true' and r->>'released'='true' and r->>'asaas'='NA_FILA'
  from public.eva_diretoria_cancel_plan('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000004','Pedido do cliente por telefone') r),
  'with the flag on, repeating releases the Asaas cancel');
reset role;
select is((select count(*)::integer from private.eva_finance_contract_provider_cancels where contract_id='f70a0000-0000-4000-8000-000000000004'
  and status='PENDING'),1,'one Asaas cancel task in the existing queue');
select is((select count(*)::integer from public.eva_data_quality_issues where issue_code='diretoria_cancel_asaas_retido'
  and empresa_id='f7020000-0000-4000-8000-000000000001' and status='OPEN'),0,'the warning is resolved');

-- 7. Fine waived (flag on: straight to the queue).
set local role authenticated;
select ok((select (r->>'fineCents')::bigint=0 and r->>'feeWaived'='true' and r->>'asaas'='NA_FILA'
  from public.eva_diretoria_cancel_plan('f7020000-0000-4000-8000-000000000001','f70a0000-0000-4000-8000-000000000005','Cortesia comercial',false,
    'Dispensa comercial (20261028290000 exige o motivo)') r),
  'the Diretoria can waive the fine');
reset role;
select ok((select c.fine_cents=0 and c.fine_installment_id is null and c.fee_waived and c.provider_cancellation_pending
  from private.eva_finance_contract_cancellations c where c.contract_id='f70a0000-0000-4000-8000-000000000005'),
  'waived: no fine installment, provider cancel pending');
select throws_ok($$insert into private.eva_finance_contract_cancellations(empresa_id,contract_id,requested_by_user_id,channel,cancelled_at,
  access_until,as_of_date,billing_mode,months_used,remaining_months,fine_bps,fine_cents,fine_reason,quote_sha256,provider_cancellation_pending,fee_waived)
  values('f7020000-0000-4000-8000-000000000001','f70a0000-0000-4000-8000-000000000004','f7010000-0000-4000-8000-000000000001','PATIENT_PORTAL',
  now(),now(),current_date,'PREPAID',0,0,3000,0,'NO_FIDELITY',repeat('a',64),false,true)$$,'23514',null,'only the Diretoria waives a fine');

-- 8. Demos: end the link, then archive; a client is not archived.
insert into public.eva_client_relationships(id,empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type,status,metadata)
 values('f70f0000-0000-4000-8000-000000000001','f7020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  'f7060000-0000-4000-8000-000000000003','f7060000-0000-4000-8000-000000000006','DEPENDENT','ACTIVE','{"synthetic":true}');
set local role authenticated;
select throws_ok($$select public.eva_diretoria_archive_lead('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000006','Demo')$$,
  '22023','Este contato tem vínculo ativo. Encerre o vínculo antes de arquivar.','a lead with an active link is not archived');
select ok((select r->>'status'='ENDED' and r->>'replayed'='false'
  from public.eva_diretoria_end_link('f7020000-0000-4000-8000-000000000001','f70f0000-0000-4000-8000-000000000001','Vínculo de demonstração') r),
  'the Diretoria ends the link');
select is(public.eva_diretoria_end_link('f7020000-0000-4000-8000-000000000001','f70f0000-0000-4000-8000-000000000001','Vínculo de demonstração')->>'replayed',
  'true','ending again is a replay');
select ok((select r->>'archived'='true' and r->>'replayed'='false'
  from public.eva_diretoria_archive_lead('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000006','Demo de 22/09') r),
  'the Diretoria archives the demo');
select is(public.eva_diretoria_archive_lead('f7020000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000006','Demo de 22/09')->>'replayed',
  'true','archiving again is a replay');
select throws_ok($$select public.eva_diretoria_end_link('f7020000-0000-4000-8000-000000000001',gen_random_uuid(),'Vínculo')$$,
  '42501','Vínculo não encontrado nesta empresa.','an unknown link is refused');
reset role;
select ok((select status='ENDED' and valid_until is not null from public.eva_client_relationships where id='f70f0000-0000-4000-8000-000000000001'),
  'the link is ENDED, not deleted');
select ok((select lifecycle_status='archived' from public.crm_leads where id='f7060000-0000-4000-8000-000000000006')
  and exists(select 1 from private.eva_crm_lead_archive_items where lead_id='f7060000-0000-4000-8000-000000000006' and previous_lifecycle_status='active'),
  'archived with its previous state kept');

-- 9. MobiMedical: the archive guard accepts the Diretoria commands; merge the duplicate.
insert into public.crm_empresas(id,name,slug,active) values ('8669ed16-61bf-41e1-a95a-35d27ea2972e','MobiMedical','mobimedical-67043320000108',true)
 on conflict(id) do update set active=true;
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('8669ed16-61bf-41e1-a95a-35d27ea2972e','f7010000-0000-4000-8000-000000000001','admin',true)
 on conflict(empresa_id,user_id) do update set active=true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('f7030000-0000-4000-8000-000000000002','f7010000-0000-4000-8000-000000000001','8669ed16-61bf-41e1-a95a-35d27ea2972e','Synthetic MM agent','receptive','active');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('f7040000-0000-4000-8000-000000000002','Synthetic F7 MM','f7010000-0000-4000-8000-000000000001','8669ed16-61bf-41e1-a95a-35d27ea2972e');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('f7050000-0000-4000-8000-000000000002','f7040000-0000-4000-8000-000000000002','Synthetic','8669ed16-61bf-41e1-a95a-35d27ea2972e');
insert into public.conversations(id,agent_id,empresa_id,contact_number,contact_name)
 values ('f7100000-0000-4000-8000-000000000001','f7030000-0000-4000-8000-000000000002','8669ed16-61bf-41e1-a95a-35d27ea2972e','5511999007201','Synthetic dup');
-- 11 keeps (imported, no phone), 12 leaves (old WhatsApp lead with phone, conversation, opt-out and a task),
-- 13 has a courtesy-like client record and cannot leave, 14 a demo to archive.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number,conversation_id) values
 ('f7060000-0000-4000-8000-000000000011','8669ed16-61bf-41e1-a95a-35d27ea2972e','f7040000-0000-4000-8000-000000000002','f7050000-0000-4000-8000-000000000002','Synthetic keep',null,null),
 ('f7060000-0000-4000-8000-000000000012','8669ed16-61bf-41e1-a95a-35d27ea2972e','f7040000-0000-4000-8000-000000000002','f7050000-0000-4000-8000-000000000002','Synthetic leave','5511999007201','f7100000-0000-4000-8000-000000000001'),
 ('f7060000-0000-4000-8000-000000000013','8669ed16-61bf-41e1-a95a-35d27ea2972e','f7040000-0000-4000-8000-000000000002','f7050000-0000-4000-8000-000000000002','Synthetic other','5511999007203',null),
 ('f7060000-0000-4000-8000-000000000014','8669ed16-61bf-41e1-a95a-35d27ea2972e','f7040000-0000-4000-8000-000000000002','f7050000-0000-4000-8000-000000000002','Synthetic demo','5511999007204',null);
insert into public.crm_contact_preferences(empresa_id,lead_id,channel,preference,legal_basis,source,evidence)
 values('8669ed16-61bf-41e1-a95a-35d27ea2972e','f7060000-0000-4000-8000-000000000012','whatsapp','opted_out','other','f7-fixture','{}')
 on conflict(empresa_id,lead_id,channel) do update set preference='opted_out';
insert into public.lead_tasks(id,lead_id,title,done) values('f7110000-0000-4000-8000-000000000001','f7060000-0000-4000-8000-000000000012','Ligar',false);
insert into public.eva_data_quality_issues(empresa_id,entity_type,entity_id,issue_code,severity,evidence)
 values('8669ed16-61bf-41e1-a95a-35d27ea2972e','crm_lead','f7060000-0000-4000-8000-000000000011','lsx_phone_used_by_other_client','WARNING',
  jsonb_build_object('source','LSX_IMPORT_V1','otherLeadId','f7060000-0000-4000-8000-000000000012'));
-- The guard still blocks a plain archive.
select throws_ok($$update public.crm_leads set lifecycle_status='archived' where id='f7060000-0000-4000-8000-000000000014'$$,
  '55000','crm_lead_archive_command_required','a plain archive is still refused by the guard');

set local role authenticated;
select throws_ok($$select public.eva_diretoria_merge_leads('8669ed16-61bf-41e1-a95a-35d27ea2972e','f7060000-0000-4000-8000-000000000011',
  'f7060000-0000-4000-8000-000000000013','Duplicado')$$,'22023','Os dois contatos não têm o mesmo telefone nem aviso de duplicado.',
  'no merge without evidence');
select throws_ok($$select public.eva_diretoria_merge_leads('8669ed16-61bf-41e1-a95a-35d27ea2972e','f7060000-0000-4000-8000-000000000011',
  'f7060000-0000-4000-8000-000000000011','Duplicado')$$,'22023','Escolha dois contatos diferentes.','not with itself');
select ok((select r->>'replayed'='false' and (r#>>'{moved,identities}')::integer>=1 and r#>>'{moved,conversation}'='true'
    and (r#>>'{moved,tasks}')::integer=1 and (r#>>'{moved,issuesResolved}')::integer=1
  from public.eva_diretoria_merge_leads('8669ed16-61bf-41e1-a95a-35d27ea2972e','f7060000-0000-4000-8000-000000000011',
    'f7060000-0000-4000-8000-000000000012','Mesmo telefone da importação LSX') r),'the Diretoria merges the duplicate');
select is(public.eva_diretoria_merge_leads('8669ed16-61bf-41e1-a95a-35d27ea2972e','f7060000-0000-4000-8000-000000000011',
  'f7060000-0000-4000-8000-000000000012','Mesmo telefone da importação LSX')->>'replayed','true','merging again is a replay');
select ok((select r->>'archived'='true'
  from public.eva_diretoria_archive_lead('8669ed16-61bf-41e1-a95a-35d27ea2972e','f7060000-0000-4000-8000-000000000014','Demo de 22/09') r),
  'a MobiMedical demo is archived through the guard');
reset role;
select ok((select k.conversation_id='f7100000-0000-4000-8000-000000000001' and k.contact_number='5511999007201'
    and m.lifecycle_status='archived' and m.conversation_id is null
  from public.crm_leads k, public.crm_leads m where k.id='f7060000-0000-4000-8000-000000000011' and m.id='f7060000-0000-4000-8000-000000000012'),
  'the keeper gets the phone and the conversation; the other is archived');
select ok(not exists(select 1 from public.crm_lead_identities where lead_id='f7060000-0000-4000-8000-000000000012')
  and exists(select 1 from public.crm_lead_identities where lead_id='f7060000-0000-4000-8000-000000000011'),'the identities moved');
select is((select preference from public.crm_contact_preferences where lead_id='f7060000-0000-4000-8000-000000000011' and channel='whatsapp'),
  'opted_out','the opt-out goes with the merge');
select is((select lead_id::text from public.lead_tasks where id='f7110000-0000-4000-8000-000000000001'),
  'f7060000-0000-4000-8000-000000000011','the open task moved');
select ok((select status='CONFIRMED' and source='DIRETORIA_MERGE' from public.crm_lead_duplicate_links
  where lead_id='f7060000-0000-4000-8000-000000000012' and canonical_lead_id='f7060000-0000-4000-8000-000000000011'),'the duplicate link is confirmed');
select is((select status from public.eva_data_quality_issues where entity_id='f7060000-0000-4000-8000-000000000011'
  and issue_code='lsx_phone_used_by_other_client'),'RESOLVED','the repeated-phone warning is resolved');
select is((select count(*)::integer from public.eva_event_ledger where aggregate_id='f7060000-0000-4000-8000-000000000011'
  and event_type='lead.merged' and not payload ? 'reason'),1,'one lead.merged without free text');

-- 10. #886 is wired when the funnel exists.
select ok(to_regprocedure('public.eva_funil_acao_etapa(uuid,text,text,boolean)') is null
  or (select prosrc like '%eva_diretoria_cancel_plan(l.empresa_id,l.id,p_motivo,coalesce(p_cobrar_multa,true),p_motivo_dispensa)%'
      and prosrc not like '%funil_cancelamento_indisponivel%'
      from pg_proc where oid=to_regprocedure('public.eva_funil_acao_etapa(uuid,text,text,boolean,boolean,text)')),
  'the funnel Cancelado stage calls the Diretoria cancel');

select * from finish();
rollback;
