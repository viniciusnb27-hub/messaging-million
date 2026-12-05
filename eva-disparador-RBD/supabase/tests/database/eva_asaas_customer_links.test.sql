-- One Asaas customer per CPF/CNPJ and account: lease, record, busy, stale (20261024220200).
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(13);

select extensions.ok((select relrowsecurity from pg_class where oid='private.eva_asaas_customer_links'::regclass),'links have RLS enabled');
select extensions.ok(not has_table_privilege('service_role','private.eva_asaas_customer_links','select')
  and not has_table_privilege('authenticated','private.eva_asaas_customer_links','select'),'no API role reads the table');
select extensions.ok(not has_function_privilege('authenticated','public.eva_asaas_customer_claim(text,text,text)','EXECUTE')
  and not has_function_privilege('anon','public.eva_asaas_customer_record(text,text,text,uuid)','EXECUTE'),'browser cannot claim or record');

select set_config('request.jwt.claim.role','authenticated',true);
select extensions.throws_ok($q$select public.eva_asaas_customer_claim(repeat('a',64),repeat('b',64))$q$,'42501',null,'service role is required');
select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select extensions.throws_ok($q$select public.eva_asaas_customer_claim('raw-token','52998224725')$q$,'22023',null,'only hashes are accepted');

select set_config('test.first',public.eva_asaas_customer_claim(repeat('a',64),repeat('b',64))::text,true);
select extensions.is(current_setting('test.first')::jsonb->>'status','LEASED','the first request gets the lease');
select extensions.is(public.eva_asaas_customer_claim(repeat('a',64),repeat('b',64))->>'status','BUSY','a parallel request of the same CPF waits');
select extensions.is(public.eva_asaas_customer_claim(repeat('c',64),repeat('b',64))->>'status','LEASED','another Asaas account is independent');
select extensions.throws_ok($q$select public.eva_asaas_customer_record(repeat('a',64),repeat('b',64),'cus_2',gen_random_uuid())$q$,
  '55P03',null,'a request without the lease cannot record');
select extensions.is(public.eva_asaas_customer_record(repeat('a',64),repeat('b',64),'cus_1',(current_setting('test.first')::jsonb->>'leaseToken')::uuid)->>'customerId',
  'cus_1','the lease holder records the customer');
select extensions.is(public.eva_asaas_customer_claim(repeat('a',64),repeat('b',64))::text,'{"status": "MAPPED", "customerId": "cus_1"}','next requests reuse it');
select extensions.is(public.eva_asaas_customer_claim(repeat('a',64),repeat('b',64),'cus_other')->>'status','MAPPED','a stale id that is not the mapped one changes nothing');
select extensions.is(public.eva_asaas_customer_claim(repeat('a',64),repeat('b',64),'cus_1')->>'status','LEASED','a customer deleted in Asaas is forgotten and searched again');

select * from extensions.finish();
rollback;
