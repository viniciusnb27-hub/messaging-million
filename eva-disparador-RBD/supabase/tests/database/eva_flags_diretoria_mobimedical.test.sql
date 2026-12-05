-- Flags da Diretoria (20261026110000): a migration liga só eva.finance_planning para a
-- MobiMedical, com auditoria, sem mexer em flag de efeito externo. Rolled back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

select extensions.ok(
  (select not exists (select 1 from private.eva_feature_flag_defaults where flag_key='eva.finance_planning' and enabled)),
  'eva.finance_planning default stays off');

select extensions.ok(
  case when exists (select 1 from public.crm_empresas where id='8669ed16-61bf-41e1-a95a-35d27ea2972e')
    then (select o.enabled and o.config='{}'::jsonb from private.eva_feature_flag_overrides o
          where o.empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e' and o.flag_key='eva.finance_planning')
    else true end,
  'MobiMedical has eva.finance_planning enabled when the company exists');

select extensions.ok(
  case when exists (select 1 from public.crm_empresas where id='8669ed16-61bf-41e1-a95a-35d27ea2972e')
    then exists (select 1 from private.eva_feature_flag_audit a
          where a.empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e' and a.flag_key='eva.finance_planning'
            and a.actor_role='migration' and length(a.reason)>20 and (a.new_value->>'enabled')::boolean)
    else true end,
  'the change is audited with a reason');

select extensions.ok(
  not exists (
    select 1 from private.eva_feature_flag_audit a
    where a.actor_role='migration' and a.reason like 'Frente G2%' and a.flag_key<>'eva.finance_planning'),
  'the G2 migration audited no flag other than eva.finance_planning');

select * from extensions.finish();
rollback;
