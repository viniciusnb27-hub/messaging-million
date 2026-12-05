begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

-- O C-Level que pede pode confirmar: a trava "quem pediu não aprova" saiu dos três pontos.
select ok(position('Independent C-Level approval required' in pg_get_functiondef(
  'public.eva_salvy_provision_batch_approve(uuid,text)'::regprocedure)) = 0,
  'compra de chips: o C-Level que pediu pode confirmar');
select is((select count(*)::int from pg_constraint con
  where con.conrelid = 'private.eva_salvy_provisioning_batches'::regclass and con.contype = 'c'
    and pg_get_constraintdef(con.oid) ilike '%approved_by <> requested_by%'), 0,
  'compra de chips: a tabela não exige aprovador diferente');
select ok(position('Requester cannot approve own request' in pg_get_functiondef(
  'public.eva_finance_review_financial_approval(uuid,text,text)'::regprocedure)) = 0,
  'aprovação financeira: o C-Level que pediu pode confirmar');
select ok(position('A different C-Level reviewer must validate the close' in pg_get_functiondef(
  'public.eva_finance_weekly_close_validate(uuid,uuid,date,text)'::regprocedure)) = 0,
  'fechamento semanal: o C-Level que enviou pode confirmar');

-- Continua exigindo C-Level, capacidade e motivo; o log continua.
-- Desde 20261026800100 a trava é eva_is_chip_director (dono ou c_level + admin).
select ok(position('eva_is_chip_director' in pg_get_functiondef(
  'public.eva_salvy_provision_batch_approve(uuid,text)'::regprocedure)) > 0
  and position('integrations.salvy.manage' in pg_get_functiondef(
  'public.eva_salvy_provision_batch_approve(uuid,text)'::regprocedure)) > 0,
  'compra de chips: só C-Level com a capacidade Salvy confirma');
select ok(position('SALVY_VIRTUAL_PHONE_PROVISIONING_APPROVED' in pg_get_functiondef(
  'public.eva_salvy_provision_batch_approve(uuid,text)'::regprocedure)) > 0
  and position('approvalReason' in pg_get_functiondef(
  'public.eva_salvy_provision_batch_approve(uuid,text)'::regprocedure)) > 0,
  'compra de chips: confirmação fica no log com o motivo');
select ok(position('eva_finance_is_c_level' in pg_get_functiondef(
  'public.eva_finance_review_financial_approval(uuid,text,text)'::regprocedure)) > 0
  and position('approval.approved' in pg_get_functiondef(
  'public.eva_finance_review_financial_approval(uuid,text,text)'::regprocedure)) > 0,
  'aprovação financeira: só C-Level confirma e fica na auditoria');
select ok(position('eva_finance_is_c_level' in pg_get_functiondef(
  'public.eva_finance_weekly_close_validate(uuid,uuid,date,text)'::regprocedure)) > 0
  and position('weekly.sales.close.validated' in pg_get_functiondef(
  'public.eva_finance_weekly_close_validate(uuid,uuid,date,text)'::regprocedure)) > 0,
  'fechamento semanal: só C-Level confirma e fica na auditoria');

-- Os outros pontos de revisão independente não mudam.
select ok(position('Finance governed semantics require a distinct maker and checker' in pg_get_functiondef(
  'public.eva_command_approve(uuid,text)'::regprocedure)) > 0,
  'semântica financeira governada continua com revisor diferente');

-- Quem não é C-Level continua sem aprovar.
insert into auth.users(id, email) values
  ('97600000-0000-4000-8000-0000000000a1', 'self-confirm-user@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, active) values ('97600000-0000-4000-8000-0000000000a1', true)
on conflict (id) do update set active = true;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97600000-0000-4000-8000-0000000000a1"}', true);
set local role authenticated;
select throws_ok($$select public.eva_salvy_provision_batch_approve(gen_random_uuid(), 'Tentativa')$$,
  '42501', 'Salvy provisioning requires C-Level owner', 'quem não é C-Level não confirma compra de chips');
select throws_ok($$select public.eva_finance_weekly_close_validate(gen_random_uuid(), null, current_date, 'Tentativa')$$,
  '42501', 'C-Level authorization required to validate weekly close', 'quem não é C-Level não valida o fechamento');
reset role;
select ok(has_function_privilege('authenticated', 'public.eva_finance_review_financial_approval(uuid,text,text)', 'EXECUTE'),
  'aprovação financeira continua disponível pela RPC');

select * from finish();
rollback;
