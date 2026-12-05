-- Synthetic isolated full-schema test only. No provider calls, all rolled back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id,email) values
 ('12000000-0000-4000-8000-000000000001','legal-owner@example.invalid'),
 ('12000000-0000-4000-8000-000000000002','legal-other@example.invalid');
insert into public.profiles(id,active) values
 ('12000000-0000-4000-8000-000000000001',true),
 ('12000000-0000-4000-8000-000000000002',true)
on conflict(id) do update set active=excluded.active;
insert into public.user_roles(user_id,role)
values ('12000000-0000-4000-8000-000000000001','c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason)
values(true,'12000000-0000-4000-8000-000000000001','Synthetic legal identity owner')
on conflict(singleton) do update set user_id=excluded.user_id,active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('22000000-0000-4000-8000-000000000001','Legal identity fixture','legal-identity-fixture',true),
 ('22000000-0000-4000-8000-000000000002','Inactive legal identity fixture','legal-identity-inactive',false);

create function pg_temp.attest(
  p_actor uuid default '12000000-0000-4000-8000-000000000001',
  p_empresa uuid default '22000000-0000-4000-8000-000000000001',
  p_cnpj text default '67043320000108',
  p_name text default 'MOBIMEDICAL LTDA',
  p_expected_hash text default null,
  p_key text default 'legal-identity-owner-attest-0001',
  p_reason text default 'Owner attests tenant legal identity for governed finance readiness'
) returns jsonb language sql as $$
  select public.eva_finance_attest_tenant_legal_identity(
    p_empresa,p_actor,p_cnpj,p_name,p_expected_hash,p_key,p_reason
  );
$$;

select set_config('request.jwt.claims','{"role":"authenticated"}',true);
select extensions.throws_ok(
  $$select pg_temp.attest()$$,'42501','legal_identity_service_role_required',
  'browser/authenticated invocation is denied'
);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select extensions.throws_ok(
  $$select pg_temp.attest(p_actor=>'12000000-0000-4000-8000-000000000002')$$,
  '42501','legal_identity_owner_finance_authority_required',
  'service transport does not grant another actor owner finance authority'
);
update public.profiles set active=false where id='12000000-0000-4000-8000-000000000001';
select extensions.throws_ok(
  $$select pg_temp.attest()$$,'42501','legal_identity_owner_finance_authority_required',
  'inactive owner is denied'
);
update public.profiles set active=true where id='12000000-0000-4000-8000-000000000001';
select extensions.throws_ok(
  $$select pg_temp.attest(p_empresa=>'22000000-0000-4000-8000-000000000002')$$,
  '42501','legal_identity_company_inactive',
  'inactive company is denied'
);
select extensions.throws_ok(
  $$select pg_temp.attest(p_cnpj=>'67043320000109')$$,'22023','legal_identity_invalid_request',
  'invalid CNPJ checksum is denied'
);
select extensions.throws_ok(
  $$select pg_temp.attest(p_cnpj=>'00000000000000')$$,'22023','legal_identity_invalid_request',
  'repeated-zero CNPJ is denied'
);

create temp table effects_before as select
  (select count(*) from public.eva_finance_payments) payments,
  (select count(*) from public.eva_clinic_entitlements) entitlements;
create temp table attestation_result as select pg_temp.attest() receipt;
select extensions.is(
  (select receipt->>'source' from attestation_result),'OWNER_ATTESTATION',
  'receipt records owner attestation rather than an external receipt'
);
select extensions.is(
  (select source from public.eva_finance_tenant_legal_identities
    where empresa_id='22000000-0000-4000-8000-000000000001'),
  'OWNER_ATTESTATION','tenant legal identity records the attestation source'
);
select extensions.ok(
  (select verified_at is not null and verified_by='12000000-0000-4000-8000-000000000001'
    from public.eva_finance_tenant_legal_identities where empresa_id='22000000-0000-4000-8000-000000000001'),
  'verification is attributed to the resolved owner profile'
);
select extensions.ok(
  (select receipt->>'commandId' = command.id::text and command.payload->>'source'='OWNER_ATTESTATION'
    from attestation_result result join public.eva_commands command on command.id=(result.receipt->>'commandId')::uuid),
  'command receipt is persisted with exact attestation source'
);
select extensions.ok(
  exists(select 1 from public.eva_event_ledger event
    where event.event_type='FINANCE_TENANT_LEGAL_IDENTITY_OWNER_ATTESTED'
      and event.causation_id=(select (receipt->>'commandId')::uuid from attestation_result)),
  'event receipt is causally linked to the command'
);
select extensions.ok(
  (select payments=(select count(*) from public.eva_finance_payments)
       and entitlements=(select count(*) from public.eva_clinic_entitlements) from effects_before),
  'attestation creates no payment or benefit'
);
select extensions.is(
  (pg_temp.attest()->>'replayed')::boolean,true,
  'exact payload replay is idempotent'
);
select extensions.is(
  (select count(*)::integer from public.eva_commands
    where command_type='finance.tenant-legal-identity.owner-attest'),
  1,'replay creates no duplicate command'
);
select extensions.throws_ok(
  $$select pg_temp.attest(p_name=>'MOBIMEDICAL LTDA ALTERADA')$$,
  '23505','legal_identity_idempotency_conflict',
  'changed payload cannot reuse the idempotency key'
);
select extensions.throws_ok(
  $$select pg_temp.attest(p_key=>'legal-identity-owner-attest-0002')$$,
  '23505','legal_identity_version_conflict',
  'existing identity requires the exact current version hash'
);
create temp table current_identity_hash as
select encode(extensions.digest(to_jsonb(identity)::text,'sha256'),'hex') hash
from public.eva_finance_tenant_legal_identities identity
where empresa_id='22000000-0000-4000-8000-000000000001';
select extensions.lives_ok(
  $$select pg_temp.attest(
    p_expected_hash=>(select hash from current_identity_hash),
    p_key=>'legal-identity-owner-attest-0002'
  )$$,
  'current identity hash permits the explicitly versioned re-attestation'
);
select extensions.throws_ok(
  $$update public.eva_commands set payload='{}'::jsonb
      where command_type='finance.tenant-legal-identity.owner-attest'$$,
  '42501','legal_identity_attestation_evidence_immutable',
  'command receipt is immutable'
);
select extensions.throws_ok(
  $$delete from public.eva_event_ledger
      where event_type='FINANCE_TENANT_LEGAL_IDENTITY_OWNER_ATTESTED'$$,
  '42501','legal_identity_attestation_evidence_immutable',
  'event receipt is immutable'
);
select extensions.ok(
  not has_function_privilege('anon',
    'public.eva_finance_attest_tenant_legal_identity(uuid,uuid,text,text,text,text,text)','EXECUTE')
  and not has_function_privilege('authenticated',
    'public.eva_finance_attest_tenant_legal_identity(uuid,uuid,text,text,text,text,text)','EXECUTE'),
  'only service_role can execute the attestation command'
);
select * from extensions.finish();
rollback;
