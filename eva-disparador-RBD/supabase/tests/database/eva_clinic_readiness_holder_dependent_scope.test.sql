-- Synthetic tenant-isolation proof. It deliberately creates no company
-- membership for the holder: household authority must come only from the
-- active Auth↔CLIENT link, relationship and beneficiary entitlement.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email, email_confirmed_at) values
  ('f1000000-0000-4000-8000-000000000001', 'holder-readiness@example.invalid', now()),
  ('f1000000-0000-4000-8000-000000000002', 'dependent-readiness@example.invalid', now()),
  ('f1000000-0000-4000-8000-000000000003', 'staff-readiness@example.invalid', now())
on conflict(id) do nothing;
insert into public.profiles(id, active) values
  ('f1000000-0000-4000-8000-000000000001', true),
  ('f1000000-0000-4000-8000-000000000002', true),
  ('f1000000-0000-4000-8000-000000000003', true)
on conflict(id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('f2000000-0000-4000-8000-000000000001', 'Readiness holder scope', 'readiness-holder-scope', true),
  ('f2000000-0000-4000-8000-000000000002', 'Readiness foreign scope', 'readiness-foreign-scope', true)
on conflict(id) do update set active = true;
insert into public.eva_products(id, code, name, status)
values ('f3000000-0000-4000-8000-000000000001', 'MOBIMEDICAL', 'MobiMedical', 'active')
on conflict(code) do update set status = 'active';
insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('f4000000-0000-4000-8000-000000000001', 'Readiness holder pipeline', 'f1000000-0000-4000-8000-000000000001', 'f2000000-0000-4000-8000-000000000001'),
  ('f4000000-0000-4000-8000-000000000002', 'Readiness foreign pipeline', 'f1000000-0000-4000-8000-000000000001', 'f2000000-0000-4000-8000-000000000002')
on conflict(id) do update set empresa_id = excluded.empresa_id;
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  ('f5000000-0000-4000-8000-000000000001', 'f4000000-0000-4000-8000-000000000001', 'Readiness holder stage', 'f2000000-0000-4000-8000-000000000001'),
  ('f5000000-0000-4000-8000-000000000002', 'f4000000-0000-4000-8000-000000000002', 'Readiness foreign stage', 'f2000000-0000-4000-8000-000000000002')
on conflict(id) do update set empresa_id = excluded.empresa_id;
insert into public.crm_leads(id, pipeline_id, stage_id, contact_name, empresa_id) values
  ('f6000000-0000-4000-8000-000000000001', 'f4000000-0000-4000-8000-000000000001', 'f5000000-0000-4000-8000-000000000001', 'Readiness holder', 'f2000000-0000-4000-8000-000000000001'),
  ('f6000000-0000-4000-8000-000000000002', 'f4000000-0000-4000-8000-000000000001', 'f5000000-0000-4000-8000-000000000001', 'Readiness dependent one', 'f2000000-0000-4000-8000-000000000001'),
  ('f6000000-0000-4000-8000-000000000003', 'f4000000-0000-4000-8000-000000000001', 'f5000000-0000-4000-8000-000000000001', 'Readiness dependent two', 'f2000000-0000-4000-8000-000000000001'),
  ('f6000000-0000-4000-8000-000000000004', 'f4000000-0000-4000-8000-000000000002', 'f5000000-0000-4000-8000-000000000002', 'Readiness foreign beneficiary', 'f2000000-0000-4000-8000-000000000002'),
  ('f6000000-0000-4000-8000-000000000005', 'f4000000-0000-4000-8000-000000000001', 'f5000000-0000-4000-8000-000000000001', 'Readiness unrelated beneficiary', 'f2000000-0000-4000-8000-000000000001')
on conflict(id) do update set empresa_id = excluded.empresa_id;
insert into public.eva_client_auth_links(empresa_id, client_id, user_id, status) values
  ('f2000000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 'ACTIVE'),
  ('f2000000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000002', 'f1000000-0000-4000-8000-000000000002', 'ACTIVE')
on conflict(empresa_id, client_id) do update set user_id = excluded.user_id, status = 'ACTIVE';
insert into public.eva_client_relationships(
  empresa_id, product_id, responsible_client_id, beneficiary_client_id, relationship_type, status
) values
  ('f2000000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'f6000000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000002', 'DEPENDENT', 'ACTIVE'),
  ('f2000000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'f6000000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000003', 'DEPENDENT', 'ACTIVE');
insert into public.eva_clinic_entitlements(
  empresa_id, product_id, client_id, entitlement_type, status, remaining_uses
) values
  ('f2000000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'f6000000-0000-4000-8000-000000000002', 'PA', 'ACTIVE', 1),
  ('f2000000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'f6000000-0000-4000-8000-000000000003', 'PA', 'ACTIVE', 1);

select set_config('request.jwt.claim.sub', 'f1000000-0000-4000-8000-000000000001', true);
select set_config('request.jwt.claim.role', 'authenticated', true);
set local role authenticated;
select extensions.is(
  (public.eva_clinic_patient_readiness(
    'f2000000-0000-4000-8000-000000000001',
    (select id from public.eva_products where code = 'MOBIMEDICAL'),
    'f6000000-0000-4000-8000-000000000003'
  ) ->> 'authLinked')::boolean,
  true,
  'nonmember holder uses own active link to read a linked dependent readiness'
);
select extensions.is(
  public.eva_client_health_snapshot(
    'f2000000-0000-4000-8000-000000000001',
    (select id from public.eva_products where code = 'MOBIMEDICAL'),
    'f6000000-0000-4000-8000-000000000003'
  ) ->> 'beneficiaryClientId',
  'f6000000-0000-4000-8000-000000000003',
  'same holder-dependant scope is accepted by the health snapshot'
);
select extensions.throws_ok(
  $$select public.eva_clinic_patient_readiness('f2000000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'f6000000-0000-4000-8000-000000000004')$$,
  '42501', 'Clinical access denied', 'foreign-tenant beneficiary is denied'
);
select extensions.throws_ok(
  $$select public.eva_clinic_patient_readiness('f2000000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'f6000000-0000-4000-8000-000000000005')$$,
  '42501', 'Clinical access denied', 'unrelated same-tenant beneficiary is denied'
);
reset role;
update public.eva_client_relationships
set status = 'SUSPENDED'
where empresa_id = 'f2000000-0000-4000-8000-000000000001'
  and responsible_client_id = 'f6000000-0000-4000-8000-000000000001'
  and beneficiary_client_id = 'f6000000-0000-4000-8000-000000000003';
set local role authenticated;
select extensions.throws_ok(
  $$select public.eva_clinic_patient_readiness('f2000000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'f6000000-0000-4000-8000-000000000003')$$,
  '42501', 'Clinical access denied', 'suspended household relationship is denied'
);
reset role;
update public.eva_client_relationships
set status = 'ACTIVE', valid_from = now() - interval '2 days', valid_until = now() - interval '1 day'
where empresa_id = 'f2000000-0000-4000-8000-000000000001'
  and responsible_client_id = 'f6000000-0000-4000-8000-000000000001'
  and beneficiary_client_id = 'f6000000-0000-4000-8000-000000000003';
set local role authenticated;
select extensions.throws_ok(
  $$select public.eva_clinic_patient_readiness('f2000000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'f6000000-0000-4000-8000-000000000003')$$,
  '42501', 'Clinical access denied', 'expired household relationship is denied'
);

reset role;
select set_config('request.jwt.claim.sub', 'f1000000-0000-4000-8000-000000000002', true);
select set_config('request.jwt.claim.role', 'authenticated', true);
set local role authenticated;
select extensions.is(
  (public.eva_clinic_patient_readiness(
    'f2000000-0000-4000-8000-000000000001',
    (select id from public.eva_products where code = 'MOBIMEDICAL'),
    null
  ) ->> 'authLinked')::boolean,
  true,
  'dependent reads only their own readiness through their own link'
);
select extensions.throws_ok(
  $$select public.eva_clinic_patient_readiness('f2000000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'f6000000-0000-4000-8000-000000000001')$$,
  '42501', 'Clinical access denied', 'dependent cannot select the holder'
);
select extensions.throws_ok(
  $$select public.eva_clinic_patient_readiness('f2000000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'f6000000-0000-4000-8000-000000000003')$$,
  '42501', 'Clinical access denied', 'dependent cannot select a sibling'
);
reset role;

insert into public.crm_empresa_members(empresa_id, user_id, role, active)
values ('f2000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000003', 'admin', true)
on conflict(empresa_id, user_id) do update set active = true;
insert into private.eva_user_capability_overrides(empresa_id, user_id, capability, effect, reason)
values ('f2000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000003', 'org.manage', 'grant', 'Readiness authorized staff fixture')
on conflict(empresa_id, user_id, capability) do update set effect = excluded.effect, reason = excluded.reason;
select set_config('request.jwt.claim.sub', 'f1000000-0000-4000-8000-000000000003', true);
select set_config('request.jwt.claim.role', 'authenticated', true);
set local role authenticated;
select extensions.is(
  public.eva_clinic_patient_readiness(
    'f2000000-0000-4000-8000-000000000001',
    (select id from public.eva_products where code = 'MOBIMEDICAL'),
    'f6000000-0000-4000-8000-000000000002'
  ) ->> 'status',
  'AUTH_LINK_REQUIRED',
  'authorized staff without a client link remains in the neutral auth-link state'
);
reset role;

select * from extensions.finish();
rollback;
