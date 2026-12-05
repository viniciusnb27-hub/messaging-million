-- GestorFlow -> EVA no mesmo banco: portado do PR 575 (cruzeiro/eva-ponte).
-- Synthetic database contract only: no patient, provider, or production data.
-- Super Gestor telemedicine lives (20261020120100): the owner links a partner
-- to one accepted post-paid contract; the signed Edge Function activates and
-- inactivates lives (with or without CPF) on the existing post-paid roster.
-- The tenant fixture is the one of eva_finance_postpaid_lives_clinical_access.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Grants, RLS and definer settings.
select ok(not has_table_privilege('service_role','private.sg_lives','select')
  and not has_table_privilege('service_role','private.sg_lives_links','insert')
  and not has_table_privilege('authenticated','private.sg_lives_events','select'),
  'the bridge tables have no direct API access');
select ok((select bool_and(relrowsecurity) from pg_class where oid in ('private.sg_lives'::regclass,'private.sg_lives_links'::regclass,
  'private.sg_lives_link_events'::regclass,'private.sg_lives_nonces'::regclass,'private.sg_lives_events'::regclass)),'RLS is on');
select ok(has_function_privilege('service_role','public.sg_apply_telemedicine_lives(text,uuid,text,jsonb)','execute')
  and has_function_privilege('service_role','public.sg_telemedicine_lives_status(text,uuid)','execute')
  and has_function_privilege('service_role','public.sg_consume_lives_nonce(uuid,timestamptz)','execute')
  and not has_function_privilege('anon','public.sg_apply_telemedicine_lives(text,uuid,text,jsonb)','execute')
  and not has_function_privilege('authenticated','public.sg_apply_telemedicine_lives(text,uuid,text,jsonb)','execute')
  and not has_function_privilege('authenticated','public.sg_telemedicine_lives_status(text,uuid)','execute')
  and not has_function_privilege('anon','public.admin_set_sg_lives_link(text,uuid,uuid,boolean,text)','execute')
  and not has_function_privilege('service_role','private.sg_lives_apply_one(private.sg_lives_links,jsonb)','execute'),
  'only the service role reaches the lives RPCs; the owner link is for signed-in users');
select ok((select bool_and(prosecdef and proconfig=array['search_path=""']) from pg_proc where oid in (
  'public.sg_apply_telemedicine_lives(text,uuid,text,jsonb)'::regprocedure,'public.sg_telemedicine_lives_status(text,uuid)'::regprocedure,
  'public.sg_consume_lives_nonce(uuid,timestamptz)'::regprocedure,'public.admin_set_sg_lives_link(text,uuid,uuid,boolean,text)'::regprocedure,
  'private.sg_lives_apply_one(private.sg_lives_links,jsonb)'::regprocedure)),'RPCs are definers with an empty search_path');

-- Synthetic tenant: responsible (BFF proof), two employees, a C-Level owner.
insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('e1710000-0000-4000-8000-000000000001','authenticated','authenticated','5511999001701',now(),now(),now()),
 ('e1710000-0000-4000-8000-000000000002','authenticated','authenticated','5511999001702',now(),now(),now()),
 ('e1710000-0000-4000-8000-000000000003','authenticated','authenticated','5511999001703',now(),now(),now()),
 ('e1710000-0000-4000-8000-000000000004','authenticated','authenticated',null,null,now(),now());
insert into public.profiles(id,name,active) values
 ('e1710000-0000-4000-8000-000000000001','Synthetic responsible',true),
 ('e1710000-0000-4000-8000-000000000002','Synthetic employee',true),
 ('e1710000-0000-4000-8000-000000000003','Synthetic second employee',true),
 ('e1710000-0000-4000-8000-000000000004','Synthetic owner',true)
 on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('e1710000-0000-4000-8000-000000000001','client'),('e1710000-0000-4000-8000-000000000002','client'),
 ('e1710000-0000-4000-8000-000000000003','client'),('e1710000-0000-4000-8000-000000000004','c_level') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'e1710000-0000-4000-8000-000000000004','e1710000-0000-4000-8000-000000000004','Synthetic post-paid lives certification; transaction rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('e1710000-0000-4000-8000-000000000001','Synthetic responsible',null,'5511999001701','52998224725','client','active','supabase'),
 ('e1710000-0000-4000-8000-000000000002','Synthetic employee',null,'5511999001702','11144477735','client','active','supabase'),
 ('e1710000-0000-4000-8000-000000000003','Synthetic second employee',null,'5511999001703','10000000019','client','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('e1720000-0000-4000-8000-000000000001','Postpaid Lives Test','postpaid-lives-test',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('e1720000-0000-4000-8000-000000000001', 'e1710000-0000-4000-8000-000000000004', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('e1730000-0000-4000-8000-000000000001','e1710000-0000-4000-8000-000000000004','e1720000-0000-4000-8000-000000000001','Synthetic clinic agent','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('e1720000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','e1730000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('e1740000-0000-4000-8000-000000000001','Synthetic Postpaid','e1710000-0000-4000-8000-000000000004','e1720000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('e1750000-0000-4000-8000-000000000001','e1740000-0000-4000-8000-000000000001','Synthetic','e1720000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('e1760000-0000-4000-8000-000000000001','e1720000-0000-4000-8000-000000000001','e1740000-0000-4000-8000-000000000001','e1750000-0000-4000-8000-000000000001','Synthetic responsible','5511999001701'),
 ('e1760000-0000-4000-8000-000000000002','e1720000-0000-4000-8000-000000000001','e1740000-0000-4000-8000-000000000001','e1750000-0000-4000-8000-000000000001','Synthetic employee','5511999001702'),
 ('e1760000-0000-4000-8000-000000000003','e1720000-0000-4000-8000-000000000001','e1740000-0000-4000-8000-000000000001','e1750000-0000-4000-8000-000000000001','Synthetic second employee','5511999001703');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('e1720000-0000-4000-8000-000000000001','e1760000-0000-4000-8000-000000000001','e1710000-0000-4000-8000-000000000001','ACTIVE'),
 ('e1720000-0000-4000-8000-000000000001','e1760000-0000-4000-8000-000000000002','e1710000-0000-4000-8000-000000000002','ACTIVE'),
 ('e1720000-0000-4000-8000-000000000001','e1760000-0000-4000-8000-000000000003','e1710000-0000-4000-8000-000000000003','ACTIVE');
insert into auth.sessions(id,user_id,aal,created_at,updated_at)
 values ('e1770000-0000-4000-8000-000000000001','e1710000-0000-4000-8000-000000000001','aal1',now(),now());
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 values ('e1710000-0000-4000-8000-000000000001','e1720000-0000-4000-8000-000000000001');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash)
 values (repeat('7',64),'e1710000-0000-4000-8000-000000000001','e1770000-0000-4000-8000-000000000001',
  encode(extensions.digest(repeat('1',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('2',64));
insert into private.eva_patient_terms_acceptances(user_id,version_id,content_sha256)
 select u.id,v.version_id,v.content_sha256 from auth.users u cross join private.eva_patient_terms_versions v
 where v.version_id='portal-paciente-termos-v3' and u.id::text like 'e1710000-%' on conflict do nothing;

-- Catalog: the tenant binds LSX Individual 203 through the owner's approval.
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('e1720000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'e1710000-0000-4000-8000-000000000004');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('e1720000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('e1780000-0000-4000-8000-000000000001','e1720000-0000-4000-8000-000000000001','mobimedical','Individual','monthly',3990,true,'postpaid-fixture','pa_individual');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id,legacy_source,legacy_id) values
 ('e1790000-0000-4000-8000-000000000001','e1720000-0000-4000-8000-000000000001','company','Synthetic Company Ltda','11222333000181','e1760000-0000-4000-8000-000000000001','postpaid-fixture','company');
select set_config('request.jwt.claim.role','service_role',true);
select is(public.eva_finance_approve_patient_plan_offer('e1720000-0000-4000-8000-000000000001','e1710000-0000-4000-8000-000000000004',
  'e1780000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'INDIVIDUAL','synthetic laboratory','postpaid-individual',
  now()-interval '1 day',now()+interval '1 year','postpaid-approval-1','Synthetic approval; no provider effects')->>'totalLives','1','Individual offer approved');
select ok(private.eva_finance_postpaid_provider_plan_bound('e1720000-0000-4000-8000-000000000001',current_setting('test.product')::uuid),
  'the tenant catalog binds LSX 203');
select set_config('request.jwt.claim.role','',true);

-- Faturado autorizado por um C-Level para este CNPJ (20261031230000).
set local session_replication_role = replica;
insert into private.eva_postpaid_billing_authorizations(empresa_id,company_cnpj_digits,company_legal_name,status,contract_reference,
  max_lives,due_business_day,valid_from,valid_until,requested_by,request_reason,decided_by,decided_at,decision_reason)
 values('e1720000-0000-4000-8000-000000000001','11222333000181','Synthetic Company Ltda','APPROVED','CT-fixture',10,5,current_date-1,current_date+365,
  gen_random_uuid(),'Synthetic request',gen_random_uuid(),now(),'Synthetic C-Level approval');
set local session_replication_role = origin;
-- Two post-paid company contracts (5 lives each), not yet accepted.
select set_config('test.snapshot',jsonb_build_object('lives',5,'offer',jsonb_build_object('sale_product_id',current_setting('test.product'),
  'source','eva_sales_proposal'))::text,true);
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,billing_interval,billing_mode,commercial_snapshot,legacy_source,legacy_id) values
 ('e17a0000-0000-4000-8000-000000000001','e1720000-0000-4000-8000-000000000001','e1790000-0000-4000-8000-000000000001',
  'e1760000-0000-4000-8000-000000000001','postpaid-fixture-1','draft',12450,'monthly','POSTPAID',current_setting('test.snapshot')::jsonb,'postpaid-fixture',gen_random_uuid()::text),
 ('e17a0000-0000-4000-8000-000000000002','e1720000-0000-4000-8000-000000000001','e1790000-0000-4000-8000-000000000001',
  'e1760000-0000-4000-8000-000000000001','postpaid-fixture-2','draft',12450,'monthly','POSTPAID',current_setting('test.snapshot')::jsonb,'postpaid-fixture',gen_random_uuid()::text);
create function pg_temp.state(p_client uuid) returns jsonb language sql as $$
 select private.eva_patient_plan_financial_state('e1720000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,p_client); $$;
create function pg_temp.pa(p_client uuid) returns integer language sql as $$
 select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('e1720000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,p_client); $$;
create function pg_temp.as_responsible() returns void language sql as $$
 select set_config('request.jwt.claims','{"role":"authenticated","sub":"e1710000-0000-4000-8000-000000000001","session_id":"e1770000-0000-4000-8000-000000000001"}',true);
 select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('1',64))::text,true); $$;
create function pg_temp.as_patient(p_user uuid) returns void language sql as $$
 select set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',p_user)::text,true);
 select set_config('request.headers','{}',true); $$;

create function pg_temp.as_owner() returns void language sql as $$
 select set_config('request.jwt.claims','{"role":"authenticated","sub":"e1710000-0000-4000-8000-000000000004"}',true);
 select set_config('request.headers','{}',true); $$;
create function pg_temp.apply(p_ops jsonb) returns jsonb language sql as $$
 select public.sg_apply_telemedicine_lives('luto-cruzeiro','e17f0000-0000-4000-8000-000000000001','sg-test-request-1',p_ops); $$;
create function pg_temp.result(p_out jsonb,p_i integer) returns text language sql as $$
 select coalesce(p_out#>>array['results',p_i::text,'code'],p_out#>>array['results',p_i::text,'result']); $$;
create function pg_temp.status() returns jsonb language sql as $$
 select public.sg_telemedicine_lives_status('luto-cruzeiro','e17f0000-0000-4000-8000-000000000001'); $$;

-- 1. The partner is unknown until the owner links it to an accepted contract.
select is(pg_temp.apply('[{"external_life_id":"t1","action":"ACTIVATE","role":"HOLDER","cpf":"111.444.777-35"}]'),null,
  'an unlinked partner gets nothing');
select pg_temp.as_patient('e1710000-0000-4000-8000-000000000002');
set local role authenticated;
select throws_ok($$select public.admin_set_sg_lives_link('luto-cruzeiro','e17f0000-0000-4000-8000-000000000001',
  'e17a0000-0000-4000-8000-000000000001',true,'Not the owner')$$,'42501','sg_lives_admin_required','only the C-Level owner links a partner');
reset role;
select pg_temp.as_owner();
set local role authenticated;
select ok(public.admin_set_sg_lives_link('luto-cruzeiro','e17f0000-0000-4000-8000-000000000001',
  'e17a0000-0000-4000-8000-000000000001',true,'Synthetic partner link') is not null,'the owner links the partner');
reset role;
select is(pg_temp.apply('[{"external_life_id":"t1","action":"ACTIVATE","role":"HOLDER","cpf":"111.444.777-35"}]')->>'code',
  'lives_closed','lives wait for the billing acceptance');
select pg_temp.as_responsible();
set local role authenticated;
select is(public.eva_patient_postpaid_billing_accept('e17a0000-0000-4000-8000-000000000001','portal-paciente-termos-v3')->>'contractActivated',
  'true','the company accepts the monthly billing');
reset role;

-- 2. Holder with CPF, dependent with CPF, child without CPF, in one batch.
select set_config('test.out',pg_temp.apply('[
  {"external_life_id":"t1","action":"ACTIVATE","role":"HOLDER","cpf":"111.444.777-35"},
  {"external_life_id":"d1","action":"ACTIVATE","role":"DEPENDENT","holder_external_life_id":"t1","cpf":"10000791989"},
  {"external_life_id":"c1","action":"ACTIVATE","role":"DEPENDENT","holder_external_life_id":"t1"},
  {"external_life_id":"x1","action":"ACTIVATE","role":"HOLDER"},
  {"external_life_id":"x2","action":"ACTIVATE","role":"HOLDER","cpf":"111.444.777-36"},
  {"external_life_id":"x3","action":"ACTIVATE","role":"DEPENDENT","holder_external_life_id":"nobody"}
]')::text,true);
select is(pg_temp.result(current_setting('test.out')::jsonb,0),'ACTIVATED','the holder is activated');
select is(pg_temp.result(current_setting('test.out')::jsonb,1),'ACTIVATED','the dependent with CPF is activated');
select is(pg_temp.result(current_setting('test.out')::jsonb,2),'ACTIVATED_NO_CPF','the child without CPF is registered');
select is(pg_temp.result(current_setting('test.out')::jsonb,3),'cpf_required_for_holder','a holder needs a CPF');
select is(pg_temp.result(current_setting('test.out')::jsonb,4),'cpf_invalid','an invalid CPF is refused');
select is(pg_temp.result(current_setting('test.out')::jsonb,5),'holder_not_active','a dependent needs an active holder');
select is((current_setting('test.out')::jsonb#>>'{summary,livesUsed}')::integer,3,'three of five lives are used');
select is((select count(*)::integer from private.eva_finance_postpaid_lives where contract_id='e17a0000-0000-4000-8000-000000000001' and removed_at is null),
  2,'only the lives with CPF are on the roster');
select ok((select bool_and(added_by_user_id='e1710000-0000-4000-8000-000000000004') from private.eva_finance_postpaid_lives
  where contract_id='e17a0000-0000-4000-8000-000000000001'),'the approving owner answers for partner roster rows');
select is((select count(*)::integer from private.sg_lives_events),6,'each operation is logged');
select is(pg_temp.result(pg_temp.apply('[{"external_life_id":"t1","action":"ACTIVATE","role":"HOLDER","cpf":"11144477735"}]'),0),
  'UNCHANGED','activating the same life again replays');
select is(pg_temp.result(pg_temp.apply('[{"external_life_id":"t2","action":"ACTIVATE","role":"HOLDER","cpf":"11144477735"}]'),0),
  'cpf_in_use','another partner life cannot take an active CPF');
select is(pg_temp.result(pg_temp.apply('[{"external_life_id":"t1","action":"ACTIVATE","role":"HOLDER","cpf":"10001583816"}]'),0),
  'life_cpf_conflict','an active life does not silently change CPF');

-- 3. The roster life links on portal sign-in and gets PA access.
select pg_temp.as_patient('e1710000-0000-4000-8000-000000000002');
set local role authenticated;
select is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,true,'the life claims its roster row on sign-in');
reset role;
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'financialStatus','PAGANTE','the linked life is PAGANTE');
select is(pg_temp.pa('e1760000-0000-4000-8000-000000000002'),1,'and has PA evidence');
select is((select l->>'clinicalAccess' from jsonb_array_elements(pg_temp.status()->'lives') l where l->>'externalLifeId'='t1'),
  'LINKED','the status shows the life as linked');
select is((select l->>'clinicalAccess' from jsonb_array_elements(pg_temp.status()->'lives') l where l->>'externalLifeId'='c1'),
  'NO_CPF','the child has no own access without CPF');
select ok(pg_temp.status()::text !~ '11144477735','the status never returns a full CPF');

-- 4. The child gets a CPF later; capacity is respected.
select is(pg_temp.result(pg_temp.apply('[{"external_life_id":"c1","action":"ACTIVATE","role":"DEPENDENT","holder_external_life_id":"t1","cpf":"10002375753"}]'),0),
  'CPF_ADDED','sending the CPF later moves the child to the roster');
select is((pg_temp.status()->>'livesUsed')::integer,3,'the life is not counted twice');
select set_config('test.out',pg_temp.apply('[
  {"external_life_id":"c2","action":"ACTIVATE","role":"DEPENDENT","holder_external_life_id":"t1"},
  {"external_life_id":"c3","action":"ACTIVATE","role":"DEPENDENT","holder_external_life_id":"t1"},
  {"external_life_id":"c4","action":"ACTIVATE","role":"DEPENDENT","holder_external_life_id":"t1"}
]')::text,true);
select is(pg_temp.result(current_setting('test.out')::jsonb,2),'lives_full','no more lives than the contract');
select is(pg_temp.result(current_setting('test.out')::jsonb,1),'ACTIVATED_NO_CPF','earlier lives of the batch stay');

-- 5. Inactivation: dependents first, then the holder; roster removal like the portal.
select is(pg_temp.result(pg_temp.apply('[{"external_life_id":"t1","action":"INACTIVATE"}]'),0),
  'holder_has_active_dependents','a holder with active dependents is not inactivated');
select set_config('test.out',pg_temp.apply('[
  {"external_life_id":"d1","action":"INACTIVATE"},{"external_life_id":"c1","action":"INACTIVATE"},
  {"external_life_id":"c2","action":"INACTIVATE"},{"external_life_id":"c3","action":"INACTIVATE"},
  {"external_life_id":"t1","action":"INACTIVATE"},{"external_life_id":"t1","action":"INACTIVATE"},
  {"external_life_id":"zz","action":"INACTIVATE"}
]')::text,true);
select is(pg_temp.result(current_setting('test.out')::jsonb,4),'INACTIVATED','the holder is inactivated after its dependents');
select is(pg_temp.result(current_setting('test.out')::jsonb,5),'UNCHANGED','inactivating again replays');
select is(pg_temp.result(current_setting('test.out')::jsonb,6),'life_not_found','an unknown life is reported');
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'financialStatus','CANCELADO','the removed life is CANCELADO');
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'postpaidReason','LIFE_REMOVED','because the life was removed');
select is(pg_temp.pa('e1760000-0000-4000-8000-000000000002'),0,'its PA evidence ends');
select is((select count(*)::integer from private.eva_finance_postpaid_lives where contract_id='e17a0000-0000-4000-8000-000000000001'),
  3,'roster rows are kept as history, never deleted');
select is((pg_temp.status()->>'livesUsed')::integer,0,'all places are free again');
select is(pg_temp.result(pg_temp.apply('[{"external_life_id":"t1","action":"ACTIVATE","role":"HOLDER","cpf":"11144477735"}]'),0),
  'ACTIVATED','a life can be activated again');

-- 6. Disabling the link stops the partner; the log is append-only.
select pg_temp.as_owner();
set local role authenticated;
select throws_ok($$select public.admin_set_sg_lives_link('luto-cruzeiro','e17f0000-0000-4000-8000-000000000001',
  'e17a0000-0000-4000-8000-000000000002',true,'Move to another contract')$$,'55000','sg_lives_link_has_active_lives',
  'active lives are not moved to another contract silently');
select ok(public.admin_set_sg_lives_link('luto-cruzeiro','e17f0000-0000-4000-8000-000000000001',
  'e17a0000-0000-4000-8000-000000000001',false,'Synthetic pause') is not null,'the owner disables the link');
reset role;
select is(pg_temp.apply('[{"external_life_id":"t9","action":"ACTIVATE","role":"HOLDER","cpf":"10003167690"}]'),null,'a disabled link gets nothing');
select is(pg_temp.status(),null,'nor a status');
select throws_ok($$delete from private.sg_lives_events$$,'42501','sg_lives_record_immutable','the operation log is append-only');
select throws_ok($$select public.sg_apply_telemedicine_lives('luto-cruzeiro','e17f0000-0000-4000-8000-000000000001',null,'[]'::jsonb)$$,
  '22023','sg_lives_payload_invalid','an empty batch is refused');

-- 7. Replay guard.
select is(public.sg_consume_lives_nonce('e17f0000-0000-4000-8000-0000000000aa',now()),true,'a new nonce is accepted');
select is(public.sg_consume_lives_nonce('e17f0000-0000-4000-8000-0000000000aa',now()),false,'a replayed nonce is refused');

select * from finish();
rollback;
