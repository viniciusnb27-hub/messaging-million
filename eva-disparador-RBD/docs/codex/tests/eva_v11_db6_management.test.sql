begin;
create extension if not exists pgtap with schema extensions;
select plan(15);

select has_function('public','eva_finance_sync_management_ledger',array['uuid','date','date'],'DB6 exposes controlled Finance-to-DRE sync');
select has_function('private','eva_management_business_unit_for_contract',array['uuid'],'DB6 unit resolver exists');
select has_function('private','eva_finance_post_receivable',array['uuid'],'DB6 receivable posting helper exists');
select has_function('private','eva_finance_post_franchise_share',array['uuid'],'DB6 franchise posting helper exists');
select has_function('private','eva_finance_sync_payment_management',array['uuid'],'DB6 payment management sync exists');
select has_function('private','eva_finance_management_receivable_trigger',array[]::text[],'DB6 receivable trigger helper exists');
select has_trigger('public','eva_finance_receivables','trg_eva_finance_management_receivable','DB6 receivable trigger is installed');

select ok(
  has_function_privilege('authenticated','public.eva_finance_sync_management_ledger(uuid,date,date)','EXECUTE'),
  'authenticated caller can execute checked DB6 sync command'
);
select ok(
  has_function_privilege('service_role','public.eva_finance_sync_management_ledger(uuid,date,date)','EXECUTE'),
  'service role can execute checked DB6 sync command'
);
select ok(
  not has_function_privilege('anon','public.eva_finance_sync_management_ledger(uuid,date,date)','EXECUTE'),
  'anon cannot execute DB6 sync command'
);
select ok(
  not has_function_privilege('authenticated','private.eva_finance_post_receivable(uuid)','EXECUTE'),
  'authenticated browser cannot execute private receivable posting helper'
);
select ok(
  not has_function_privilege('service_role','private.eva_finance_post_receivable(uuid)','EXECUTE'),
  'service role cannot bypass public command and directly post a receivable'
);
select ok(
  not has_function_privilege('authenticated','private.eva_finance_sync_payment_management(uuid)','EXECUTE'),
  'authenticated browser cannot execute private payment sync helper'
);
select ok(
  not has_function_privilege('service_role','private.eva_finance_sync_payment_management(uuid)','EXECUTE'),
  'service role cannot directly invoke private payment sync helper'
);
select ok(
  exists(
    select 1 from pg_trigger t
    join pg_class c on c.oid=t.tgrelid
    join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='private' and c.relname='eva_finance_management_entries'
      and t.tgname='trg_eva_management_entry_immutable' and not t.tgisinternal
  ),
  'management ledger remains immutable while DB6 adds posting'
);

select * from finish();
rollback;
