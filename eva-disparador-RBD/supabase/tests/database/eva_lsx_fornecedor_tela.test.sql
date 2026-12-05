-- Synthetic test of LSX como fornecedor (migration 20261028540000). No provider is called;
-- every row is fixture data and rolls back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('e8540000-0000-4000-8000-000000000001', 'lsx-owner@example.invalid'),
  ('e8540000-0000-4000-8000-000000000002', 'lsx-manager@example.invalid'),
  ('e8540000-0000-4000-8000-000000000003', 'lsx-outsider@example.invalid');
insert into public.profiles(id, active) values
  ('e8540000-0000-4000-8000-000000000001', true),
  ('e8540000-0000-4000-8000-000000000002', true),
  ('e8540000-0000-4000-8000-000000000003', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('e8540000-0000-4000-8000-000000000001', 'c_level');
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'e8540000-0000-4000-8000-000000000001', 'Synthetic lsx owner');
insert into public.crm_empresas(id, name, slug) values
  ('e8540000-0000-4000-8000-000000000010', 'LSX fixture', 'lsx-fixture');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e8540000-0000-4000-8000-000000000010', 'e8540000-0000-4000-8000-000000000001', 'admin', true),
  ('e8540000-0000-4000-8000-000000000010', 'e8540000-0000-4000-8000-000000000002', 'admin', true);

create function pg_temp.expect_error(p_sql text, p_message text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    if sqlerrm not like '%' || p_message || '%' then raise; end if;
    return extensions.pass('Denied: ' || p_message);
  end;
  raise exception 'Expected denial did not occur: %', p_message;
end; $$;
create function pg_temp.act_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  select set_config('request.jwt.claim.sub', p_user::text, true);
  select set_config('request.jwt.claim.role', 'authenticated', true);
$$;

-- Grants: the browser reaches only the two screen RPCs; the catalog stays private.
select ok(not has_function_privilege('anon', 'public.eva_lsx_supplier_status(uuid)', 'EXECUTE'), 'anon cannot read the status');
select ok(has_function_privilege('authenticated', 'public.eva_lsx_supplier_status(uuid)', 'EXECUTE'), 'signed-in users reach the status');
select ok(not has_function_privilege('anon', 'public.eva_lsx_supplier_set_flag(uuid,text,boolean,text)', 'EXECUTE'), 'anon cannot switch a routine');
select ok(not has_function_privilege('authenticated', 'private.eva_lsx_supplier_flag_catalog()', 'EXECUTE'), 'the catalog is not reachable from the browser');

-- Fixture: one failed import run (the only failure source that does not need a patient).
insert into public.eva_products(id, code, name, status)
values ('e8540000-0000-4000-8000-0000000000a1', 'MOBIMEDICAL', 'MobiMedical fixture', 'active')
on conflict (code) do nothing;
insert into private.eva_clinic_lsx_import_runs(empresa_id, product_id, mode, status, next_page, error_code, finished_at)
select 'e8540000-0000-4000-8000-000000000010', p.id, 'DRY_RUN', 'FAILED', 1, 'lsx_unavailable', now()
  from public.eva_products p where p.code = 'MOBIMEDICAL';

-- Access: outsider refused, manager reads, only the Diretoria switches.
select pg_temp.act_as('e8540000-0000-4000-8000-000000000003');
select pg_temp.expect_error($$select public.eva_lsx_supplier_status('e8540000-0000-4000-8000-000000000010')$$,
  'lsx_supplier_forbidden');

select pg_temp.act_as('e8540000-0000-4000-8000-000000000002');
select is(public.eva_lsx_supplier_status('e8540000-0000-4000-8000-000000000010')->>'diretoria', 'false',
  'a manager is not Diretoria');
select is(jsonb_array_length(public.eva_lsx_supplier_status('e8540000-0000-4000-8000-000000000010')->'routines'), 7,
  'seven routines on the card');
select pg_temp.expect_error($$select public.eva_lsx_supplier_set_flag('e8540000-0000-4000-8000-000000000010',
  'eva.lsx_status_autoapply', true, 'Ligar a sincronização')$$, 'ads_integrations_diretoria_required');

select pg_temp.act_as('e8540000-0000-4000-8000-000000000001');
select is(public.eva_lsx_supplier_status('e8540000-0000-4000-8000-000000000010')->>'diretoria', 'true',
  'the owner is Diretoria');
select is(public.eva_lsx_supplier_status('e8540000-0000-4000-8000-000000000010')#>>'{lives,bound}', '0',
  'no bound patients in the fixture');
select is(public.eva_lsx_supplier_status('e8540000-0000-4000-8000-000000000010')#>>'{cost,coveredLives}', '0',
  'no covered lives in the fixture');
select ok(public.eva_lsx_supplier_status('e8540000-0000-4000-8000-000000000010')#>'{cost,tier}' = 'null'::jsonb,
  'no approved tier: no estimate');
select is(public.eva_lsx_supplier_status('e8540000-0000-4000-8000-000000000010')->'failures'->0->>'code', 'lsx_unavailable',
  'the failed run shows by its fixed code');
select is((select count(*)::integer from jsonb_object_keys(
  public.eva_lsx_supplier_status('e8540000-0000-4000-8000-000000000010')->'failures'->0)), 3,
  'a failure carries only source, code and time');
select is((select (r->>'openFailures')::integer
             from jsonb_array_elements(public.eva_lsx_supplier_status('e8540000-0000-4000-8000-000000000010')->'routines') r
            where r->>'key' = 'patient_import'), 1, 'the import routine counts its open failure');
select is(public.eva_lsx_supplier_status('e8540000-0000-4000-8000-000000000010')->>'externalEffects', 'false',
  'reading never touches the LSX');

-- Switch: reason required, flags outside the catalog refused, config kept, audit and ledger written.
select pg_temp.expect_error($$select public.eva_lsx_supplier_set_flag('e8540000-0000-4000-8000-000000000010',
  'eva.clinic_lsx_import', true, 'ok')$$, 'ads_integrations_reason_required');
select pg_temp.expect_error($$select public.eva_lsx_supplier_set_flag('e8540000-0000-4000-8000-000000000010',
  'eva.meta_ads', true, 'Ligar outra coisa')$$, 'lsx_supplier_unknown_flag');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config)
values ('e8540000-0000-4000-8000-000000000010', 'eva.clinic_lsx_import', false, '{"keep":"me"}'::jsonb)
on conflict (empresa_id, flag_key) do update set enabled = false, config = '{"keep":"me"}'::jsonb;
select is(public.eva_lsx_supplier_set_flag('e8540000-0000-4000-8000-000000000010',
  'eva.clinic_lsx_import', true, 'Aplicar a importação de pacientes')->>'enabled', 'true',
  'the Diretoria switches the routine on');
select is((select config->>'keep' from private.eva_feature_flag_overrides
            where empresa_id = 'e8540000-0000-4000-8000-000000000010' and flag_key = 'eva.clinic_lsx_import'), 'me',
  'switching keeps the flag config');
select is((select (r->>'enabled')::boolean
             from jsonb_array_elements(public.eva_lsx_supplier_status('e8540000-0000-4000-8000-000000000010')->'routines') r
            where r->>'key' = 'patient_import'), true, 'the status reads the new state');
select is((select reason from private.eva_feature_flag_audit
            where empresa_id = 'e8540000-0000-4000-8000-000000000010' and flag_key = 'eva.clinic_lsx_import'
            order by created_at desc nulls last limit 1), 'Aplicar a importação de pacientes', 'the reason is audited');
select is((select count(*)::integer from public.eva_event_ledger
            where empresa_id = 'e8540000-0000-4000-8000-000000000010' and event_type = 'lsx.supplier.flag.changed'
              and payload->>'flagKey' = 'eva.clinic_lsx_import'), 1, 'the switch is in the ledger');

select * from extensions.finish();
rollback;
