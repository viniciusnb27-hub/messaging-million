-- Synthetic test of the Meta Ads integration (flag eva.meta_ads). No Meta API call, no
-- provider and no external effect is reached; every row is fixture data and rolls back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('e8330000-0000-4000-8000-000000000001', 'meta-owner@example.invalid'),
  ('e8330000-0000-4000-8000-000000000002', 'meta-manager@example.invalid'),
  ('e8330000-0000-4000-8000-000000000003', 'meta-outsider@example.invalid');
insert into public.profiles(id, active) values
  ('e8330000-0000-4000-8000-000000000001', true),
  ('e8330000-0000-4000-8000-000000000002', true),
  ('e8330000-0000-4000-8000-000000000003', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('e8330000-0000-4000-8000-000000000001', 'c_level');
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'e8330000-0000-4000-8000-000000000001', 'Synthetic Meta Ads owner');
insert into public.crm_empresas(id, name, slug) values
  ('e8330000-0000-4000-8000-000000000010', 'Meta fixture', 'meta-fixture');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e8330000-0000-4000-8000-000000000010', 'e8330000-0000-4000-8000-000000000001', 'admin', true),
  ('e8330000-0000-4000-8000-000000000010', 'e8330000-0000-4000-8000-000000000002', 'admin', true);

create function pg_temp.expect_error(p_sql text, p_message text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    if sqlerrm not like '%' || p_message || '%' then raise; end if;
    return extensions.pass('Denied: ' || p_message);
  end;
  raise exception 'Expected denial did not occur: %', p_message;
end; $$;
create function pg_temp.act_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  select set_config('request.jwt.claim.sub', p_user::text, true);
  select set_config('request.jwt.claim.role', 'authenticated', true);
$$;
create function pg_temp.act_as_service() returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  select set_config('request.jwt.claim.sub', '', true);
  select set_config('request.jwt.claim.role', 'service_role', true);
$$;

-- Grants: the browser only reads; writes go through the checked RPCs.
select ok(not has_function_privilege('anon', 'public.eva_meta_ads_report(uuid,date,date)', 'EXECUTE'), 'anon cannot read the report');
select ok(has_function_privilege('authenticated', 'public.eva_meta_ads_report(uuid,date,date)', 'EXECUTE'), 'signed-in users reach the report');
select ok(not has_function_privilege('authenticated', 'public.eva_meta_ads_ingest(uuid,jsonb)', 'EXECUTE'), 'only service_role ingests');
select ok(not has_function_privilege('authenticated', 'public.eva_meta_ads_action_claim(uuid,uuid)', 'EXECUTE'), 'only service_role confirms on behalf of a user');
select ok(not has_function_privilege('authenticated', 'public.eva_meta_ads_action_finish(uuid,boolean,text,text,bigint)', 'EXECUTE'), 'only service_role finishes');
select ok(not has_function_privilege('authenticated', 'private.eva_meta_ads_is_diretoria(uuid,uuid)', 'EXECUTE'), 'the Diretoria helper stays private');
select ok(not has_table_privilege('authenticated', 'public.eva_meta_ads_actions', 'INSERT'), 'the action log is not writable from the browser');
select ok(not has_table_privilege('authenticated', 'public.eva_meta_ads_settings', 'UPDATE'), 'the budget limit is not writable from the browser');
select ok((select bool_and(relrowsecurity) from pg_class where oid in (
  'public.eva_meta_ads_settings'::regclass, 'public.eva_meta_ads_assets'::regclass, 'public.eva_meta_ads_objects'::regclass,
  'public.eva_meta_ads_insights_daily'::regclass, 'public.eva_meta_ads_actions'::regclass)), 'every new table has RLS on');
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.meta_ads'), false, 'eva.meta_ads is created off');

-- Flag off: ingest is a no-op and nothing can be requested.
select pg_temp.act_as_service();
select is(public.eva_meta_ads_ingest('e8330000-0000-4000-8000-000000000010', '{"insights":[]}')->>'reason', 'disabled',
  'ingest is a no-op with the flag off');
select is(public.eva_meta_ads_config('e8330000-0000-4000-8000-000000000010')->>'enabled', 'false', 'config says disabled');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('e8330000-0000-4000-8000-000000000010', 'eva.meta_ads', true);

-- The Edge stores what Meta returned (two days of one campaign, one ad set).
select is((public.eva_meta_ads_ingest('e8330000-0000-4000-8000-000000000010', $j${
  "assets": [{"kind":"ad_account","id":"act_111","name":"Conta MobiMedical","currency":"BRL","status":"1"},
             {"kind":"page","id":"222","name":"MobiMedical"},
             {"kind":"instagram","id":"333","name":"mobimedical","parentId":"222"}],
  "objects": [{"level":"campaign","id":"9001","accountId":"act_111","name":"Telemedicina Leads","status":"ACTIVE","effectiveStatus":"ACTIVE","dailyBudgetCents":5000},
              {"level":"adset","id":"9101","accountId":"act_111","campaignId":"9001","name":"Curitiba 30-55","status":"ACTIVE","effectiveStatus":"ACTIVE"}],
  "insights": [
    {"level":"campaign","objectId":"9001","date":"2026-10-20","accountId":"act_111","campaignId":"9001","name":"Telemedicina Leads","spendCents":6000,"impressions":4000,"clicks":80,"leads":6,"purchases":1},
    {"level":"campaign","objectId":"9001","date":"2026-10-21","accountId":"act_111","campaignId":"9001","name":"Telemedicina Leads","spendCents":4000,"impressions":6000,"clicks":120,"leads":4},
    {"level":"campaign","objectId":"9002","date":"2026-10-21","accountId":"act_111","campaignId":"9002","name":"Campanha antiga","spendCents":1000,"impressions":500,"clicks":5},
    {"level":"adset","objectId":"9101","date":"2026-10-21","accountId":"act_111","campaignId":"9001","adsetId":"9101","name":"Curitiba 30-55","spendCents":4000,"impressions":6000,"clicks":120,"leads":4}]
}$j$)->>'insights')::integer, 4, 'four insight rows stored');
select is((select name from public.eva_meta_ads_objects where object_id = '9002'), 'Campanha antiga',
  'an archived campaign seen only in Insights is kept by name');
select is((select count(*)::integer from public.eva_meta_ads_assets where empresa_id = 'e8330000-0000-4000-8000-000000000010'), 3,
  'ad account, page and Instagram account are listed');
select ok((select last_sync_at is not null from public.eva_meta_ads_settings where empresa_id = 'e8330000-0000-4000-8000-000000000010'),
  'the last sync time is recorded');

-- Report: Meta metrics per campaign; Eva side follows eva_roas_report when it exists.
select pg_temp.act_as('e8330000-0000-4000-8000-000000000002');
create function pg_temp.report() returns jsonb language sql as $$
  select public.eva_meta_ads_report('e8330000-0000-4000-8000-000000000010', '2026-10-20', '2026-10-21');
$$;
create function pg_temp.campaign(p_id text) returns jsonb language sql as $$
  select c from jsonb_array_elements(pg_temp.report()->'campaigns') c where c->>'id' = p_id;
$$;
select is((pg_temp.campaign('9001')->>'spend_cents')::bigint, 10000::bigint, 'spend is summed over the period');
select is((pg_temp.campaign('9001')->>'ctr')::numeric, 2.00, 'CTR = 200 clicks / 10000 impressions');
select is((pg_temp.campaign('9001')->>'cpc_cents')::numeric, 50::numeric, 'CPC = R$ 100 / 200 clicks');
select is((pg_temp.campaign('9001')->>'meta_leads')::bigint, 10::bigint, 'Meta leads are summed');
select is(jsonb_array_length(pg_temp.report()->'adsets'), 1, 'the ad set is listed');
select is(pg_temp.report()->>'roi_source',
  case when to_regprocedure('public.eva_roas_report(uuid,date,date,numeric)') is null then 'pendente' else 'eva_roas_report' end,
  'the Eva side comes from the ROI report when it exists');
select is((pg_temp.report()->'access'->>'diretoria')::boolean, false, 'a manager reads but is not the Diretoria');

-- Controls: only the Diretoria, within the configured limit.
select pg_temp.expect_error($q$select public.eva_meta_ads_action_request('e8330000-0000-4000-8000-000000000010', '9001', 'pause')$q$,
  'meta_ads_diretoria_required');
select pg_temp.expect_error($q$select public.eva_meta_ads_settings_save('e8330000-0000-4000-8000-000000000010', 100000, 50)$q$,
  'meta_ads_diretoria_required');
select pg_temp.act_as('e8330000-0000-4000-8000-000000000003');
select pg_temp.expect_error($q$select public.eva_meta_ads_report('e8330000-0000-4000-8000-000000000010', '2026-10-20', '2026-10-21')$q$,
  'eva_meta_ads_access_denied');

select pg_temp.act_as('e8330000-0000-4000-8000-000000000001');
select is((public.eva_meta_ads_settings_save('e8330000-0000-4000-8000-000000000010', 10000, 50, array['111'])->>'max_daily_budget_cents')::bigint,
  10000::bigint, 'the Diretoria sets the budget ceiling to R$ 100/day');
select is((select ad_account_ids from public.eva_meta_ads_settings where empresa_id = 'e8330000-0000-4000-8000-000000000010'),
  array['act_111'], 'ad account ids are normalized');
select pg_temp.expect_error($q$select public.eva_meta_ads_action_request('e8330000-0000-4000-8000-000000000010', '9001', 'set_daily_budget', 12000)$q$,
  'meta_ads_budget_above_limit');
select pg_temp.expect_error($q$select public.eva_meta_ads_action_request('e8330000-0000-4000-8000-000000000010', '9001', 'set_daily_budget', 9000)$q$,
  'meta_ads_budget_step_above_limit');
select pg_temp.expect_error($q$select public.eva_meta_ads_action_request('e8330000-0000-4000-8000-000000000010', '9101', 'set_daily_budget', 6000)$q$,
  'meta_ads_budget_not_daily');
select is(public.eva_meta_ads_action_request('e8330000-0000-4000-8000-000000000010', '9001', 'set_daily_budget', 7000,
  'Vende bem', 'SCALE_UP')->>'status', 'requested', 'a raise within the limits is requested');
select is(public.eva_meta_ads_action_request('e8330000-0000-4000-8000-000000000010', '9001', 'pause')->>'action', 'pause',
  'a new request for the same campaign');
select is((select count(*)::integer from public.eva_meta_ads_actions
            where empresa_id = 'e8330000-0000-4000-8000-000000000010' and status = 'requested'), 1,
  'only one open request per campaign (the previous one is cancelled)');

-- The Edge confirms on behalf of the user it authenticated, then reports Meta's answer.
create function pg_temp.open_action() returns uuid language sql as $$
  select id from public.eva_meta_ads_actions where status = 'requested' and object_id = '9001';
$$;
select pg_temp.act_as_service();
select pg_temp.expect_error(format($q$select public.eva_meta_ads_action_claim(%L, 'e8330000-0000-4000-8000-000000000002')$q$, pg_temp.open_action()),
  'meta_ads_diretoria_required');
select set_config('test.action_id', pg_temp.open_action()::text, true);
select is(public.eva_meta_ads_action_claim(current_setting('test.action_id')::uuid, 'e8330000-0000-4000-8000-000000000001')->>'claimed',
  'true', 'the Diretoria confirmation is claimed');
select pg_temp.expect_error(format($q$select public.eva_meta_ads_action_claim(%L, 'e8330000-0000-4000-8000-000000000001')$q$,
  current_setting('test.action_id')), 'meta_ads_action_not_pending');
select is(public.eva_meta_ads_action_finish(current_setting('test.action_id')::uuid, true, null, 'PAUSED')->>'status', 'done',
  'Meta confirmed the change');
select is((select status from public.eva_meta_ads_objects where object_id = '9001'), 'PAUSED', 'the campaign shows as paused');
select is((select confirmed_by from public.eva_meta_ads_actions where id = current_setting('test.action_id')::uuid),
  'e8330000-0000-4000-8000-000000000001'::uuid, 'who confirmed is recorded');
select ok(exists (select 1 from public.eva_event_ledger where aggregate_id = current_setting('test.action_id')::uuid
                     and event_type = 'ads.meta.action.done' and reason_code = 'META_ADS_CONTROL'),
  'the change is in the event ledger');

-- An old request expires instead of running.
select pg_temp.act_as('e8330000-0000-4000-8000-000000000001');
select public.eva_meta_ads_action_request('e8330000-0000-4000-8000-000000000010', '9001', 'activate');
update public.eva_meta_ads_actions set requested_at = now() - interval '2 hours' where status = 'requested';
select pg_temp.act_as_service();
select is(public.eva_meta_ads_action_claim(pg_temp.open_action(), 'e8330000-0000-4000-8000-000000000001')->>'code',
  'meta_ads_action_expired', 'a request older than 30 minutes expires');

select * from finish();
rollback;
