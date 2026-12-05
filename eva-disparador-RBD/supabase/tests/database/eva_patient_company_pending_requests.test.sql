-- Synthetic, transaction-local contract for pending patient/company requests.
-- No company is claimed, no documents are uploaded, and no clinical or finance
-- records are created by this request flow.
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

select extensions.has_table('private','eva_patient_company_requests',
  'company requests are held in the private schema');
select extensions.ok((select relrowsecurity from pg_class
  where oid='private.eva_patient_company_requests'::regclass),
  'company request rows have RLS enabled');
select extensions.ok((select relrowsecurity from pg_class
  where oid='private.eva_patient_company_request_events'::regclass),
  'request audit rows have RLS enabled');
select extensions.ok((select relrowsecurity from pg_class
  where oid='private.eva_patient_company_lookup_budgets'::regclass),
  'lookup budget rows have RLS enabled');
select extensions.ok(
  not has_table_privilege('anon','private.eva_patient_company_requests','select')
  and not has_table_privilege('authenticated','private.eva_patient_company_requests','select')
  and not has_table_privilege('service_role','private.eva_patient_company_requests','select')
  and not has_table_privilege('anon','private.eva_patient_company_request_events','select')
  and not has_table_privilege('authenticated','private.eva_patient_company_request_events','select')
  and not has_table_privilege('service_role','private.eva_patient_company_request_events','select'),
  'request and audit tables are inaccessible to browser and service roles');
select extensions.ok(
  has_function_privilege('authenticated','public.eva_patient_company_request(text,jsonb)','execute')
  and not has_function_privilege('anon','public.eva_patient_company_request(text,jsonb)','execute')
  and not has_function_privilege('service_role','public.eva_patient_company_request(text,jsonb)','execute'),
  'only the authenticated patient can call the request RPC');
select extensions.ok(
  has_function_privilege('service_role','public.eva_patient_company_lookup_budget(text)','execute')
  and not has_function_privilege('anon','public.eva_patient_company_lookup_budget(text)','execute')
  and not has_function_privilege('authenticated','public.eva_patient_company_lookup_budget(text)','execute'),
  'lookup budget is service-only');
select extensions.ok((select prosecdef and proconfig @> array['search_path=""']
  from pg_proc where oid='public.eva_patient_company_request(text,jsonb)'::regprocedure),
  'request RPC is security definer with an empty search path');
select extensions.ok((select prosecdef and proconfig @> array['search_path=""']
  from pg_proc where oid='public.eva_patient_company_lookup_budget(text)'::regprocedure),
  'lookup budget RPC is security definer with an empty search path');
select extensions.ok((select domain='PATIENT' and record_type='PATIENT_COMPANY_REQUEST'
  and mutation_mode='CUSTOM' and required_capability='patient.self' and risk_class='HIGH'
  and not requires_human_approval and not external_effect and active
  from public.eva_command_catalog where command_type='patient.company.pending_request'),
  'pending company request has its exact active governed command contract');
select extensions.ok(private.eva_patient_company_cnpj_valid('12ABC34501DE35')
  and not private.eva_patient_company_cnpj_valid('12ABC34501DE36'),
  'CNPJ validator accepts canonical Receita alphanumeric values and rejects a bad check digit');

insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('b9900000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000101',now(),now(),now()),
 ('b9900000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000102',now(),now(),now()),
 ('b9900000-0000-4000-8000-000000000003','authenticated','authenticated','5511999000103',now(),now(),now());
insert into public.profiles(id,name,active) values
 ('b9900000-0000-4000-8000-000000000001','Synthetic patient one',true),
 ('b9900000-0000-4000-8000-000000000002','Synthetic patient two',true),
 ('b9900000-0000-4000-8000-000000000003','Synthetic patient three',true);
insert into public.user_roles(user_id,role) values
 ('b9900000-0000-4000-8000-000000000001','client'),
 ('b9900000-0000-4000-8000-000000000002','client'),
 ('b9900000-0000-4000-8000-000000000003','client');
insert into public.eva_identity_profiles(user_id,display_name,phone,cpf_digits,eva_role,status,identity_source) values
 ('b9900000-0000-4000-8000-000000000001','Synthetic patient one','5511999000101','52998224725','client','active','supabase'),
 ('b9900000-0000-4000-8000-000000000002','Synthetic patient two','5511999000102','11144477735','client','active','supabase'),
 ('b9900000-0000-4000-8000-000000000003','Synthetic patient three','5511999000103','93541134780','client','active','supabase');
insert into public.crm_empresas(id,name,slug,active)
 values('b9910000-0000-4000-8000-000000000001','Synthetic company request scope','company-request-scope',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
 values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,base_url)
 select 'b9910000-0000-4000-8000-000000000001',id,'MOBIMEDICAL',false,'SHADOW','https://clinic.invalid'
 from public.eva_products where code='MOBIMEDICAL';
insert into public.pipelines(id,name,owner_id,empresa_id)
 values('b9930000-0000-4000-8000-000000000001','Synthetic company request pipeline',
  'b9900000-0000-4000-8000-000000000001','b9910000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
 values('b9940000-0000-4000-8000-000000000001','b9930000-0000-4000-8000-000000000001',
  'Patients','b9910000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('b9950000-0000-4000-8000-000000000001','b9910000-0000-4000-8000-000000000001','b9930000-0000-4000-8000-000000000001','b9940000-0000-4000-8000-000000000001','Synthetic patient one','5511999000101'),
 ('b9950000-0000-4000-8000-000000000002','b9910000-0000-4000-8000-000000000001','b9930000-0000-4000-8000-000000000001','b9940000-0000-4000-8000-000000000001','Synthetic patient two','5511999000102'),
 ('b9950000-0000-4000-8000-000000000003','b9910000-0000-4000-8000-000000000001','b9930000-0000-4000-8000-000000000001','b9940000-0000-4000-8000-000000000001','Synthetic patient three','5511999000103');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('b9910000-0000-4000-8000-000000000001','b9950000-0000-4000-8000-000000000001','b9900000-0000-4000-8000-000000000001','ACTIVE'),
 ('b9910000-0000-4000-8000-000000000001','b9950000-0000-4000-8000-000000000002','b9900000-0000-4000-8000-000000000002','ACTIVE'),
 ('b9910000-0000-4000-8000-000000000001','b9950000-0000-4000-8000-000000000003','b9900000-0000-4000-8000-000000000003','ACTIVE');
insert into private.eva_patient_auth_accounts(user_id,empresa_id) values
 ('b9900000-0000-4000-8000-000000000001','b9910000-0000-4000-8000-000000000001'),
 ('b9900000-0000-4000-8000-000000000002','b9910000-0000-4000-8000-000000000001'),
 ('b9900000-0000-4000-8000-000000000003','b9910000-0000-4000-8000-000000000001');
insert into auth.sessions(id,user_id,aal,created_at,updated_at,not_after) values
 ('b9960000-0000-4000-8000-000000000001','b9900000-0000-4000-8000-000000000001','aal1',now(),now(),now()+interval '1 day'),
 ('b9960000-0000-4000-8000-000000000002','b9900000-0000-4000-8000-000000000002','aal1',now(),now(),now()+interval '1 day'),
 ('b9960000-0000-4000-8000-000000000003','b9900000-0000-4000-8000-000000000003','aal1',now(),now(),now()+interval '1 day');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash,unlocked_until,expires_at) values
 (repeat('1',64),'b9900000-0000-4000-8000-000000000001','b9960000-0000-4000-8000-000000000001',encode(extensions.digest(repeat('a',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('b',64),now()+interval '1 hour',now()+interval '1 day'),
 (repeat('2',64),'b9900000-0000-4000-8000-000000000002','b9960000-0000-4000-8000-000000000002',encode(extensions.digest(repeat('c',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('d',64),now()+interval '1 hour',now()+interval '1 day'),
 (repeat('3',64),'b9900000-0000-4000-8000-000000000003','b9960000-0000-4000-8000-000000000003',encode(extensions.digest(repeat('e',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('f',64),now()+interval '1 hour',now()+interval '1 day');

create function pg_temp.use_company_patient(p_user uuid,p_session uuid,p_proof text) returns void
language plpgsql set search_path='' as $$
begin
  perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',p_user::text,'session_id',p_session::text)::text,true);
  perform set_config('request.headers',jsonb_build_object('x-eva-patient-proof',p_proof)::text,true);
end;
$$;

select set_config('request.jwt.claims','{"role":"authenticated"}',true);
select set_config('request.headers','{}',true);
set local role authenticated;
select extensions.throws_ok(
  $$select public.eva_patient_company_request('submit','{"cnpj":"11222333000181","responsible_cpf":"52998224725"}')$$,
  '42501','patient_company_request_denied','anonymous invocation is denied');

select pg_temp.use_company_patient('b9900000-0000-4000-8000-000000000001','b9960000-0000-4000-8000-000000000001',repeat('a',64));
select extensions.is(public.eva_patient_auth_session_gate(),true,'synthetic live native session plus exact BFF proof is accepted');
select extensions.throws_ok(
  $$select public.eva_patient_company_request('submit','{"cnpj":"11222333000181","responsible_cpf":"11144477735"}')$$,
  '42501','patient_company_responsible_identity_mismatch','a different patient CPF cannot submit for this account');
select extensions.throws_ok(
  $$select public.eva_patient_company_request('submit','{"cnpj":"11222333000180","responsible_cpf":"52998224725"}')$$,
  '22023','patient_company_request_invalid','invalid CNPJ checksum is denied');
select extensions.throws_ok(
  $$select public.eva_patient_company_request('submit','{"cnpj":"11222333000181","responsible_cpf":"11111111111"}')$$,
  '22023','patient_company_request_invalid','invalid CPF is denied');
select extensions.throws_ok(
  $$select public.eva_patient_company_request('submit','{"cnpj":"11222333000181","responsible_cpf":"52998224725","companyName":"Claimed legal owner"}')$$,
  '22023','patient_company_request_invalid','unknown top-level authority fields are rejected');
select extensions.throws_ok(
  $$select public.eva_patient_company_request('submit',jsonb_build_object('cnpj','11222333000181','responsible_cpf','52998224725','declared_company',jsonb_build_object('companyName','AB')))$$,
  '22023','patient_company_request_invalid','declared legal name must have at least three characters');
select extensions.throws_ok(
  $$select public.eva_patient_company_request('submit',jsonb_build_object('cnpj','11222333000181','responsible_cpf','52998224725','declared_company',jsonb_build_object('companyName',repeat('x',181))))$$,
  '22023','patient_company_request_invalid','declared legal name is bounded to 180 characters');
select extensions.throws_ok(
  $$select public.eva_patient_company_request('submit',jsonb_build_object('cnpj','11222333000181','responsible_cpf','52998224725','declared_company',jsonb_build_object('companyName','Empresa','uf','pr')))$$,
  '22023','patient_company_request_invalid','declared UF must already be two uppercase letters');
select extensions.throws_ok(
  $$select public.eva_patient_company_request('submit',jsonb_build_object('cnpj','11222333000181','responsible_cpf','52998224725','declared_company',jsonb_build_object('companyName','Empresa','cep','ABC80000')))$$,
  '22023','patient_company_request_invalid','declared CEP accepts only eight digits or formatted CEP');
create temp table company_request_first as
select public.eva_patient_company_request('submit','{"cnpj":"11222333000181","responsible_cpf":"52998224725","declared_company":{"companyName":"Empresa declarada","tradeName":"Nome comercial","address":"Rua Exemplo, 1","municipality":"Curitiba","uf":"PR","cep":"80000-000"}}') as receipt;
select extensions.is((select receipt #>> '{request,status}' from company_request_first),
  'PENDING_DOCUMENTS','request is recorded as pending documents only');
select extensions.is(
  (public.eva_patient_company_request('submit','{"cnpj":"11222333000181","responsible_cpf":"52998224725","declared_company":{"companyName":"Alteração não aplicada"}}')
    ->>'replayed'),
  'true','same user and CNPJ replay returns the original pending request');
select extensions.is(
  (select receipt #>> '{request,requiredDocuments,0}' from company_request_first),
  'latest_articles_of_association','request receipt lists the required document sequence');
reset role;
select extensions.is(
  (select count(*)::integer from private.eva_patient_company_requests
    where user_id='b9900000-0000-4000-8000-000000000001'),
  1,'idempotent replay creates one request row');
select extensions.is(
  (select declared_company from private.eva_patient_company_requests
    where user_id='b9900000-0000-4000-8000-000000000001'),
  '{"companyName":"Empresa declarada","tradeName":"Nome comercial","address":"Rua Exemplo, 1","municipality":"Curitiba","uf":"PR","cep":"80000000","dataSource":"USER_SUPPLIED_REFERENCE"}'::jsonb,
  'request keeps only normalized user-supplied reference fields and labels them unverified');
select extensions.is(
  (select required_docs from private.eva_patient_company_requests
    where user_id='b9900000-0000-4000-8000-000000000001'),
  array['latest_articles_of_association','mobimedical_adherence_term','mobimedical_contract']::text[],
  'required documents are the three agreed future documents');
select extensions.is(
  (select count(*)::integer from private.eva_patient_company_request_events
    where actor_user_id='b9900000-0000-4000-8000-000000000001'),
  2,'both first submission and replay are append-audited');
select extensions.is(
  (select count(*)::integer from public.eva_commands
    where command_type='patient.company.pending_request'
      and aggregate_id=(select id from private.eva_patient_company_requests
        where user_id='b9900000-0000-4000-8000-000000000001')),
  1,'first submit and replay resolve to one canonical command');
select extensions.ok((select cmd.empresa_id='b9910000-0000-4000-8000-000000000001'
    and cmd.actor_user_id='b9900000-0000-4000-8000-000000000001'
    and cmd.aggregate_type='PATIENT_COMPANY_REQUEST'
    and cmd.idempotency_key=cmd.aggregate_id::text
    and cmd.payload='{"action":"submit","status":"PENDING_DOCUMENTS"}'::jsonb
    and cmd.result='{"status":"PENDING_DOCUMENTS"}'::jsonb
    and not cmd.external_effect
    and (select count(*)=1 from public.eva_event_ledger ev where ev.causation_id=cmd.id)
    and exists(select 1 from public.eva_event_ledger ev where ev.causation_id=cmd.id
      and ev.empresa_id=cmd.empresa_id and ev.actor_user_id=cmd.actor_user_id
      and ev.event_type='patient.company.pending_request.executed'
      and ev.payload=jsonb_build_object('commandId',cmd.id,
        'result',jsonb_build_object('status','PENDING_DOCUMENTS'),'dryRun',false))
    and not (cmd.payload::text||cmd.result::text) ~ '(11222333000181|52998224725|Empresa declarada)'
    from public.eva_commands cmd
    where cmd.command_type='patient.company.pending_request'
      and cmd.actor_user_id='b9900000-0000-4000-8000-000000000001'),
  'canonical command and event use patient scope, idempotency, and PII-free receipts');
select extensions.is(
  (select count(*)::integer from public.user_roles
    where user_id='b9900000-0000-4000-8000-000000000001' and role<>'client'),
  0,'company request grants no role');
select extensions.is(
  (select count(*)::integer from public.eva_client_auth_links
    where user_id='b9900000-0000-4000-8000-000000000001'),
  1,'company request creates no additional patient or company link beyond the fixture link');
select extensions.is(
  (select count(*)::integer from public.crm_empresa_members
    where user_id='b9900000-0000-4000-8000-000000000001'),
  0,'company request creates no company membership');
select extensions.is(
  (select count(*)::integer from public.eva_clinic_entitlements
    where client_id in (select id from public.crm_leads where contact_number='5511999000101')),
  0,'company request creates no clinical entitlement');
set local role authenticated;
select extensions.is(
  jsonb_array_length(public.eva_clinic_patient_self_context()->'contexts'),
  1,'company request creates no extra clinical self context beyond the fixture link');
select extensions.throws_ok(
  $$select public.eva_clinic_appointment_request(
    'b9910000-0000-4000-8000-000000000001',
    (select id from public.eva_products where code='MOBIMEDICAL'),
    'b9920000-0000-4000-8000-000000000001','General',current_date + 1,'10:00',null,null)$$,
  '42501','Beneficiary operation denied','pending company request cannot schedule a clinical appointment');

-- Seed nine additional pending drafts under this test transaction to prove the
-- per-patient cap; this direct fixture bypasses no production command surface.
reset role;
insert into private.eva_patient_company_requests(user_id,cnpj_digits)
select 'b9900000-0000-4000-8000-000000000001', cnpj
from unnest(array[
  '12ABC345010060','12ABC345010140','12ABC345010221','12ABC345010302','12ABC345010493',
  '12ABC345010574','12ABC345010655','12ABC345010736','12ABC345010817'
]::text[]) as valueset(cnpj);
select extensions.is((select count(*)::integer from private.eva_patient_company_requests
  where user_id='b9900000-0000-4000-8000-000000000001'),10,
  'patient request fixture is at the bounded ten-request ceiling');
select pg_temp.use_company_patient('b9900000-0000-4000-8000-000000000001','b9960000-0000-4000-8000-000000000001',repeat('a',64));
set local role authenticated;
select extensions.throws_ok(
  $$select public.eva_patient_company_request('submit','{"cnpj":"12ABC345010906","responsible_cpf":"52998224725"}')$$,
  '54000','patient_company_request_limit','patient cannot create an eleventh pending company request');
reset role;

-- The same CNPJ may have independent pending claimants; it confers no shared
-- access and neither request is visible from the other patient account.
select pg_temp.use_company_patient('b9900000-0000-4000-8000-000000000002','b9960000-0000-4000-8000-000000000002',repeat('c',64));
set local role authenticated;
select extensions.is(
  (public.eva_patient_company_request('submit','{"cnpj":"11222333000181","responsible_cpf":"11144477735"}')
    #>> '{request,status}'),
  'PENDING_DOCUMENTS','another patient may independently submit the same CNPJ');
select extensions.is(
  jsonb_array_length(public.eva_patient_company_request('list','{}')->'requests'),
  1,'each patient lists only their own pending request');
select extensions.is(
  public.eva_patient_company_request('list','{}')->'requests'->0->>'cnpj',
  '11222333000181','patient list returns only the caller-owned CNPJ');
reset role;
select extensions.is(
  (select count(*)::integer from private.eva_patient_company_requests
    where cnpj_digits='11222333000181'),
  2,'unique scope is per responsible user and CNPJ, not global company ownership');
-- An otherwise valid patient whose native BFF account has no scoped live
-- session is denied by the existing server-session gate.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"b9900000-0000-4000-8000-000000000002","session_id":"b9960000-0000-4000-8000-000000000002"}',true);
select set_config('request.headers','{}',true);
set local role authenticated;
select extensions.throws_ok(
  $$select public.eva_patient_company_request('list','{}')$$,
  '42501','patient_company_request_denied','native BFF session proof is required for an enrolled account');
reset role;

reset role;
select pg_temp.use_company_patient('b9900000-0000-4000-8000-000000000003','b9960000-0000-4000-8000-000000000003',repeat('e',64));
set local role authenticated;
select extensions.is(
  jsonb_array_length(public.eva_patient_company_request('list','{}')->'requests'),
  0,'patient cannot enumerate another user pending requests');
select extensions.is(
  public.eva_patient_company_request('submit','{"cnpj":"12ABC34501DE35","responsible_cpf":"93541134780"}') #>> '{request,cnpj}',
  '12ABC34501DE35','canonical Receita alphanumeric CNPJ is preserved');
select extensions.throws_ok(
  $$select public.eva_patient_company_request('approve','{"id":"b9920000-0000-4000-8000-000000000001"}')$$,
  '22023','patient_company_request_invalid','RPC exposes no approval or ownership-promotion action');
reset role;

select set_config('request.jwt.claims','{"role":"service_role"}',true);
select extensions.throws_ok(
  $$select public.eva_patient_company_lookup_budget('invalid')$$,
  '42501','patient_company_lookup_budget_denied','malformed ingress fingerprint is rejected');
select extensions.is(
  public.eva_patient_company_lookup_budget(repeat('a',64))->>'allowed',
  'true','first CNPJ lookup is admitted');
select extensions.is(
  (select count(*)::integer from generate_series(1,9) g
    where public.eva_patient_company_lookup_budget(repeat('a',64))->>'allowed'='true'),
  9,'the remaining hourly lookup budget allows nine more requests');
select extensions.is(
  public.eva_patient_company_lookup_budget(repeat('a',64))->>'allowed',
  'false','eleventh hourly lookup is denied');
select extensions.is(
  public.eva_patient_company_lookup_budget(repeat('b',64))->>'allowed',
  'true','separate HMAC fingerprint has its own budget');
select extensions.is(
  (select count(*)::integer from private.eva_patient_company_lookup_budgets
    where ip_hash in (repeat('a',64),repeat('b',64))),
  2,'budget table stores only hashed fingerprints');

select * from extensions.finish();
rollback;
