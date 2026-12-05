-- Vendas sozinhas × passadas (20261101130000). Synthetic only; no provider call.
begin;

create extension if not exists pgtap with schema extensions;
select plan(8);

insert into public.crm_empresas (id, name, slug, active) values
  ('a5e00000-0000-4000-8000-000000000020', 'Autonomia tenant', 'autonomia-tenant', true)
on conflict (id) do update set active = true;

select has_function('public', 'eva_sales_autonomy_report', array['uuid', 'date', 'date'],
  'relatório de autonomia existe');
select is((select prosecdef from pg_proc where oid = 'public.eva_sales_autonomy_report(uuid,date,date)'::regprocedure),
  false, 'é SECURITY INVOKER');
select is(has_function_privilege('anon', 'public.eva_sales_autonomy_report(uuid,date,date)', 'execute'),
  false, 'anon não executa');

select is(
  public.eva_sales_autonomy_report('a5e00000-0000-4000-8000-000000000020', current_date, current_date)->'paid_sales',
  '0'::jsonb, 'sem vendas, zero');
select is(
  public.eva_sales_autonomy_report('a5e00000-0000-4000-8000-000000000020', current_date, current_date)->'autonomy_rate',
  'null'::jsonb, 'sem vendas, taxa nula');

insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload) values
  ('a5e00000-0000-4000-8000-000000000020', 'client', 'a5e00000-0000-4000-8000-0000000000a1', 'sales.handoff',
   '{"reason":"empresa_5_ou_mais_vidas"}'),
  ('a5e00000-0000-4000-8000-000000000020', 'client', 'a5e00000-0000-4000-8000-0000000000a1', 'sales.handoff',
   '{"reason":"modelo"}'),
  ('a5e00000-0000-4000-8000-000000000020', 'client', 'a5e00000-0000-4000-8000-0000000000a2', 'sales.handoff',
   '{"reason":"modelo"}');

select is(
  public.eva_sales_autonomy_report('a5e00000-0000-4000-8000-000000000020', current_date - 1, current_date + 1)->'handoffs_total',
  '2'::jsonb, 'conta uma passagem por lead');
select is(
  public.eva_sales_autonomy_report('a5e00000-0000-4000-8000-000000000020', current_date - 1, current_date + 1)->'handoff_reasons'->0->>'reason',
  'empresa_5_ou_mais_vidas'::text, 'motivo da primeira passagem do lead (desempate por nome)');

select throws_ok(
  $$select public.eva_sales_autonomy_report('a5e00000-0000-4000-8000-000000000020', current_date, current_date - 1)$$,
  '22023', null, 'período invertido é recusado');

select * from finish();
rollback;
