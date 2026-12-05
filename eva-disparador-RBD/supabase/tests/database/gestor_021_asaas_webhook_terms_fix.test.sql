-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/database/021_asaas_webhook_terms_fix.test.sql
-- 202610170021: nenhuma função ativa lê colunas renomeadas pela 202610170003.
-- PL/pgSQL só resolve campos de record na execução, então o erro só aparecia
-- em runtime (baixa de pagamento Asaas). O fluxo completo do webhook é coberto
-- por asaas_webhook_inbox.test.sql.
begin;
select plan(3);

select is(
  (select coalesce(array_agg(n.nspname || '.' || p.proname order by p.proname), '{}')
   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname in ('gestor', 'gestor_private')
     and p.prosrc ~ '\mearly_discount_basis_points\M'),
  '{}'::text[],
  'no function reads receivable_plans.early_discount_basis_points'
);
select ok(
  (select prosrc like '%gestor_private.receivable_plan_charge_terms%'
     and prosrc like '%earlyPaymentDiscountBasisPoints%'
     and prosrc like '%EARLY_PAYOFF%'
   from pg_proc where oid = 'gestor.command_process_asaas_webhook_event(jsonb)'::regprocedure),
  'webhook reads the plan terms of 0003 and skips EARLY_PAYOFF discount'
);
select ok(
  not has_function_privilege('authenticated', 'gestor.command_process_asaas_webhook_event(jsonb)', 'execute')
  and has_function_privilege('service_role', 'gestor.command_process_asaas_webhook_event(jsonb)', 'execute'),
  'webhook processing stays service_role only'
);

select * from finish();
rollback;
