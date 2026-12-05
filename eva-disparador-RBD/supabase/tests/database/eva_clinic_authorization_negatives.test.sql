begin;

create extension if not exists pgtap with schema extensions;

select plan(29);

-- This fixture deliberately uses two companies, two products, a payer, a
-- dependent and an unrelated authenticated actor.  It exercises the public
-- portal entrypoints as `authenticated`, rather than inferring isolation from
-- grants or from a static contract.
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('a1570000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'clinic-proof-payer@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('a1570000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'clinic-proof-outsider@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
values
  ('a1570000-0000-0000-0000-000000000001', 'Clinic proof payer', 'clinic-proof-payer@example.test', true),
  ('a1570000-0000-0000-0000-000000000002', 'Clinic proof outsider', 'clinic-proof-outsider@example.test', true)
on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug, active)
values
  ('a2570000-0000-0000-0000-000000000001', 'Clinic proof company A', 'clinic-proof-company-a', true),
  ('a2570000-0000-0000-0000-000000000002', 'Clinic proof company B', 'clinic-proof-company-b', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values
  ('a2570000-0000-0000-0000-000000000001', 'a1570000-0000-0000-0000-000000000001', 'operator', '{}'::jsonb, true),
  ('a2570000-0000-0000-0000-000000000002', 'a1570000-0000-0000-0000-000000000002', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;

insert into public.pipelines (id, name, owner_id, position, empresa_id)
values (
  'a4570000-0000-0000-0000-000000000010',
  'Clinic canonical CLIENT proof pipeline',
  'a1570000-0000-0000-0000-000000000001',
  1,
  'a2570000-0000-0000-0000-000000000001'
)
on conflict (id) do update set empresa_id = excluded.empresa_id;

insert into public.pipeline_stages (id, pipeline_id, name, position, empresa_id)
values (
  'a4570000-0000-0000-0000-000000000011',
  'a4570000-0000-0000-0000-000000000010',
  'Clinic canonical CLIENT proof stage',
  1,
  'a2570000-0000-0000-0000-000000000001'
)
on conflict (id) do update set empresa_id = excluded.empresa_id;

insert into public.crm_leads (id, pipeline_id, stage_id, contact_name, empresa_id)
values
  ('a5570000-0000-0000-0000-000000000001', 'a4570000-0000-0000-0000-000000000010', 'a4570000-0000-0000-0000-000000000011', 'Clinic proof payer canonical CLIENT', 'a2570000-0000-0000-0000-000000000001'),
  ('a5570000-0000-0000-0000-000000000002', 'a4570000-0000-0000-0000-000000000010', 'a4570000-0000-0000-0000-000000000011', 'Clinic proof dependent canonical CLIENT', 'a2570000-0000-0000-0000-000000000001')
on conflict (id) do update set empresa_id = excluded.empresa_id;

insert into private.eva_user_capability_overrides (empresa_id, user_id, capability, effect, reason)
values
  ('a2570000-0000-0000-0000-000000000001', 'a1570000-0000-0000-0000-000000000001', 'org.read', 'grant', 'Clinic negative proof fixture')
on conflict (empresa_id, user_id, capability) do update set effect = excluded.effect, reason = excluded.reason;

insert into public.eva_products (id, code, name, status, launch_mode)
values ('a3570000-0000-0000-0000-000000000002', 'CLINIC-OTHER-PROOF', 'Clinic other product proof', 'active', 'internal')
on conflict (id) do update set status = 'active';

-- Seeded directly as the test owner; authenticated callers below only use the
-- governed request entrypoint or read paths.
insert into public.eva_client_auth_links (id, empresa_id, client_id, user_id, status)
values ('a4570000-0000-0000-0000-000000000001', 'a2570000-0000-0000-0000-000000000001', 'a5570000-0000-0000-0000-000000000001', 'a1570000-0000-0000-0000-000000000001', 'ACTIVE')
on conflict (empresa_id, client_id) do update set user_id = excluded.user_id, status = 'ACTIVE';

insert into public.eva_client_relationships (id, empresa_id, product_id, responsible_client_id, beneficiary_client_id, relationship_type, status)
values ('a4570000-0000-0000-0000-000000000002', 'a2570000-0000-0000-0000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'a5570000-0000-0000-0000-000000000001', 'a5570000-0000-0000-0000-000000000002', 'DEPENDENT', 'ACTIVE')
on conflict (id) do update set status = 'ACTIVE', valid_until = null;

insert into public.eva_clinic_entitlements (id, empresa_id, product_id, client_id, entitlement_type, status, remaining_uses)
values ('a4570000-0000-0000-0000-000000000003', 'a2570000-0000-0000-0000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'a5570000-0000-0000-0000-000000000002', 'PA_24_7', 'ACTIVE', 1)
on conflict (id) do update set status = 'ACTIVE', remaining_uses = 1, valid_until = null;

select set_config('request.jwt.claims', '{"sub":"a1570000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;

select is(
  (public.eva_clinic_appointment_request('a2570000-0000-0000-0000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'a5570000-0000-0000-0000-000000000002', 'psychology', date '2026-09-01', '10:00', null, 'clinic-proof-idempotency') ->> 'externalEffects')::boolean,
  false,
  'authorized payer creates a governed clinic request with external effects off'
);
select is((select count(*)::integer from public.eva_client_auth_links where empresa_id = 'a2570000-0000-0000-0000-000000000001' and user_id = 'a1570000-0000-0000-0000-000000000001' and client_id = 'a5570000-0000-0000-0000-000000000001' and status = 'ACTIVE'), 1, '[HIGH_RISK:clinic_patient_is_client_no_parallel_identity][HIGH_RISK:clinic_portal_same_supabase_identity] authenticated Supabase portal identity resolves to the canonical CLIENT link');
reset role;
select is((select count(*)::integer from public.eva_client_relationships relationship join public.crm_leads dependent on dependent.id = relationship.beneficiary_client_id and dependent.empresa_id = relationship.empresa_id where relationship.empresa_id = 'a2570000-0000-0000-0000-000000000001' and relationship.product_id = (select id from public.eva_products where code = 'MOBIMEDICAL') and relationship.responsible_client_id = 'a5570000-0000-0000-0000-000000000001' and relationship.beneficiary_client_id = 'a5570000-0000-0000-0000-000000000002' and relationship.relationship_type = 'DEPENDENT' and relationship.status = 'ACTIVE'), 1, '[HIGH_RISK:clinic_payer_relationship_explicit][HIGH_RISK:clinic_dependent_is_client] dependent resolves to the tenant-scoped canonical CRM CLIENT identity');
select is((select count(*)::integer from public.eva_client_auth_links where empresa_id = 'a2570000-0000-0000-0000-000000000001' and client_id = 'a5570000-0000-0000-0000-000000000002'), 0, '[HIGH_RISK:clinic_dependent_without_own_login_supported] dependent access does not require a parallel auth identity');
select set_config('request.jwt.claims', '{"sub":"a1570000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(
  (public.eva_clinic_appointment_request('a2570000-0000-0000-0000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'a5570000-0000-0000-0000-000000000002', 'psychology', date '2026-09-01', '10:00', null, 'clinic-proof-idempotency') ->> 'replayed')::boolean,
  true,
  '[HIGH_RISK:clinic_appointments_idempotent_reconciled] same logical consultation is idempotently replayed'
);
select is(
  (select count(*)::integer from public.eva_clinic_appointment_requests where empresa_id = 'a2570000-0000-0000-0000-000000000001' and idempotency_key = 'clinic-proof-idempotency'),
  1,
  '[HIGH_RISK:clinic_appointments_idempotent_reconciled] idempotent replay leaves one logical consultation request'
);
select is(
  (select status from public.eva_clinic_appointment_requests where empresa_id = 'a2570000-0000-0000-0000-000000000001' and idempotency_key = 'clinic-proof-idempotency'),
  'AWAITING_PROVIDER_RECHECK',
  '[HIGH_RISK:clinic_appointments_idempotent_reconciled] request is not provider-committed before availability reconciliation'
);
select is(
  public.eva_client_health_snapshot('a2570000-0000-0000-0000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'a5570000-0000-0000-0000-000000000002') ->> 'clinicalDataBoundary',
  'MINIMUM_OPERATIONAL_ONLY',
  '[HIGH_RISK:clinic_clinical_data_excluded_from_commercial_scoring] authorized portal snapshot declares the minimum operational clinical boundary'
);
select is(
  jsonb_array_length(public.eva_client_health_snapshot('a2570000-0000-0000-0000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'a5570000-0000-0000-0000-000000000002') -> 'appointmentRequests'),
  1,
  'authorized portal snapshot returns the single governed request for its beneficiary'
);
select throws_ok(
  $$select public.eva_clinic_appointment_request('a2570000-0000-0000-0000-000000000001', 'a3570000-0000-0000-0000-000000000002', 'a5570000-0000-0000-0000-000000000002', 'psychology', date '2026-09-02', '10:00', null, 'clinic-proof-cross-product')$$,
  '42501', 'Beneficiary operation denied', '[HIGH_RISK:clinic_cross_client_company_product_capability_denied] same client relationship cannot cross into a product without entitlement'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"a1570000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_clinic_appointment_request('a2570000-0000-0000-0000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'a5570000-0000-0000-0000-000000000002', 'psychology', date '2026-09-03', '10:00', null, 'clinic-proof-cross-company')$$,
  '42501', 'Beneficiary operation denied', '[HIGH_RISK:clinic_cross_client_company_product_capability_denied] member of another company cannot operate a company A beneficiary'
);
reset role;

select throws_ok(
  $$insert into public.eva_client_relationships(empresa_id, product_id, responsible_client_id, beneficiary_client_id, relationship_type, status) values ('a2570000-0000-0000-0000-000000000002', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'a5570000-0000-0000-0000-000000000001', 'a5570000-0000-0000-0000-000000000002', 'DEPENDENT', 'ACTIVE')$$,
  '23503',
  NULL,
  '[HIGH_RISK:clinic_dependent_is_client] a canonical CLIENT identifier cannot be attached to another company relationship'
);

update public.eva_client_relationships set status = 'SUSPENDED'
where id = 'a4570000-0000-0000-0000-000000000002';
select set_config('request.jwt.claims', '{"sub":"a1570000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_clinic_appointment_request('a2570000-0000-0000-0000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'a5570000-0000-0000-0000-000000000002', 'psychology', date '2026-09-04', '10:00', null, 'clinic-proof-inactive-relationship')$$,
  '42501', 'Beneficiary operation denied', '[HIGH_RISK:clinic_beneficiary_switch_requires_authorized_relationship] inactive payer relationship cannot switch beneficiary'
);
reset role;

update public.eva_client_relationships set status = 'ACTIVE'
where id = 'a4570000-0000-0000-0000-000000000002';
update public.eva_clinic_entitlements set status = 'SUSPENDED'
where id = 'a4570000-0000-0000-0000-000000000003';
select set_config('request.jwt.claims', '{"sub":"a1570000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_clinic_appointment_request('a2570000-0000-0000-0000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'a5570000-0000-0000-0000-000000000002', 'psychology', date '2026-09-05', '10:00', null, 'clinic-proof-inactive-entitlement')$$,
  '42501', 'Beneficiary operation denied', 'active relationship without active product entitlement fails closed'
);
reset role;

update public.eva_clinic_entitlements set status = 'ACTIVE'
where id = 'a4570000-0000-0000-0000-000000000003';
insert into private.eva_user_capability_overrides (empresa_id, user_id, capability, effect, reason)
values ('a2570000-0000-0000-0000-000000000001', 'a1570000-0000-0000-0000-000000000001', 'org.read', 'deny', 'Clinic capability-negative proof fixture')
on conflict (empresa_id, user_id, capability) do update set effect = excluded.effect, reason = excluded.reason;
select set_config('request.jwt.claims', '{"sub":"a1570000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_clinic_appointment_request('a2570000-0000-0000-0000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'a5570000-0000-0000-0000-000000000002', 'psychology', date '2026-09-06', '10:00', null, 'clinic-proof-capability')$$,
  '42501', 'Missing EVA capability: org.read', '[HIGH_RISK:clinic_cross_client_company_product_capability_denied] relationship and entitlement do not bypass the required EVA capability'
);
select throws_ok(
  $$insert into public.eva_clinic_appointment_requests(empresa_id, product_id, beneficiary_client_id, requested_specialty, requested_date, requested_time, logical_key, idempotency_key) values ('a2570000-0000-0000-0000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'a5570000-0000-0000-0000-000000000002', 'psychology', date '2026-09-06', '11:00', 'browser-bypass', 'browser-bypass')$$,
  '42501', NULL, '[HIGH_RISK:clinic_provider_no_frontend_direct_call_or_secret] browser role cannot bypass the governed appointment request entrypoint'
);
reset role;

select is((select count(*)::integer from public.eva_clinic_appointment_requests where idempotency_key in ('clinic-proof-cross-product','clinic-proof-cross-company','clinic-proof-inactive-relationship','clinic-proof-inactive-entitlement','clinic-proof-capability','browser-bypass')), 0, 'every denied clinic path leaves no appointment request');
select ok(not has_table_privilege('authenticated', 'public.eva_clinic_provider_bindings', 'INSERT'), '[HIGH_RISK:clinic_provider_no_frontend_direct_call_or_secret] browser cannot write provider bindings directly');
select ok(not has_function_privilege('authenticated', 'public.eva_clinic_provider_reconcile(uuid,text,text,uuid,text)', 'EXECUTE'), '[HIGH_RISK:clinic_provider_no_frontend_direct_call_or_secret] browser cannot reconcile a provider request directly');
select ok(not has_table_privilege('authenticated', 'public.eva_event_ledger', 'INSERT'), '[HIGH_RISK:clinic_clinical_data_excluded_from_commercial_scoring] browser cannot inject commercial or clinical events into the general event ledger');
select ok(not has_table_privilege('authenticated', 'private.eva_user_capability_overrides', 'SELECT'), 'browser cannot inspect private capability overrides');
select ok((select count(*) = 0 from information_schema.columns where table_schema = 'public' and table_name = 'eva_clinic_appointment_requests' and column_name ilike any (array['%cpf%','%token%','%magic%'])), 'appointment persistence exposes neither CPF nor provider or magic-link secrets');
select ok(not has_schema_privilege('authenticated', 'private', 'USAGE'), 'authenticated receives no private schema usage despite the nested helper execute grant');

-- HIGH-RISK direct rule-level negatives. These are local schema/contract
-- assertions only: no provider call and no production mutation.
select ok(
  not exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name in ('eva_clinic_provider_bindings','eva_clinic_appointment_requests')
      and column_name ilike any (array['%magic_link%','%magic_token%','%access_token%'])
  ),
  '[HIGH_RISK_GAP_TEST:clinic_magic_link_ephemeral_scoped_not_persisted] no public table persists a magic-link token'
);
-- 20261031232900: the only exception is the patient ending an open PA through the
-- provider's documented cancel-emergency-consultation endpoint. Those two RPCs only
-- serve the Edge (service_role) and close a session only through the existing
-- terminal receipt after the provider answer; any other cancel/reschedule is new.
-- 20261031232910 adds the same pair for staff with clinic.pa.cancel (CRM), plus
-- eva_clinic_emergency_staff_cancel_authorize, which only checks the staff authority
-- under the user's JWT and returns the scope (no cancel, no patient data).
select ok(
  not exists (
    select 1 from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname ilike any (array['%clinic%cancel%','%clinic%resched%'])
      and p.proname not in ('eva_clinic_emergency_session_cancel_target','eva_clinic_emergency_session_cancel_close',
        'eva_clinic_emergency_session_staff_cancel_target','eva_clinic_emergency_session_staff_cancel_close',
        'eva_clinic_emergency_staff_cancel_authorize',
        -- 20261106160000: cancelamento local do pacote de sessões; não cancela na LSX
        -- (abre pendência clinic_session_lsx_cancel_required, crédito só volta na conciliação).
        'eva_clinic_session_cancel')
  ),
  '[HIGH_RISK_GAP_TEST:clinic_cancel_reschedule_not_invented_without_provider_proof] no public cancel/reschedule command exists without provider proof'
);
select ok(
  not exists (
    select 1 from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    cross join unnest(array['anon','authenticated']) r(role_name)
    where n.nspname = 'public'
      and p.proname in ('eva_clinic_emergency_session_cancel_target','eva_clinic_emergency_session_cancel_close',
        'eva_clinic_emergency_session_staff_cancel_target','eva_clinic_emergency_session_staff_cancel_close')
      and has_function_privilege(r.role_name, p.oid, 'EXECUTE')
  ),
  '[HIGH_RISK_GAP_TEST:clinic_cancel_reschedule_not_invented_without_provider_proof] the provider-backed PA cancel RPCs are service_role only'
);
select ok(
  not has_function_privilege('anon', 'public.eva_clinic_emergency_staff_cancel_authorize(uuid,uuid)', 'EXECUTE')
  and (select prosecdef and proconfig @> array['search_path=""'] from pg_proc
       where oid = 'public.eva_clinic_emergency_staff_cancel_authorize(uuid,uuid)'::regprocedure),
  '[HIGH_RISK_GAP_TEST:clinic_cancel_reschedule_not_invented_without_provider_proof] the staff authorize RPC is closed to anon and pinned to an empty search_path'
);
select ok(
  not exists (
    select 1 from pg_constraint c
    where c.conrelid = 'public.eva_clinic_appointment_requests'::regclass
      -- CANCELLED só no status_check, para o cancelamento local do pacote (20261106160000);
      -- RESCHEDULED segue vetado em qualquer constraint.
      and (pg_get_constraintdef(c.oid) ilike '%RESCHEDULED%'
        or (c.conname <> 'eva_clinic_appointment_requests_status_check'
          and pg_get_constraintdef(c.oid) ilike '%CANCELLED%'))
  ),
  '[HIGH_RISK_GAP_TEST:clinic_cancel_reschedule_not_invented_without_provider_proof] appointment state contract has no invented cancel/reschedule terminal state'
);
select ok(
  not exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name in ('eva_clinic_provider_bindings','eva_clinic_appointment_requests')
      and column_name ilike any (array['%magic%','%token%'])
  ),
  '[HIGH_RISK_GAP_TEST:clinic_magic_link_ephemeral_scoped_not_persisted] clinic provider/request tables contain no raw magic-link or token field'
);

select * from finish();
rollback;
