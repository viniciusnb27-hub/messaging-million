begin;

select plan(3);

select ok(
  coalesce((
    select trigger.tgenabled <> 'D'
      from pg_trigger trigger
      join pg_class relation on relation.oid=trigger.tgrelid
      join pg_namespace schema on schema.oid=relation.relnamespace
     where schema.nspname='public'
       and relation.relname='crm_campaign_snapshot_recipients'
       and trigger.tgname='crm_guard_campaign_snapshot_recipient'
       and not trigger.tgisinternal
     limit 1
  ),true),
  'campaign snapshot recipient guard is never left disabled'
);

select lives_ok(
  $test_mobi_snapshot$
  do $test_mobi_snapshot_inner$
  declare
    v_count bigint;
  begin
    if to_regclass('public.crm_campaign_snapshot_recipients') is not null then
      execute 'select count(*) from public.crm_campaign_snapshot_recipients where empresa_id=$1'
        into v_count
        using '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid;
      if v_count <> 0 then
        raise exception 'MobiMedical campaign snapshot recipients remain after purge';
      end if;
    end if;
  end;
  $test_mobi_snapshot_inner$;
  $test_mobi_snapshot$,
  'Mobi campaign snapshot recipients are absent whenever the historical table exists'
);

select is(
  public.eva_finance_can_operate_asaas(gen_random_uuid()),
  false,
  'campaign snapshot purge does not change external provider posture'
);

select * from finish();

rollback;
