-- 20261109110002 (trem vender, frente cobranca, 2.4-H): parcela vencida aceita no finish do checkout,
-- só com a flag da empresa. O comportamento da edge está em tests/unit. O vínculo do helper com o
-- comando é conferido pela definição, porque o finish exige paciente autenticado e comando de preparo.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

select extensions.ok((select not enabled from private.eva_feature_flag_defaults
  where flag_key = 'eva.checkout_cobranca_vencida'), 'the flag is born off');
select extensions.ok((select bool_and(not has_function_privilege(r.rolname,
    'private.eva_patient_plan_checkout_installment_open(uuid,text)', 'EXECUTE'))
  from (values ('anon'), ('authenticated'), ('service_role')) r(rolname)), 'no API role executes the helper');
select extensions.ok(has_function_privilege('service_role', 'public.eva_patient_plan_checkout_overdue_enabled(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_patient_plan_checkout_overdue_enabled(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_patient_plan_checkout_overdue_enabled(uuid)', 'EXECUTE'),
  'only the service role reads the flag through the RPC');
select extensions.ok(strpos(pg_get_functiondef('public.eva_patient_plan_checkout_command(uuid,text,jsonb)'::regprocedure),
    'private.eva_patient_plan_checkout_installment_open(c.empresa_id,n.status)') > 0,
  'the finish guard goes through the helper');

insert into public.crm_empresas(id, name, slug, active) values
  ('f24a0000-0000-4000-8000-00000000000a', 'F24H empresa', 'f24h-empresa', true),
  ('f24a0000-0000-4000-8000-00000000000b', 'F24H outra', 'f24h-outra', true);

create function pg_temp.open(p_status text, p_empresa uuid default 'f24a0000-0000-4000-8000-00000000000a')
returns boolean language sql as $$
  select private.eva_patient_plan_checkout_installment_open(p_empresa, p_status)
$$;

-- ── Flag desligada: igual a hoje ──
select extensions.ok(pg_temp.open('pending'), 'flag off: a pending installment is accepted');
select extensions.ok(not pg_temp.open('overdue'), 'flag off: an overdue installment is refused, as today');

-- ── Flag ligada ──
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f24a0000-0000-4000-8000-00000000000a', 'eva.checkout_cobranca_vencida', true);
select extensions.ok(pg_temp.open('overdue'), 'flag on: an overdue installment is accepted');
select extensions.ok(pg_temp.open('pending'), 'flag on: a pending installment is still accepted');
select extensions.ok(not pg_temp.open('paid'), 'flag on: a paid installment stays refused');
select extensions.ok(not pg_temp.open('cancelled'), 'flag on: a cancelled installment stays refused');
select extensions.ok(not pg_temp.open(null), 'a missing installment is refused');
select extensions.ok(not pg_temp.open('overdue', 'f24a0000-0000-4000-8000-00000000000b'),
  'the flag of one company does not reach another');

-- ── RPC da edge ──
select set_config('request.jwt.claim.role', 'service_role', true);
select extensions.ok(public.eva_patient_plan_checkout_overdue_enabled('f24a0000-0000-4000-8000-00000000000a'),
  'the RPC reads the company flag');
select extensions.ok(not public.eva_patient_plan_checkout_overdue_enabled('f24a0000-0000-4000-8000-00000000000b'),
  'the RPC answers false for a company without the flag');
select set_config('request.jwt.claim.role', 'authenticated', true);
select extensions.throws_ok($q$select public.eva_patient_plan_checkout_overdue_enabled('f24a0000-0000-4000-8000-00000000000a')$q$,
  '42501', null, 'the RPC refuses anyone but the service role');

select * from extensions.finish();
rollback;
