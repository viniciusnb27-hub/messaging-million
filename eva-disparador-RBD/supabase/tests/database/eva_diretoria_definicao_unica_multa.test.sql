-- Synthetic database contract only: no patient, provider, or production data.
-- Revisão A1 + M1 (20261028290000): a multa do cancelamento pela Diretoria só vai ao Asaas com
-- eva.diretoria_cancel_asaas ligada (desligada = retida para conferência), prévia e dispensa com
-- motivo, quadro do CRM sem multa implícita, e uma definição só de Diretoria (os C-Level).
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- 1. Grants and settings.
select ok((select bool_and(p.prosecdef and p.proconfig=array['search_path=""']
    and has_function_privilege('authenticated',p.oid,'execute') and not has_function_privilege('anon',p.oid,'execute')
    and not has_function_privilege('service_role',p.oid,'execute'))
  from pg_proc p where p.oid in ('public.eva_diretoria_cancel_plan(uuid,uuid,text,boolean,text)'::regprocedure,
    'public.eva_diretoria_cancel_plan(uuid,uuid,text,boolean)'::regprocedure,
    'public.eva_diretoria_cancel_plan_quote(uuid,uuid)'::regprocedure,
    'public.eva_funil_acao_etapa(uuid,text,text,boolean,boolean,text)'::regprocedure,
    'public.eva_funil_acao_etapa(uuid,text,text,boolean)'::regprocedure)),
  'the cancel, quote and funnel RPCs are definers with an empty search_path, for signed-in users only');
select ok((select p.prosecdef and p.proconfig=array['search_path=""'] and not has_function_privilege('anon',p.oid,'execute')
    and not has_function_privilege('authenticated',p.oid,'execute') and not has_function_privilege('service_role',p.oid,'execute')
  from pg_proc p where p.oid='private.eva_is_diretoria(uuid,uuid)'::regprocedure),
  'the single Diretoria definition has no API access');
select ok((select bool_and(p.prosrc like '%private.eva_is_diretoria(%') from pg_proc p where p.oid in (
    'private.eva_patient_principal_assert(uuid)'::regprocedure,'private.eva_diretoria_actor_assert(uuid)'::regprocedure,
    'private.eva_campaign_is_director(uuid,uuid)'::regprocedure,'private.eva_n4_finance_reader(uuid)'::regprocedure,
    'private.eva_n4_finance_writer(uuid)'::regprocedure)),
  'the four Diretoria checks use the single definition');
select ok((select bool_and(p.prosrc not like '%eva_command_actor_is_clevel%' and p.prosrc not like '%org.manage'',v_actor%'
    and p.prosrc not like '%m.role=''c_level''%') from pg_proc p where p.oid in (
    'private.eva_patient_principal_assert(uuid)'::regprocedure,'private.eva_diretoria_actor_assert(uuid)'::regprocedure,
    'private.eva_campaign_is_director(uuid,uuid)'::regprocedure,'private.eva_n4_finance_reader(uuid)'::regprocedure,
    'private.eva_n4_finance_writer(uuid)'::regprocedure)),
  'no divergent Diretoria rule is left in them');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.diretoria_cancel_asaas'),false,
  'the Asaas flag still starts off');

-- 2. Fixture: three C-Level like production (owner + two c_level admins), a seller, edge cases.
-- d1 owner, d2/d3 c_level+admin members, s4 seller, x5 c_level not a member, x6 member role
-- c_level only, x7 c_level member with an inactive profile, x8 c_level member banned, p9 patient.
insert into auth.users(id,aud,role,email,phone,phone_confirmed_at,created_at,updated_at,banned_until)
select ('a1010000-0000-4000-8000-00000000000'||n)::uuid,'authenticated','authenticated',
  case when n<9 then 'a1-'||n||'@example.invalid' end,case when n=9 then '5511999008009' end,case when n=9 then now() end,now(),now(),
  case when n=8 then now()+interval '1 day' end
from generate_series(1,9) n;
insert into public.profiles(id,name,active)
select ('a1010000-0000-4000-8000-00000000000'||n)::uuid,'Synthetic A1 '||n,n<>7 from generate_series(1,9) n
on conflict(id) do update set active=excluded.active;
insert into public.user_roles(user_id,role) values
 ('a1010000-0000-4000-8000-000000000001','c_level'),('a1010000-0000-4000-8000-000000000001','admin'),
 ('a1010000-0000-4000-8000-000000000002','c_level'),('a1010000-0000-4000-8000-000000000002','admin'),
 ('a1010000-0000-4000-8000-000000000003','c_level'),('a1010000-0000-4000-8000-000000000003','admin'),
 ('a1010000-0000-4000-8000-000000000004','seller'),
 ('a1010000-0000-4000-8000-000000000005','c_level'),
 ('a1010000-0000-4000-8000-000000000007','c_level'),
 ('a1010000-0000-4000-8000-000000000008','c_level'),
 ('a1010000-0000-4000-8000-000000000009','client') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'a1010000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000001','Synthetic A1 certification; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('a1010000-0000-4000-8000-000000000001','Synthetic A1 1','a1-1@example.invalid',null,null,'c_level','active','supabase'),
 ('a1010000-0000-4000-8000-000000000009','Synthetic A1 9',null,'5511999008009','52998224725','client','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('a1020000-0000-4000-8000-000000000001','A1 Test','a1-test',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active)
select 'a1020000-0000-4000-8000-000000000001',('a1010000-0000-4000-8000-00000000000'||n)::uuid,
  case when n=6 then 'c_level' else 'admin' end,true from generate_series(1,8) n where n<>5;
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
select set_config('test.terms_sha',(select content_sha256 from private.eva_patient_terms_versions where version_id='portal-paciente-termos-v3'),true);
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('a1030000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000001','a1020000-0000-4000-8000-000000000001','Synthetic agent','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('a1020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','a1030000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('a1040000-0000-4000-8000-000000000001','Synthetic A1','a1010000-0000-4000-8000-000000000001','a1020000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('a1050000-0000-4000-8000-000000000001','a1040000-0000-4000-8000-000000000001','Novo lead','a1020000-0000-4000-8000-000000000001');
-- 4 flag off (held fine), 5 waived fine, 6 flag on (fine to the queue), 7 through the CRM board, 8 no plan.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number)
select ('a1060000-0000-4000-8000-00000000000'||n)::uuid,'a1020000-0000-4000-8000-000000000001','a1040000-0000-4000-8000-000000000001',
  'a1050000-0000-4000-8000-000000000001','Synthetic A1 lead '||n,'551199900810'||n from generate_series(4,8) n;
select ok(private.eva_funil_instalar('a1040000-0000-4000-8000-000000000001')>=0,'the funnel stages are installed');
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('a1020000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'a1010000-0000-4000-8000-000000000001');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('a1020000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id) values
 ('a1070000-0000-4000-8000-000000000002','a1020000-0000-4000-8000-000000000001','mobimedical','Synthetic Dual','monthly',5990,true,'a1-fixture','dual',current_setting('test.product')::uuid);

-- Patient Terms and four prepaid plans with an Asaas subscription, fidelity started 40 days ago.
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
 values ('a1020000-0000-4000-8000-000000000001','a1060000-0000-4000-8000-000000000004','a1010000-0000-4000-8000-000000000009','ACTIVE');
insert into auth.sessions(id,user_id,aal,created_at,updated_at)
 values ('a1080000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000009','aal1',now(),now());
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 values ('a1010000-0000-4000-8000-000000000009','a1020000-0000-4000-8000-000000000001');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash)
 values (repeat('8',64),'a1010000-0000-4000-8000-000000000009','a1080000-0000-4000-8000-000000000001',
  encode(extensions.digest(repeat('1',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('2',64));
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id,legacy_source,legacy_id)
select ('a1090000-0000-4000-8000-00000000000'||n)::uuid,'a1020000-0000-4000-8000-000000000001','person','Synthetic A1 '||n,
  (array['52998224725','11144477735','39053344705','86288366757'])[n-3],('a1060000-0000-4000-8000-00000000000'||n)::uuid,'a1-fixture','p'||n
from generate_series(4,7) n;
select set_config('test.snapshot',jsonb_build_object('patientPlan',jsonb_build_object('planCode','DUAL','totalLives',2),
  'offer',jsonb_build_object('sale_product_id',current_setting('test.product')))::text,true);
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a1010000-0000-4000-8000-000000000009","session_id":"a1080000-0000-4000-8000-000000000001"}',true);
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('1',64))::text,true);
set local role authenticated;
select is(public.eva_patient_terms_accept('portal-paciente-termos-v3',current_setting('test.terms_sha'),'UA',null)->>'accepted','true','fixture accepts the Terms');
reset role;
insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,source_lead_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id,commercial_snapshot)
select ('a10a0000-0000-4000-8000-00000000000'||n)::uuid,'a1020000-0000-4000-8000-000000000001',('a1090000-0000-4000-8000-00000000000'||n)::uuid,
  'a1070000-0000-4000-8000-000000000002',('a1060000-0000-4000-8000-00000000000'||n)::uuid,'a1-contract-'||n,'draft',5990,'eva_patient_plan','a1-c-'||n,
  current_setting('test.snapshot')::jsonb from generate_series(4,7) n;
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
select ('a10b0000-0000-4000-8000-00000000000'||n)::uuid,'a1020000-0000-4000-8000-000000000001',('a10a0000-0000-4000-8000-00000000000'||n)::uuid,
  1,current_date-40,5990,'paid','a1-fixture','prepaid:'||n from generate_series(4,7) n;
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
  required_capability,risk_class,external_effect,reason_code,actor_user_id)
select ('a10c0000-0000-4000-8000-00000000000'||n)::uuid,'a1020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  'patient.plan.subscription.transition','finance.contract',('a10a0000-0000-4000-8000-00000000000'||n)::uuid,'a1-command-'||n,'{}','EXECUTED',
  'patient.plan.self','HIGH',false,'FINANCE_CONTROL','a1010000-0000-4000-8000-000000000009' from generate_series(4,7) n;
insert into private.eva_finance_accepted_sale_checkout_intents(id,empresa_id,contract_id,installment_id,product_id,actor_user_id,preparation_command_id,
  idempotency_key,request_hash,external_reference,account_ref,provider_customer_id,provider_payment_id,status)
select ('a10d0000-0000-4000-8000-00000000000'||n)::uuid,'a1020000-0000-4000-8000-000000000001',('a10a0000-0000-4000-8000-00000000000'||n)::uuid,
  ('a10b0000-0000-4000-8000-00000000000'||n)::uuid,current_setting('test.product')::uuid,'a1010000-0000-4000-8000-000000000009',
  ('a10c0000-0000-4000-8000-00000000000'||n)::uuid,'a1-intent-'||n,repeat('a',64),'a1-ref-'||n,'acct-a1','cus_a1_'||n,'pay_a1_'||n,'CREATED'
  from generate_series(4,7) n;
insert into private.eva_patient_plan_subscriptions(id,contract_id,intent_id,empresa_id,product_id,actor_user_id,external_reference,
  amount_cents,first_due_date,account_ref,provider_subscription_id,provider_customer_id,status)
select ('a10e0000-0000-4000-8000-00000000000'||n)::uuid,('a10a0000-0000-4000-8000-00000000000'||n)::uuid,('a10d0000-0000-4000-8000-00000000000'||n)::uuid,
  'a1020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'a1010000-0000-4000-8000-000000000009',
  'a1-ref-'||n,5990,current_date-40,'acct-a1','sub_a1_'||n,'cus_a1_'||n,'CREATED' from generate_series(4,7) n;
select set_config('eva.contract_fidelity_writer','on',true);
update public.eva_finance_contracts set fidelity_months=12,fidelity_starts_on=(now() at time zone 'America/Sao_Paulo')::date-40,
  fidelity_ends_on=((now() at time zone 'America/Sao_Paulo')::date-40+interval '12 months')::date
 where id::text like 'a10a0000-%';
select set_config('eva.contract_fidelity_writer','off',true);
select set_config('request.headers','',true);
select set_config('test.fine',private.eva_finance_contract_fidelity_quote('a10a0000-0000-4000-8000-000000000004',now())->>'fineCents',true);
select ok(current_setting('test.fine')::bigint>0,'the fixture plans are in fidelity with a fine');

create function pg_temp.as_user(p_n integer) returns void language sql as $$
  select set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub','a1010000-0000-4000-8000-00000000000'||p_n)::text,true);
$$;
create function pg_temp.fine_installment(p_n integer) returns uuid language sql as $$
  select x.fine_installment_id from private.eva_finance_contract_cancellations x
   where x.contract_id=('a10a0000-0000-4000-8000-00000000000'||p_n)::uuid $$;
create function pg_temp.decision(p_n integer) returns private.eva_diretoria_client_cancellations language sql as $$
  select * from private.eva_diretoria_client_cancellations
   where client_id=('a1060000-0000-4000-8000-00000000000'||p_n)::uuid $$;

-- 3. One definition of Diretoria: the three C-Level, nobody else.
select ok(private.eva_is_diretoria('a1020000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000001')
  and private.eva_is_diretoria('a1020000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000002')
  and private.eva_is_diretoria('a1020000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000003'),
  'the three C-Level members are the Diretoria');
select ok(private.eva_is_diretoria('a1020000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000006'),
  'a member with the c_level company role is the Diretoria');
select ok(not private.eva_is_diretoria('a1020000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000004'),
  'a seller is not');
select ok(not private.eva_is_diretoria('a1020000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000005'),
  'a C-Level who is not a member of the company is not');
select ok(not private.eva_is_diretoria('a1020000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000007'),
  'a C-Level with an inactive profile is not');
select ok(not private.eva_is_diretoria('a1020000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000008'),
  'a banned C-Level is not');
select ok(not coalesce(private.eva_is_diretoria(null,'a1010000-0000-4000-8000-000000000001'),false)
  and not coalesce(private.eva_is_diretoria('a1020000-0000-4000-8000-000000000001',null),false),'no company or no user: not');
select ok(private.eva_campaign_is_director('a1020000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000001')
  and private.eva_campaign_is_director('a1020000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000002')
  and private.eva_campaign_is_director('a1020000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000003')
  and not private.eva_campaign_is_director('a1020000-0000-4000-8000-000000000001','a1010000-0000-4000-8000-000000000004'),
  'campaigns: the three C-Level direct, the seller does not');

create function pg_temp.checks(p_n integer) returns boolean[] language plpgsql as $$
declare r boolean[]:='{}';
begin
  perform pg_temp.as_user(p_n);
  r:=r||coalesce(private.eva_n4_finance_reader('a1020000-0000-4000-8000-000000000001'),false);
  r:=r||coalesce(private.eva_n4_finance_writer('a1020000-0000-4000-8000-000000000001'),false);
  begin perform private.eva_diretoria_actor_assert('a1020000-0000-4000-8000-000000000001'); r:=r||true;
  exception when others then r:=r||false; end;
  begin perform private.eva_patient_principal_assert('a1020000-0000-4000-8000-000000000001'); r:=r||true;
  exception when others then r:=r||false; end;
  return r;
end $$;
select is(pg_temp.checks(1),array[true,true,true,true],'owner: finance read/write, Diretoria actions and MobiMedical Diretoria');
select is(pg_temp.checks(2),array[true,true,true,true],'second C-Level: the same access');
select is(pg_temp.checks(3),array[true,true,true,true],'third C-Level: the same access');
select is((pg_temp.checks(5))[3:4],array[false,false],'a C-Level outside the company: no Diretoria action');
select is((pg_temp.checks(7))[3:4],array[false,false],'an inactive C-Level: no Diretoria action');

-- 4. Who cancels: a seller cannot preview or cancel.
select pg_temp.as_user(4);
set local role authenticated;
select throws_ok($$select public.eva_diretoria_cancel_plan_quote('a1020000-0000-4000-8000-000000000001','a1060000-0000-4000-8000-000000000004')$$,
  '42501',null,'a seller cannot preview');
select throws_ok($$select public.eva_diretoria_cancel_plan('a1020000-0000-4000-8000-000000000001','a1060000-0000-4000-8000-000000000004','Pedido',true,null)$$,
  '42501',null,'a seller cannot cancel');
reset role;

-- 5. Preview with the flag off: the fine, where it goes, until when there is access.
select pg_temp.as_user(2);
set local role authenticated;
select ok((select (q->>'fineCents')::bigint=current_setting('test.fine')::bigint and q->>'fineDestination'='CONFERENCIA'
    and (q->>'canWaive')::boolean and q->>'accessCut'='NOW' and (q->>'accessUntil')::timestamptz<=now()
    and q->>'fineReason'='EARLY_CANCELLATION' and (q->>'remainingMonths')::integer>0 and q->>'externalEffects'='false'
  from public.eva_diretoria_cancel_plan_quote('a1020000-0000-4000-8000-000000000001','a1060000-0000-4000-8000-000000000004') q),
  'the preview shows the fine, that it goes to review, and that access ends now');
select ok((select (q->>'fineCents')::bigint=0 and q->>'fineDestination'='SEM_MULTA' and not (q->>'canWaive')::boolean
  from public.eva_diretoria_cancel_plan_quote('a1020000-0000-4000-8000-000000000001','a1060000-0000-4000-8000-000000000008') q),
  'no plan: no fine in the preview');

-- 6. Flag off: the fine is recorded but held for review, never queued for Asaas.
select ok((select r->>'multa'='RETIDA_FLAG' and (r->>'fineHeld')::boolean and (r->>'fineCents')::bigint=current_setting('test.fine')::bigint
    and r->>'asaas'='RETIDO_FLAG' and r->>'statusAfter'='CANCELADO' and r->>'feeWaived'='false'
  from public.eva_diretoria_cancel_plan('a1020000-0000-4000-8000-000000000001','a1060000-0000-4000-8000-000000000004',
    'Pedido do cliente por telefone',true,null) r),
  'a C-Level who is not the owner cancels; the fine is held with the flag off');
reset role;
select ok((select n.status='pending' and n.legacy_source='eva_contract_fine' and n.amount_cents=current_setting('test.fine')::bigint
  from public.eva_finance_installments n where n.id=pg_temp.fine_installment(4)),'the fine installment is recorded as pending');
select ok(not private.eva_finance_installment_collectible(pg_temp.fine_installment(4)),'a held fine is not collectible');
select is((select (d).fine_effect||':'||(d).fine_cents::text from (select pg_temp.decision(4) d) z),
  'RETIDA_FLAG:'||current_setting('test.fine'),'the decision records the held fine');
select is((select count(*)::integer from public.eva_data_quality_issues where issue_code='diretoria_multa_retida'
  and empresa_id='a1020000-0000-4000-8000-000000000001' and status='OPEN'
  and (evidence->>'fineCents')::bigint=current_setting('test.fine')::bigint),1,'the finance team gets a review warning');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select set_config('request.jwt.claim.role','service_role',true);
select lives_ok($$select public.eva_finance_contract_provider_claim('a1020000-0000-4000-8000-000000000001',
  current_setting('test.product')::uuid,'acct-a1',10)$$,'the Asaas worker claims its queue');
select is((select count(*)::integer from private.eva_finance_contract_provider_charges where installment_id=pg_temp.fine_installment(4)),0,
  'the held fine never enters the Asaas charge queue');
select throws_ok(format($$insert into private.eva_finance_contract_provider_charges(empresa_id,contract_id,installment_id,kind,account_ref,
  external_reference,amount_cents,due_date) values(%L,%L,%L,'CONTRACT_FINE','acct-a1','eva-contract-charge:'||%L,%s,current_date)$$,
  'a1020000-0000-4000-8000-000000000001','a10a0000-0000-4000-8000-000000000004',pg_temp.fine_installment(4),pg_temp.fine_installment(4),current_setting('test.fine')),
  '42501',null,'and a direct insert is refused by the charge guard');
select set_config('request.jwt.claim.role','',true);

-- 7. Waiving the fine requires a reason; the fine is not created.
select pg_temp.as_user(3);
set local role authenticated;
select throws_ok($$select public.eva_diretoria_cancel_plan('a1020000-0000-4000-8000-000000000001','a1060000-0000-4000-8000-000000000005',
  'Cliente mudou de cidade',false,null)$$,'22023','Escreva o motivo para dispensar a multa.','waiving without a reason is refused');
select throws_ok($$select public.eva_diretoria_cancel_plan('a1020000-0000-4000-8000-000000000001','a1060000-0000-4000-8000-000000000005',
  'Cliente mudou de cidade',false)$$,'22023','Escreva o motivo para dispensar a multa.','the old signature cannot waive without a reason');
select ok((select r->>'multa'='DISPENSADA' and (r->>'fineCents')::bigint=0 and r->>'feeWaived'='true'
  from public.eva_diretoria_cancel_plan('a1020000-0000-4000-8000-000000000001','a1060000-0000-4000-8000-000000000005',
    'Cliente mudou de cidade',false,'Cliente antigo, decisão comercial') r),'the third C-Level waives with a reason');
reset role;
select ok(pg_temp.fine_installment(5) is null and (select fee_waived and fine_cents=0 from private.eva_finance_contract_cancellations
  where contract_id='a10a0000-0000-4000-8000-000000000005'),'waived: no fine installment');
select ok((select (d).fine_effect='DISPENSADA' and (d).fine_cents=current_setting('test.fine')::bigint
    and (d).fee_waiver_reason='Cliente antigo, decisão comercial' from (select pg_temp.decision(5) d) z),
  'the decision keeps the waived amount and the reason');
select is((select count(*)::integer from public.eva_event_ledger where aggregate_id='a1060000-0000-4000-8000-000000000005'
  and event_type='plan.fine_waived' and reason_code='DIRETORIA_FINE_WAIVED' and not payload ? 'reason'),1,
  'one plan.fine_waived without free text');

-- 8. CRM board: no implicit fine; the choice and the waiver reason go through.
select ok(exists(select 1 from public.pipeline_stages where pipeline_id='a1040000-0000-4000-8000-000000000001'
  and funnel_key='CANCELADO' and funnel_mode='ACAO'),'the board has the Cancelado stage');
select pg_temp.as_user(1);
set local role authenticated;
select throws_ok($$select public.eva_funil_acao_etapa('a1060000-0000-4000-8000-000000000007','CANCELADO','Pedido do cliente',true)$$,
  '22023','Este cliente tem multa de fidelidade. Veja a prévia e escolha cobrar ou dispensar a multa.',
  'the old board call refuses a client with a fine instead of charging it');
select throws_ok($$select public.eva_funil_acao_etapa('a1060000-0000-4000-8000-000000000007','CANCELADO','Pedido do cliente',true,false,null)$$,
  '22023','Escreva o motivo para dispensar a multa.','the board needs the waiver reason');
reset role;
select ok(pg_temp.fine_installment(7) is null and not exists(select 1 from private.eva_diretoria_client_cancellations
  where client_id='a1060000-0000-4000-8000-000000000007'),'the refusals changed nothing');
set local role authenticated;
select ok((select r#>>'{resultado,multa}'='DISPENSADA' and r#>>'{resultado,status}'='CANCELADO' and r->>'etapaAtual'='CANCELADO'
  from public.eva_funil_acao_etapa('a1060000-0000-4000-8000-000000000007','CANCELADO','Pedido do cliente',true,false,'Erro na venda') r),
  'the board cancels with the fine waived and the stage follows');
select throws_ok($$select public.eva_funil_acao_etapa('a1060000-0000-4000-8000-000000000008','CANCELADO','Pedido',true)$$,
  '22023','Este cliente não tem plano nem cortesia para cancelar.','no plan: the board refuses as before');
reset role;

-- 9. Flag on: the preview says Asaas, a new cancel queues the fine, a repeat releases the held one.
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values('a1020000-0000-4000-8000-000000000001','eva.diretoria_cancel_asaas',true);
select pg_temp.as_user(2);
set local role authenticated;
select is(public.eva_diretoria_cancel_plan_quote('a1020000-0000-4000-8000-000000000001','a1060000-0000-4000-8000-000000000006')->>'fineDestination',
  'ASAAS','with the flag on the preview says the fine goes to Asaas');
select ok((select r#>>'{resultado,multa}'='NA_FILA' and r#>>'{resultado,fineHeld}'='false' and r#>>'{resultado,asaas}'='NA_FILA'
  from public.eva_funil_acao_etapa('a1060000-0000-4000-8000-000000000006','CANCELADO','Pedido do cliente',true,true,null) r),
  'the board charges the fine when the C-Level chooses to, flag on');
reset role;
select ok(private.eva_finance_installment_collectible(pg_temp.fine_installment(6)),'a queued fine is collectible');
set local role authenticated;
select ok((select r->>'replayed'='true' and (r->>'released')::boolean and r->>'multa'='NA_FILA' and r->>'asaas'='NA_FILA'
  from public.eva_diretoria_cancel_plan('a1020000-0000-4000-8000-000000000001','a1060000-0000-4000-8000-000000000004',
    'Pedido do cliente por telefone',true,null) r),'with the flag on, repeating releases the held fine and subscription');
reset role;
select ok(private.eva_finance_installment_collectible(pg_temp.fine_installment(4)),'the released fine is collectible');
select is((select count(*)::integer from public.eva_data_quality_issues where issue_code='diretoria_multa_retida'
  and empresa_id='a1020000-0000-4000-8000-000000000001' and status='OPEN'),0,'the review warning is resolved');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select set_config('request.jwt.claim.role','service_role',true);
select lives_ok($$select public.eva_finance_contract_provider_claim('a1020000-0000-4000-8000-000000000001',
  current_setting('test.product')::uuid,'acct-a1',10)$$,'the Asaas worker claims again');
select is((select count(*)::integer from private.eva_finance_contract_provider_charges
  where installment_id in (pg_temp.fine_installment(4),pg_temp.fine_installment(6)) and kind='CONTRACT_FINE'),2,
  'both fines are now in the existing Asaas queue');
select set_config('request.jwt.claim.role','',true);

-- 10. The patient cancel path is untouched.
select ok((select md5(prosrc)='17563b074510bfefe863f0219a96036e' or prosrc like '%eva_finance_contract_cancel_apply(c.id,uid,''PATIENT_PORTAL'',q,false,false,true,null,%'
  from pg_proc where oid='public.eva_patient_plan_cancel(uuid,text,text,text)'::regprocedure),'the patient cancel is unchanged');

select * from finish();
rollback;
