-- Synthetic database contract only: no patient, provider, or production data.
-- Fluxos W5 (20261029430000): RPCs do dono para horas do follow-up, régua e textos de cobrança.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok(has_function_privilege('authenticated','public.eva_followup_steps_set(uuid,integer[],integer[])','execute')
  and not has_function_privilege('anon','public.eva_followup_steps_set(uuid,integer[],integer[])','execute')
  and not has_function_privilege('service_role','public.eva_followup_steps_set(uuid,integer[],integer[])','execute'),
  'steps_set is signed-in only');
select ok(has_function_privilege('authenticated','public.eva_billing_dunning_rules_set(uuid,integer,integer)','execute')
  and not has_function_privilege('anon','public.eva_billing_dunning_rules_set(uuid,integer,integer)','execute'),
  'dunning rules set is signed-in only');
select ok(has_function_privilege('authenticated','public.eva_billing_template_upsert(uuid,text,text)','execute')
  and not has_function_privilege('anon','public.eva_billing_template_upsert(uuid,text,text)','execute'),
  'billing template upsert is signed-in only');
select ok(has_function_privilege('authenticated','public.eva_followup_steps_get(uuid)','execute')
  and has_function_privilege('authenticated','public.eva_followup_template_get(uuid,text,integer)','execute')
  and has_function_privilege('authenticated','public.eva_billing_dunning_rules_get(uuid)','execute')
  and has_function_privilege('authenticated','public.eva_billing_template_get(uuid,text)','execute'),
  'owner readers are signed-in');
select ok(pg_get_functiondef('public.eva_followup_steps_set(uuid,integer[],integer[])'::regprocedure) like '%followup_steps_invalid%',
  'steps_set refuses steps under 60 minutes');
select ok(pg_get_functiondef('public.eva_billing_dunning_rules_set(uuid,integer,integer)'::regprocedure) like '%dunning_rules_invalid%',
  'rules_set refuses out-of-range days');

-- Sem sessão: ninguém escreve.
select throws_ok($$select public.eva_followup_steps_set('c4300000-0000-4000-8000-000000000001', array[60], null)$$,
  '42501', null, 'anonymous session cannot write follow-up steps');
select throws_ok($$select public.eva_billing_template_upsert('c4300000-0000-4000-8000-000000000001','dunning.D0','Texto de teste longo')$$,
  '42501', null, 'anonymous session cannot write billing templates');

select * from finish();
rollback;
