-- Synthetic database contract only: no patient, provider, or production data.
-- 20261031260000 (F52-E): catálogo de Empresa do portal (COMPANY_2..4) no preço novo, atrás da flag
-- eva.proposta_empresa_preco_faixa. Desligada: catálogo, aprovação e PIX como hoje (39,90 por vida).
-- Ligada: aceite de Empresa com 2 e 4 vidas fecha por PIX a 59,90 e 108,90; com 6 vidas, por fatura
-- mensal a 147,80. Quem já é cliente não muda de preço.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('f52e0000-0000-4000-8000-000000000002','authenticated','authenticated','f52e-seller@example.invalid',now(),now()),
 ('f52e0000-0000-4000-8000-000000000004','authenticated','authenticated','f52e-owner@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('f52e0000-0000-4000-8000-000000000002','Synthetic seller',true),
 ('f52e0000-0000-4000-8000-000000000004','Synthetic owner',true)
on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values ('f52e0000-0000-4000-8000-000000000004','c_level') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'f52e0000-0000-4000-8000-000000000004','f52e0000-0000-4000-8000-000000000004','Synthetic company catalog certification; transaction rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.crm_empresas(id,name,slug,active) values
 ('f52e1000-0000-4000-8000-000000000001','Company catalog fixture','company-catalog-fixture-f52e',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
 values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
select set_config('test.empresa','f52e1000-0000-4000-8000-000000000001',true);
insert into public.pipelines(id,name,owner_id,empresa_id)
 values('f52e2000-0000-4000-8000-000000000001','Company pipeline','f52e0000-0000-4000-8000-000000000002','f52e1000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
 values('f52e3000-0000-4000-8000-000000000001','f52e2000-0000-4000-8000-000000000001','Patients','f52e1000-0000-4000-8000-000000000001');
insert into public.crm_empresa_members(empresa_id,user_id,role) values
 ('f52e1000-0000-4000-8000-000000000001','f52e0000-0000-4000-8000-000000000002','operator')
on conflict(empresa_id,user_id) do update set active=true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values('f52e5000-0000-4000-8000-000000000001','f52e0000-0000-4000-8000-000000000002','f52e1000-0000-4000-8000-000000000001','Synthetic clinical provider','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
 values('f52e1000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL',true,'ACTIVE','f52e5000-0000-4000-8000-000000000001','https://clinic.invalid');
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('f52e1000-0000-4000-8000-000000000001','33000167000101','Synthetic seller company',now(),'f52e0000-0000-4000-8000-000000000004');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('f52e1000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
-- Oferta de hoje (39,90 por vida) e as do preço novo, criadas pelo C-level no controle de planos.
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('f52e6000-0000-4000-8000-000000000002','f52e1000-0000-4000-8000-000000000001','mobimedical','Empresa 2 vidas','monthly',7980,true,'patient-fixture','pa_empresa_2'),
 ('f52e6000-0000-4000-8000-000000000012','f52e1000-0000-4000-8000-000000000001','mobimedical','Empresa 2 vidas (tabela nova)','monthly',5990,true,'eva_mobimedical_plan_control','f52e-empresa-2'),
 ('f52e6000-0000-4000-8000-000000000014','f52e1000-0000-4000-8000-000000000001','mobimedical','Empresa 4 vidas (tabela nova)','monthly',10890,true,'eva_mobimedical_plan_control','f52e-empresa-4');
-- Fatura mensal autorizada pelo C-level para o CNPJ da Empresa de 6 vidas (20261031230000).
set local session_replication_role = replica;
insert into private.eva_postpaid_billing_authorizations(empresa_id,company_cnpj_digits,company_legal_name,status,contract_reference,
  max_lives,due_business_day,valid_from,valid_until,requested_by,request_reason,decided_by,decided_at,decision_reason)
 values('f52e1000-0000-4000-8000-000000000001','06990590000123','Synthetic Six Ltda','APPROVED','CT-f52e',10,5,current_date-1,current_date+365,
  gen_random_uuid(),'Synthetic request',gen_random_uuid(),now(),'Synthetic C-Level approval');
set local session_replication_role = origin;

-- Um paciente do portal por aceite (sessão nativa, termos aceitos, lead próprio).
create function pg_temp.patient(p_n integer,p_cpf text) returns void language plpgsql as $$
declare u uuid:=('f52e7000-0000-4000-8000-00000000000'||p_n)::uuid; l uuid:=('f52e8000-0000-4000-8000-00000000000'||p_n)::uuid;
 s uuid:=('f52e9000-0000-4000-8000-00000000000'||p_n)::uuid;
begin
 insert into auth.users(id,aud,role,email,phone,phone_confirmed_at,created_at,updated_at)
  values(u,'authenticated','authenticated','f52e-p'||p_n||'@example.invalid','554199223000'||p_n,now(),now(),now());
 insert into public.profiles(id,name,active) values(u,'Synthetic company buyer '||p_n,true) on conflict(id) do update set active=true;
 insert into public.user_roles(user_id,role) values(u,'client') on conflict do nothing;
 insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name)
  values(l,'f52e1000-0000-4000-8000-000000000001','f52e2000-0000-4000-8000-000000000001','f52e3000-0000-4000-8000-000000000001','Synthetic company buyer '||p_n);
 insert into public.eva_identity_profiles(user_id,email,display_name,cpf_digits,phone,eva_role,status)
  values(u,'f52e-p'||p_n||'@example.invalid','Synthetic company buyer '||p_n,p_cpf,'554199223000'||p_n,'client','active');
 insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
  values('f52e1000-0000-4000-8000-000000000001',l,u,'ACTIVE');
 insert into auth.sessions(id,user_id,aal,created_at,updated_at) values(s,u,'aal1',now(),now());
 insert into private.eva_patient_auth_accounts(user_id,empresa_id) values(u,'f52e1000-0000-4000-8000-000000000001');
 insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash)
  values(repeat(chr(96+p_n),64),u,s,encode(extensions.digest(repeat(p_n::text,64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('2',64));
 insert into private.eva_patient_terms_acceptances(user_id,version_id,content_sha256)
  select u,version_id,content_sha256 from private.eva_patient_terms_versions where version_id=(private.eva_patient_terms_current()).version_id;
end $$;
create function pg_temp.proposal(p_n integer,p_cpf text,p_lives integer,p_monthly bigint,p_mode text,p_cnpj text) returns uuid language sql as $$
 insert into private.eva_sales_proposals(id,empresa_id,lead_id,seller_user_id,customer_kind,plan_code,lives,unit_amount_cents,
  monthly_amount_cents,price_tier,billing_mode,holder_cpf_digits,company_cnpj_digits,company_legal_name,status,valid_until,sent_at)
 values(('f52ea000-0000-4000-8000-00000000000'||p_n)::uuid,'f52e1000-0000-4000-8000-000000000001',
  ('f52e8000-0000-4000-8000-00000000000'||p_n)::uuid,'f52e0000-0000-4000-8000-000000000002','COMPANY','COMPANY_LIVES',p_lives,3990,
  p_monthly,'{"source":"fixture"}',p_mode,p_cpf,p_cnpj,'Synthetic Company '||p_n,'SENT',current_date+7,now())
 returning id; $$;
create function pg_temp.as_patient(p_n integer) returns void language sql as $$
 select set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub','f52e7000-0000-4000-8000-00000000000'||p_n,
   'session_id','f52e9000-0000-4000-8000-00000000000'||p_n)::text,true);
 select set_config('request.jwt.claim.sub','f52e7000-0000-4000-8000-00000000000'||p_n,true);
 select set_config('request.jwt.claim.role','authenticated',true);
 select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat(p_n::text,64))::text,true); $$;
create function pg_temp.as_service() returns void language sql as $$
 select set_config('request.jwt.claims','',true);
 select set_config('request.jwt.claim.sub','',true);
 select set_config('request.jwt.claim.role','service_role',true); $$;
create function pg_temp.approve(p_offer uuid,p_plan text,p_version text) returns jsonb language sql as $$
 select public.eva_finance_approve_patient_plan_offer('f52e1000-0000-4000-8000-000000000001','f52e0000-0000-4000-8000-000000000004',
  p_offer,current_setting('test.product')::uuid,p_plan,'synthetic laboratory',p_version,now()-interval '1 day',now()+interval '1 year',
  'f52e-approval-'||p_version,'Synthetic company approval; no provider effects'); $$;
select set_config('test.terms',(private.eva_patient_terms_current()).version_id,true);

-- ── Flag DESLIGADA (padrão): tudo como hoje ─────────────────────────────────────────────────
select extensions.is(
  (select array_agg(private.eva_patient_plan_company_catalog_amount(current_setting('test.empresa')::uuid,'COMPANY_'||n) order by n)
     from generate_series(1,4) n),
  array[3990,7980,11970,15960]::bigint[], 'flag desligada: catálogo de Empresa a R$ 39,90 por vida');
select pg_temp.as_service();
select extensions.throws_ok($q$select pg_temp.approve('f52e6000-0000-4000-8000-000000000012','COMPANY_2','f52e-c2-new-off')$q$,
  '22023','patient_plan_offer_terms_invalid','flag desligada: o C-level não aprova Empresa 2 vidas a R$ 59,90');
select extensions.is(pg_temp.approve('f52e6000-0000-4000-8000-000000000002','COMPANY_2','f52e-c2-old')->>'totalLives','2',
  'flag desligada: Empresa 2 vidas a R$ 79,80 aprovada como hoje');
select extensions.is(private.eva_patient_plan_current_offer_id(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'COMPANY_2'),
  'f52e6000-0000-4000-8000-000000000002'::uuid,'flag desligada: o portal vende a oferta de R$ 79,80');

-- Cliente que fecha hoje: Empresa 2 vidas no PIX a R$ 79,80.
select pg_temp.patient(1,'52998224725');
select pg_temp.proposal(1,'52998224725',2,7980,'PREPAID','11444777000161');
select pg_temp.as_patient(1);
set local role authenticated;
select set_config('test.accept1',public.eva_patient_sales_proposal_accept('f52ea000-0000-4000-8000-000000000001',current_setting('test.terms'))::text,true);
reset role;
select extensions.is(current_setting('test.accept1')::jsonb->>'next','PAY','flag desligada: Empresa 2 vidas segue para o PIX');
select extensions.ok((select gross_amount_cents=7980 and commercial_snapshot#>>'{patientPlan,planCode}'='COMPANY_2'
  from public.eva_finance_contracts where id=(current_setting('test.accept1')::jsonb->>'contractId')::uuid),
  'flag desligada: PIX de Empresa 2 vidas a R$ 79,80, como hoje');
-- A assinatura mensal desse cliente (Asaas) já criada a R$ 79,80.
set local session_replication_role = replica;
insert into private.eva_patient_plan_subscriptions(contract_id,intent_id,empresa_id,product_id,actor_user_id,external_reference,
  amount_cents,first_due_date,account_ref,provider_subscription_id,provider_customer_id,status)
 values((current_setting('test.accept1')::jsonb->>'contractId')::uuid,gen_random_uuid(),current_setting('test.empresa')::uuid,
  current_setting('test.product')::uuid,'f52e7000-0000-4000-8000-000000000001','f52e-sub-1',7980,current_date,'acct','sub_f52e','cus_f52e','CREATED');
set local session_replication_role = origin;

-- ── Flag LIGADA para a empresa de teste ─────────────────────────────────────────────────────
insert into private.eva_feature_flag_overrides(flag_key,empresa_id,enabled)
 values('eva.proposta_empresa_preco_faixa','f52e1000-0000-4000-8000-000000000001',true);
select extensions.is(
  (select array_agg(private.eva_patient_plan_company_catalog_amount(current_setting('test.empresa')::uuid,'COMPANY_'||n) order by n)
     from generate_series(1,4) n),
  array[3990,5990,8990,10890]::bigint[], 'flag ligada: catálogo de Empresa na tabela nova');
select extensions.is(private.eva_patient_plan_current_offer_id(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'COMPANY_2'),
  null::uuid,'flag ligada sem oferta nova aprovada: o portal não vende Empresa 2 vidas no preço antigo');
select pg_temp.as_service();
select extensions.is(pg_temp.approve('f52e6000-0000-4000-8000-000000000012','COMPANY_2','f52e-c2-new')->>'totalLives','2',
  'flag ligada: o C-level aprova Empresa 2 vidas a R$ 59,90');
select extensions.is(pg_temp.approve('f52e6000-0000-4000-8000-000000000014','COMPANY_4','f52e-c4-new')->>'totalLives','4',
  'flag ligada: o C-level aprova Empresa 4 vidas a R$ 108,90');
select extensions.is(private.eva_patient_plan_current_offer_id(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'COMPANY_2'),
  'f52e6000-0000-4000-8000-000000000012'::uuid,'flag ligada: o portal vende a oferta de R$ 59,90');

-- Proposta antiga no PIX (2 vidas a R$ 79,80) não é mais gravada com a flag ligada.
select pg_temp.patient(5,'86288366757');
select extensions.throws_ok($q$select pg_temp.proposal(5,'86288366757',2,7980,'PREPAID','45723174000110')$q$,
  '22023','sales_proposal_prepaid_company_unavailable','flag ligada: PIX de 2 vidas a R$ 79,80 é recusado');

-- Aceite de Empresa com 2 vidas: PIX a R$ 59,90.
select pg_temp.patient(2,'11144477735');
select pg_temp.proposal(2,'11144477735',2,5990,'PREPAID','45723174000110');
select pg_temp.as_patient(2);
set local role authenticated;
select set_config('test.accept2',public.eva_patient_sales_proposal_accept('f52ea000-0000-4000-8000-000000000002',current_setting('test.terms'))::text,true);
reset role;
select extensions.is(current_setting('test.accept2')::jsonb->>'next','PAY','2 vidas: segue para o PIX');
select extensions.ok((select gross_amount_cents=5990 and offer_id='f52e6000-0000-4000-8000-000000000012'
  and commercial_snapshot#>>'{patientPlan,planCode}'='COMPANY_2' and (commercial_snapshot#>>'{patientPlan,totalLives}')::integer=2
  from public.eva_finance_contracts where id=(current_setting('test.accept2')::jsonb->>'contractId')::uuid),
  'Empresa 2 vidas fecha a R$ 59,90 (COMPANY_2, oferta nova)');

-- Aceite de Empresa com 4 vidas: PIX a R$ 108,90.
select pg_temp.patient(3,'39053344705');
select pg_temp.proposal(3,'39053344705',4,10890,'PREPAID','11222333000181');
select pg_temp.as_patient(3);
set local role authenticated;
select set_config('test.accept3',public.eva_patient_sales_proposal_accept('f52ea000-0000-4000-8000-000000000003',current_setting('test.terms'))::text,true);
reset role;
select extensions.is(current_setting('test.accept3')::jsonb->>'next','PAY','4 vidas: segue para o PIX');
select extensions.ok((select gross_amount_cents=10890 and commercial_snapshot#>>'{patientPlan,planCode}'='COMPANY_4'
  and (commercial_snapshot#>>'{patientPlan,totalLives}')::integer=4
  from public.eva_finance_contracts where id=(current_setting('test.accept3')::jsonb->>'contractId')::uuid),
  'Empresa 4 vidas fecha a R$ 108,90 (COMPANY_4)');

-- Aceite de Empresa com 6 vidas: fatura mensal a R$ 147,80 (sem plano novo no catálogo).
select pg_temp.patient(4,'15350946056');
select pg_temp.proposal(4,'15350946056',6,14780,'POSTPAID','06990590000123');
select pg_temp.as_patient(4);
set local role authenticated;
select set_config('test.accept4',public.eva_patient_sales_proposal_accept('f52ea000-0000-4000-8000-000000000004',current_setting('test.terms'))::text,true);
reset role;
select extensions.is(current_setting('test.accept4')::jsonb->>'next','ACCEPT_BILLING','6 vidas: segue para o aceite da fatura mensal');
select extensions.ok((select billing_mode='POSTPAID' and lives_count=6 and monthly_amount_cents=14780 and gross_amount_cents=14780
  and offer_id is null
  from public.eva_finance_contracts where id=(current_setting('test.accept4')::jsonb->>'contractId')::uuid),
  'Empresa 6 vidas fecha a R$ 147,80 por mês, 6 vidas, sem oferta de catálogo');

-- ── Quem já é cliente não muda ──────────────────────────────────────────────────────────────
select extensions.ok((select c.gross_amount_cents=7980 and coalesce(c.monthly_amount_cents,7980)=7980
  and (select bool_and(n.amount_cents=7980) from public.eva_finance_installments n where n.contract_id=c.id)
  from public.eva_finance_contracts c where c.id=(current_setting('test.accept1')::jsonb->>'contractId')::uuid),
  'contrato e parcela do cliente de antes continuam R$ 79,80');
select extensions.is((select amount_cents from private.eva_patient_plan_subscriptions where external_reference='f52e-sub-1'),
  7980::bigint,'a assinatura do cliente de antes continua R$ 79,80');
select extensions.ok(private.eva_patient_plan_offer_approved('f52e6000-0000-4000-8000-000000000002'),
  'a oferta de R$ 79,80 do cliente de antes segue aprovada (o checkout dele confere a própria oferta)');

-- Segurança: funções novas sem GRANT, patch auxiliar removido.
select extensions.ok(not has_function_privilege('authenticated','private.eva_patient_plan_company_catalog_amount(uuid,text)','execute')
  and not has_function_privilege('anon','private.eva_patient_plan_company_price_cents(integer,boolean)','execute'),
  'funções de preço do catálogo sem EXECUTE para a API');
select extensions.is(pg_catalog.to_regprocedure('private.eva_patient_plan_company_band_patch(regprocedure,text,text)'),null::regprocedure,
  'função auxiliar do patch removida');
select extensions.ok((select prosecdef and proconfig=array['search_path=""'] from pg_proc
  where oid='public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text)'::regprocedure),
  'a aprovação continua DEFINER com search_path vazio');
select * from extensions.finish();
rollback;
