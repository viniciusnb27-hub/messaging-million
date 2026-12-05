-- 20261031240500_eva_conta_padrao_mobimedical: a conta Asaas padrão é da MobiMedical
-- (CNPJ 67043320000108); só ela cobra por essa conta. Sintético; tudo volta no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into public.crm_empresas(id, name, slug, active) values
  ('97405000-0000-4000-8000-0000000000e1', 'Mobi Teste', 'mobi-conta-padrao-teste', true),
  ('97405000-0000-4000-8000-0000000000e2', 'Cliente Teste', 'cliente-conta-padrao-teste', true);
delete from public.eva_finance_tenant_legal_identities where cnpj = '67043320000108';
insert into public.eva_finance_tenant_legal_identities(empresa_id, cnpj, legal_name) values
  ('97405000-0000-4000-8000-0000000000e1', '67043320000108', 'MobiMedical (teste)');

select extensions.ok(not has_function_privilege('authenticated',
  'public.eva_billing_default_account_allowed(uuid)', 'EXECUTE'), 'navegador não consulta a regra');
select extensions.ok(has_function_privilege('service_role',
  'public.eva_billing_default_account_allowed(uuid)', 'EXECUTE'), 'checkout (serviço) consulta');

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select extensions.is((public.eva_billing_default_account_allowed('97405000-0000-4000-8000-0000000000e1')->>'allowed'),
  'true', 'MobiMedical (CNPJ 67043320000108) usa a conta padrão');
select extensions.is((public.eva_billing_default_account_allowed('97405000-0000-4000-8000-0000000000e2')->>'reason'),
  'billing_account_required', 'outra empresa precisa da própria conta');
select extensions.is((public.eva_billing_default_account_allowed(null)->>'allowed'), 'false', 'sem empresa, recusa');
reset role;

-- Dona inativa não libera ninguém.
update public.crm_empresas set active = false where id = '97405000-0000-4000-8000-0000000000e1';
set local role service_role;
select extensions.is((public.eva_billing_default_account_allowed('97405000-0000-4000-8000-0000000000e1')->>'allowed'),
  'false', 'empresa inativa não usa a conta padrão');
reset role;

select set_config('request.jwt.claims', '{"role":"authenticated"}', true);
select extensions.throws_ok($$select public.eva_billing_default_account_allowed('97405000-0000-4000-8000-0000000000e1')$$,
  '42501', null, 'sem service_role, recusa');

select * from extensions.finish();
rollback;
