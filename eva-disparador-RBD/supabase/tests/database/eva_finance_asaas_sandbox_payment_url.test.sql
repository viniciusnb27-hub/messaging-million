-- Synthetic database contract only: no patient, provider, or production data.
-- Asaas sandbox payment links (20261023142300): a https://sandbox.asaas.com/
-- link is valid only for an account_ref registered as sandbox; production
-- links keep the previous rule.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- 1. Registry and helpers stay out of every API role.
select ok((select relrowsecurity from pg_class where oid='private.eva_finance_asaas_sandbox_accounts'::regclass),
  'the sandbox account registry keeps RLS enabled');
select ok(not has_table_privilege('service_role','private.eva_finance_asaas_sandbox_accounts','select')
  and not has_table_privilege('service_role','private.eva_finance_asaas_sandbox_accounts','insert')
  and not has_table_privilege('authenticated','private.eva_finance_asaas_sandbox_accounts','select')
  and not has_table_privilege('anon','private.eva_finance_asaas_sandbox_accounts','select'),
  'no API role can read or register a sandbox account');
select ok(not has_function_privilege('service_role','private.eva_finance_asaas_payment_url_valid(text,text)','execute')
  and not has_function_privilege('authenticated','private.eva_finance_asaas_payment_url_valid(text,text)','execute')
  and not has_function_privilege('anon','private.eva_finance_asaas_payment_url_valid(text,text)','execute'),
  'the URL rule is not callable by API roles');
select ok((select not prosecdef from pg_proc where oid='private.eva_finance_asaas_payment_url_valid(text,text)'::regprocedure),
  'the URL rule is SECURITY INVOKER');
select ok(to_regprocedure('private.eva_finance_asaas_sandbox_patch(regprocedure,text,text)') is null,
  'the migration-only patch helper is gone');

-- 2. Production rule unchanged; sandbox host needs a registered account.
select ok(private.eva_finance_asaas_payment_url_valid('https://www.asaas.com/i/pay_1','any-account')
  and private.eva_finance_asaas_payment_url_valid('https://asaas.com/i/pay_1',null),
  'production links stay valid for any account');
select ok(not private.eva_finance_asaas_payment_url_valid('https://sandbox.asaas.com/i/pay_1','sbx-account'),
  'a sandbox link is invalid while no account is registered');
insert into private.eva_finance_asaas_sandbox_accounts(account_ref) values ('sbx-account');
select ok(private.eva_finance_asaas_payment_url_valid('https://sandbox.asaas.com/i/pay_1','sbx-account'),
  'a sandbox link is valid for the registered sandbox account');
select ok(not private.eva_finance_asaas_payment_url_valid('https://sandbox.asaas.com/i/pay_1','prod-account')
  and not private.eva_finance_asaas_payment_url_valid('https://sandbox.asaas.com/i/pay_1',null),
  'a sandbox link stays invalid for any other account');
select ok(not private.eva_finance_asaas_payment_url_valid('http://sandbox.asaas.com/i/pay_1','sbx-account')
  and not private.eva_finance_asaas_payment_url_valid('https://www.sandbox.asaas.com/i/pay_1','sbx-account')
  and not private.eva_finance_asaas_payment_url_valid('https://sandbox.asaas.com.evil.example/i','sbx-account')
  and not private.eva_finance_asaas_payment_url_valid('https://sandbox.asaas.com/i/pay_1#x','sbx-account')
  and not private.eva_finance_asaas_payment_url_valid('https://evil.example/i/pay_1','sbx-account')
  and not private.eva_finance_asaas_payment_url_valid(null,'sbx-account'),
  'scheme, host, fragment and empty links keep failing');

-- 3. The four RPCs use the shared rule and keep their security attributes.
select ok((select bool_and(pg_get_functiondef(p.oid) like '%private.eva_finance_asaas_payment_url_valid(%'
    and strpos(pg_get_functiondef(p.oid),'(www\.)?asaas\.com/')=0
    and p.prosecdef and p.proconfig=array['search_path=""'])
  from pg_proc p where p.oid in ('public.eva_patient_plan_checkout_command(uuid,text,jsonb)'::regprocedure,
    'public.eva_patient_plan_subscription_command(uuid,text,jsonb)'::regprocedure,
    'public.eva_finance_asaas_event_receive(uuid,text,jsonb)'::regprocedure,
    'public.eva_finance_contract_provider_charge_finish(uuid,uuid,text,jsonb,text)'::regprocedure)),
  'the four Asaas RPCs call the shared URL rule and stay empty-search-path definers');
select ok(has_function_privilege('service_role','public.eva_finance_asaas_event_receive(uuid,text,jsonb)','execute')
  and not has_function_privilege('authenticated','public.eva_finance_asaas_event_receive(uuid,text,jsonb)','execute')
  and has_function_privilege('service_role','public.eva_finance_contract_provider_charge_finish(uuid,uuid,text,jsonb,text)','execute')
  and not has_function_privilege('authenticated','public.eva_finance_contract_provider_charge_finish(uuid,uuid,text,jsonb,text)','execute'),
  'patched RPCs keep their grants');

create function pg_temp.receive_error(p_account text,p_url text) returns text language plpgsql as $$
begin
 perform public.eva_finance_asaas_event_receive('a1220000-0000-4000-8000-000000000001',p_account,
  jsonb_build_object('eventId','evt-sbx-'||p_account,'eventType','PAYMENT_CREATED','paymentId','pay-sbx',
   'paymentStatus','PENDING','grossAmountCents',3990,'netAmountCents',null,'externalReference',null,'paymentDate',null,
   'subscriptionId','sub-sbx','paymentUrl',p_url,'category','OBSERVE'));
 return null;
exception when others then return sqlerrm;
end; $$;
select set_config('request.jwt.claim.role','service_role',true);
select is(pg_temp.receive_error('prod-account','https://sandbox.asaas.com/i/pay-sbx'),
  'Invalid normalized Asaas subscription event',
  'the webhook inbox rejects a sandbox link for a non-sandbox account');
select isnt(pg_temp.receive_error('sbx-account','https://sandbox.asaas.com/i/pay-sbx'),
  'Invalid normalized Asaas subscription event',
  'the webhook inbox lets a sandbox link through for the sandbox account');

-- 4. Stored payment links: shape check plus the same account rule.
select ok((select count(*)=2 from pg_trigger t join pg_proc p on p.oid=t.tgfoid
  where p.oid='private.eva_finance_asaas_payment_url_guard()'::regprocedure and not t.tgisinternal
   and t.tgrelid in ('private.eva_patient_plan_subscription_periods'::regclass,'private.eva_finance_contract_provider_charges'::regclass)),
  'both payment-link tables run the account guard');
select ok((select count(*)=0 from pg_constraint where conname in
  ('eva_patient_plan_subscription_periods_payment_url_check','eva_finance_contract_provider_charges_payment_url_check'))
  and (select count(*)=2 from pg_constraint where conname in
  ('eva_patient_plan_subscription_periods_payment_url_shape','eva_finance_contract_provider_charges_payment_url_shape')),
  'the production-only CHECKs became shape checks');

create temp table sandbox_guard_probe(account_ref text, payment_url text);
create trigger sandbox_guard_probe before insert or update on sandbox_guard_probe
 for each row execute function private.eva_finance_asaas_payment_url_guard();
select lives_ok($$insert into sandbox_guard_probe values ('prod-account','https://www.asaas.com/i/p1'),
  ('sbx-account','https://sandbox.asaas.com/i/p2'),('prod-account',null)$$,
  'the guard accepts production links, registered sandbox links and no link');
select throws_ok($$insert into sandbox_guard_probe values ('prod-account','https://sandbox.asaas.com/i/p3')$$,
  '23514','asaas_payment_url_invalid','the guard rejects a sandbox link for a non-sandbox account');
select throws_ok($$update sandbox_guard_probe set account_ref='prod-account' where account_ref='sbx-account'$$,
  '23514','asaas_payment_url_invalid','the guard rejects moving a sandbox link to a non-sandbox account');

select * from finish();
rollback;
