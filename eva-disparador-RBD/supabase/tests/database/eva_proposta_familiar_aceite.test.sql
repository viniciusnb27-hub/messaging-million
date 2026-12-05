-- Synthetic database contract only: no patient, provider, or production data.
-- 20261031241400 (F50-P + F50-J): proposta Familiar com 4 vidas aceita no portal vira contratação
-- FAMILY_PLUS_1 com o mesmo valor (R$ 108,90); acima de 5 vidas o aceite recusa com erro claro.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id,aud,role,email,phone,phone_confirmed_at,created_at,updated_at) values
 ('f5000000-0000-4000-8000-000000000001','authenticated','authenticated','fam-holder@example.invalid','5541992230001',now(),now(),now()),
 ('f5000000-0000-4000-8000-000000000002','authenticated','authenticated','fam-seller@example.invalid',null,null,now(),now()),
 ('f5000000-0000-4000-8000-000000000004','authenticated','authenticated','fam-owner@example.invalid',null,null,now(),now());
insert into public.profiles(id,name,active) values
 ('f5000000-0000-4000-8000-000000000001','Synthetic family holder',true),
 ('f5000000-0000-4000-8000-000000000002','Synthetic seller',true),
 ('f5000000-0000-4000-8000-000000000004','Synthetic owner',true)
on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('f5000000-0000-4000-8000-000000000001','client'),('f5000000-0000-4000-8000-000000000004','c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'f5000000-0000-4000-8000-000000000004','f5000000-0000-4000-8000-000000000004','Synthetic family proposal certification; transaction rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.crm_empresas(id,name,slug,active) values
 ('f5100000-0000-4000-8000-000000000001','Family proposal fixture','family-proposal-fixture',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
 values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id)
 values('f5200000-0000-4000-8000-000000000001','Family pipeline','f5000000-0000-4000-8000-000000000002','f5100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
 values('f5300000-0000-4000-8000-000000000001','f5200000-0000-4000-8000-000000000001','Patients','f5100000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('f5400000-0000-4000-8000-000000000001','f5100000-0000-4000-8000-000000000001','f5200000-0000-4000-8000-000000000001','f5300000-0000-4000-8000-000000000001','Synthetic family holder');
insert into public.eva_identity_profiles(user_id,email,display_name,cpf_digits,phone,eva_role,status) values
 ('f5000000-0000-4000-8000-000000000001','fam-holder@example.invalid','Synthetic family holder','52998224725','5541992230001','client','active');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('f5100000-0000-4000-8000-000000000001','f5400000-0000-4000-8000-000000000001','f5000000-0000-4000-8000-000000000001','ACTIVE');
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('f5100000-0000-4000-8000-000000000001', 'f5000000-0000-4000-8000-000000000002', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values('f5500000-0000-4000-8000-000000000001','f5000000-0000-4000-8000-000000000002','f5100000-0000-4000-8000-000000000001','Synthetic clinical provider','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
 values('f5100000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL',true,'ACTIVE','f5500000-0000-4000-8000-000000000001','https://clinic.invalid');
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('f5100000-0000-4000-8000-000000000001','11444777000161','Synthetic seller company',now(),'f5000000-0000-4000-8000-000000000004');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('f5100000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('f5600000-0000-4000-8000-000000000001','f5100000-0000-4000-8000-000000000001','mobimedical','Familiar + 1 pessoa','monthly',10890,true,'patient-fixture','pa_familiar_mais_1');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('f5100000-0000-4000-8000-000000000001','eva.patient_plan_family_extra',true);

select set_config('request.jwt.claim.role','service_role',true);
select extensions.is(public.eva_finance_approve_patient_plan_offer('f5100000-0000-4000-8000-000000000001','f5000000-0000-4000-8000-000000000004',
  'f5600000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'FAMILY_PLUS_1','synthetic laboratory','family-plus-1',
  now()-interval '1 day',now()+interval '1 year','family-approval-1','Synthetic family approval; no provider effects')->>'totalLives','4',
  'oferta Familiar + 1 pessoa aprovada (4 vidas)');
select set_config('request.jwt.claim.role','',true);

-- Sessão nativa do portal (mesma fixture de eva_sales_proposal_contract_conversion).
insert into auth.sessions(id,user_id,aal,created_at,updated_at)
 values ('f5700000-0000-4000-8000-000000000001','f5000000-0000-4000-8000-000000000001','aal1',now(),now());
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 values ('f5000000-0000-4000-8000-000000000001','f5100000-0000-4000-8000-000000000001');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash)
 values (repeat('6',64),'f5000000-0000-4000-8000-000000000001','f5700000-0000-4000-8000-000000000001',
  encode(extensions.digest(repeat('5',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('2',64));
insert into private.eva_patient_terms_acceptances(user_id,version_id,content_sha256)
 select 'f5000000-0000-4000-8000-000000000001',version_id,content_sha256 from private.eva_patient_terms_versions
  where version_id=(private.eva_patient_terms_current()).version_id;

-- Propostas Familiar gravadas pela vendedora com o valor da F50-J: 4 vidas (R$ 108,90) e 6 vidas.
insert into private.eva_sales_proposals(id,empresa_id,lead_id,seller_user_id,customer_kind,plan_code,lives,unit_amount_cents,
  monthly_amount_cents,price_tier,billing_mode,holder_cpf_digits,status,valid_until,sent_at)
 values('f5800000-0000-4000-8000-000000000004','f5100000-0000-4000-8000-000000000001','f5400000-0000-4000-8000-000000000001',
  'f5000000-0000-4000-8000-000000000002','PERSON','FAMILY',4,8990,10890,'{"source":"fixture"}','PREPAID','52998224725',
  'SENT',current_date+7,now());

select set_config('test.terms',(private.eva_patient_terms_current()).version_id,true);
select set_config('request.jwt.claims','{"role":"authenticated","sub":"f5000000-0000-4000-8000-000000000001","session_id":"f5700000-0000-4000-8000-000000000001"}',true);
select set_config('request.jwt.claim.sub','f5000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('5',64))::text,true);
set local role authenticated;
select set_config('test.accepted',public.eva_patient_sales_proposal_accept('f5800000-0000-4000-8000-000000000004',current_setting('test.terms'))::text,true);
reset role;
select extensions.is(current_setting('test.accepted')::jsonb->>'next','PAY','4 vidas: segue para o pagamento de sempre');
select extensions.ok((select gross_amount_cents=10890 and commercial_snapshot#>>'{patientPlan,planCode}'='FAMILY_PLUS_1'
  and (commercial_snapshot#>>'{patientPlan,totalLives}')::integer=4
  from public.eva_finance_contracts where id=(current_setting('test.accepted')::jsonb->>'contractId')::uuid),
  'Familiar com 4 vidas vira contratação FAMILY_PLUS_1 com o mesmo valor (R$ 108,90)');
select extensions.is((select status from private.eva_sales_proposals where id='f5800000-0000-4000-8000-000000000004'),'ACCEPTED','proposta aceita');

-- Acima de 5 vidas: o catálogo não tem plano.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('f5400000-0000-4000-8000-000000000006','f5100000-0000-4000-8000-000000000001','f5200000-0000-4000-8000-000000000001','f5300000-0000-4000-8000-000000000001','Synthetic big family');
insert into private.eva_sales_proposals(id,empresa_id,lead_id,seller_user_id,customer_kind,plan_code,lives,unit_amount_cents,
  monthly_amount_cents,price_tier,billing_mode,holder_cpf_digits,status,valid_until,sent_at)
 values('f5800000-0000-4000-8000-000000000006','f5100000-0000-4000-8000-000000000001','f5400000-0000-4000-8000-000000000006',
  'f5000000-0000-4000-8000-000000000002','PERSON','FAMILY',6,8990,14690,'{"source":"fixture"}','PREPAID','52998224725',
  'SENT',current_date+7,now());
-- O aceite confere o lead antes do plano; o titular passa a ser dono deste lead só para o teste.
update public.eva_client_auth_links set client_id='f5400000-0000-4000-8000-000000000006'
 where user_id='f5000000-0000-4000-8000-000000000001';
set local role authenticated;
select extensions.throws_ok($q$select public.eva_patient_sales_proposal_accept('f5800000-0000-4000-8000-000000000006',current_setting('test.terms'))$q$,
  '22023','sales_proposal_family_lives_unavailable','Familiar acima de 5 vidas é recusado com erro claro');
reset role;

select extensions.is(pg_catalog.to_regprocedure('private.eva_proposal_accept_patch_20261031(regprocedure,text,text)'),null::regprocedure,
  'função auxiliar do patch removida');
select extensions.ok((select prosecdef and proconfig=array['search_path=""'] from pg_proc
  where oid='public.eva_patient_sales_proposal_accept(uuid,text)'::regprocedure),'o aceite continua DEFINER com search_path vazio');
select * from extensions.finish();
rollback;
