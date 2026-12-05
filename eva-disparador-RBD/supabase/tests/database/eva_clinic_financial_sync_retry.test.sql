-- LSX financial sync retries and courtesy accounts (20261019230300). Behaviour
-- of the retry spacing is covered in eva_patient_clinical_financial_sync.
begin;
create extension if not exists pgtap with schema extensions;
select plan(6);
select has_column('private','eva_clinic_financial_reconciliations','attempts','reconciliations count their failed attempts');
select has_column('private','eva_clinic_financial_reconciliations','next_attempt_at','reconciliations know when to retry');
select ok(position($$q.status='UNKNOWN' and q.next_attempt_at>now() then continue$$ in
  pg_get_functiondef('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure))>0,
  'the claim skips an UNKNOWN record before its retry time');
select ok(position($$coalesce(state->>'billingMode','') not in ('COURTESY','TRIAL')$$ in
  pg_get_functiondef('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure))>0,
  'a courtesy account (no contract) is synchronized with LSX too');
select ok(position('lsx_sync_retrying' in
  pg_get_functiondef('public.eva_clinic_financial_sync_complete(uuid,text,text,text,text,text)'::regprocedure))>0,
  'repeated failures reach C-Level');
select is((select count(*)::integer from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='private' and p.proname='eva_clinic_sync_retry_patch'),0,'the patch helper is removed');
select * from finish();
rollback;
