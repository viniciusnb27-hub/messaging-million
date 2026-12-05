-- The sale and the patient plan read "today" in São Paulo, never the UTC
-- current_date of the session (20261024220100).
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(10);

select extensions.ok(position('current_date' in pg_get_functiondef(f::regprocedure))=0
  -- Desde 20261031230050 a data de São Paulo pode vir direto ou pelo helper private.eva_today().
  and (position('America/Sao_Paulo' in pg_get_functiondef(f::regprocedure))>0
    or position('eva_today' in pg_get_functiondef(f::regprocedure))>0
    -- 20261031230400: o vencimento do PIX vem de private.eva_cobranca_pix_min_due (= eva_today() + 0/1 dia)
    or position('eva_cobranca_pix_min_due' in pg_get_functiondef(f::regprocedure))>0), f||' uses the São Paulo date')
from unnest(array[
  'public.eva_patient_plan_prepare(jsonb)',
  'private.eva_patient_plan_refresh_draft_due_date(uuid,uuid,uuid)',
  'public.eva_patient_plan_checkout_command(uuid,text,jsonb)',
  'public.eva_finance_prepare_accepted_sale(uuid,uuid,jsonb)',
  'public.eva_finance_accepted_sale_checkout_finish(uuid,uuid,uuid,text,text,text,text,bigint,text,text,text)',
  'public.eva_finance_allocate_contract_sale(uuid,uuid,text,text)',
  'public.eva_finance_allocate_contract_franchise_profit_share(uuid,uuid,bigint,text)',
  'private.eva_finance_post_receivable(uuid)',
  'private.eva_finance_post_provider_fee(uuid)',
  'private.eva_finance_period_lock_guard()'
]) f;

select * from extensions.finish();
rollback;
