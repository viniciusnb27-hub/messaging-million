-- Contas de infra (GitHub, Supabase, Contabo) em contas a pagar (20261110370000).
-- Synthetic only; no provider call. O tick só atualiza conta 'pending'.
begin;

create extension if not exists pgtap with schema extensions;
select plan(16);

insert into public.crm_empresas (id, name, slug, active) values
  ('f1320000-0000-4000-8000-000000000010', 'Infra billing tenant', 'infra-billing-tenant', true)
on conflict (id) do update set active = true;

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local request.jwt.claim.role = 'service_role';

-- Flag desligada: nada é gravado.
select is(
  public.eva_infra_billing_tick('f1320000-0000-4000-8000-000000000010',
    '{"readings":[{"supplier_key":"infra_github","competence_month":"2026-10-01","currency":"USD","original_cents":10000,"fx_rate":5.5,"detail":{}}]}'::jsonb,
    date '2026-11-07')->>'reason',
  'infra_billing_flag_disabled', 'flag off: tick writes nothing');
select is((select count(*)::int from public.eva_finance_payables where legacy_source like 'infra\_%'), 0, 'flag off: no payable');

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.infra_billing_sync';

-- GitHub USD 100,00 x 5,50 = R$ 550,00, vence dia 1 do mês seguinte (padrão).
select is(
  (public.eva_infra_billing_tick('f1320000-0000-4000-8000-000000000010',
    '{"readings":[{"supplier_key":"infra_github","competence_month":"2026-10-01","currency":"USD","original_cents":10000,"fx_rate":5.5,"detail":{}}]}'::jsonb,
    date '2026-11-07')->>'written')::int,
  1, 'first tick writes one payable');
select is((select amount_cents from public.eva_finance_payables where legacy_source = 'infra_github' and legacy_id = '2026-10'),
  55000::bigint, 'amount converted to BRL cents');
select is((select due_date from public.eva_finance_payables where legacy_source = 'infra_github' and legacy_id = '2026-10'),
  date '2026-11-01', 'competence M falls due on the default day of M+1');
select is((select original_cents from private.eva_infra_billing_readings where supplier_key = 'infra_github'),
  10000::bigint, 'original value and fx are kept in the reading');

-- Novo valor no mesmo mês: pending é atualizada.
select public.eva_infra_billing_tick('f1320000-0000-4000-8000-000000000010',
  '{"readings":[{"supplier_key":"infra_github","competence_month":"2026-10-01","currency":"USD","original_cents":20000,"fx_rate":5.5,"detail":{}}]}'::jsonb,
  date '2026-11-08');
select is((select amount_cents from public.eva_finance_payables where legacy_source = 'infra_github' and legacy_id = '2026-10'),
  110000::bigint, 'pending payable is updated');

-- Aprovada: nunca reescrita.
update public.eva_finance_payables set status = 'approved' where legacy_source = 'infra_github' and legacy_id = '2026-10';
select public.eva_infra_billing_tick('f1320000-0000-4000-8000-000000000010',
  '{"readings":[{"supplier_key":"infra_github","competence_month":"2026-10-01","currency":"USD","original_cents":99999,"fx_rate":5.5,"detail":{}}]}'::jsonb,
  date '2026-11-09');
select is((select amount_cents from public.eva_finance_payables where legacy_source = 'infra_github' and legacy_id = '2026-10'),
  110000::bigint, 'approved payable is not rewritten');
select is((select amount_cents from private.eva_infra_billing_readings where supplier_key = 'infra_github' and competence_month = date '2026-10-01'),
  549995::bigint, 'the reading is still refreshed');

-- Dia do vencimento configurado por fornecedor; BRL sem câmbio; entrada inválida ignorada.
insert into private.eva_infra_billing_config(empresa_id, supplier_key, due_day)
values ('f1320000-0000-4000-8000-000000000010', 'infra_contabo', 10);
select is(
  (public.eva_infra_billing_tick('f1320000-0000-4000-8000-000000000010',
    '{"readings":[{"supplier_key":"infra_contabo","competence_month":"2026-10-01","currency":"BRL","original_cents":30000,"fx_rate":null,"detail":{}},
                  {"supplier_key":"infra_contabo","competence_month":"2026-10-15","currency":"BRL","original_cents":1,"fx_rate":null,"detail":{}},
                  {"supplier_key":"infra_supabase","competence_month":"2026-10-01","currency":"USD","original_cents":2500,"fx_rate":null,"detail":{}}]}'::jsonb,
    date '2026-11-09')->>'skipped')::int,
  2, 'mid-month competence and USD without fx are skipped');
select is((select due_date from public.eva_finance_payables where legacy_source = 'infra_contabo' and legacy_id = '2026-10'),
  date '2026-11-10', 'configured due day is used');

-- Falha do fornecedor grava só o código.
select public.eva_infra_billing_tick('f1320000-0000-4000-8000-000000000010',
  '{"readings":[],"errors":[{"supplier_key":"infra_supabase","code":"supabase_401 <script>"}]}'::jsonb, date '2026-11-09');
select is((select last_error from private.eva_infra_billing_config where supplier_key = 'infra_supabase'),
  'supabase_401script', 'only a sanitized fixed code is stored');

-- Permissões.
select ok(not has_function_privilege('authenticated', 'public.eva_infra_billing_tick(uuid,jsonb,date)', 'EXECUTE'),
  'tick is not executable by authenticated');
select ok(not has_function_privilege('anon', 'public.eva_infra_billing_tick(uuid,jsonb,date)', 'EXECUTE'),
  'tick is not executable by anon');
select ok(has_function_privilege('service_role', 'public.eva_infra_billing_tick(uuid,jsonb,date)', 'EXECUTE'),
  'tick is executable by service_role');
select ok(
  (select relrowsecurity from pg_class where oid = 'private.eva_infra_billing_readings'::regclass)
  and (select relrowsecurity from pg_class where oid = 'private.eva_infra_billing_config'::regclass),
  'both new tables have RLS on');

select * from finish();

rollback;
