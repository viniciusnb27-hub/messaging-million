begin;
create extension if not exists pgtap with schema extensions;
select plan(11);

insert into auth.users (id,instance_id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
  ('a1570000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','notion-maker@example.test','not-used',now(),'{"provider":"email"}','{}'::jsonb,now(),now()),
  ('a1570000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000000','authenticated','authenticated','notion-reviewer@example.test','not-used',now(),'{"provider":"email"}','{}'::jsonb,now(),now())
on conflict (id) do nothing;

insert into public.profiles (id,name,email,active)
values
  ('a1570000-0000-0000-0000-000000000001','Notion candidate maker','notion-maker@example.test',true),
  ('a1570000-0000-0000-0000-000000000002','Notion candidate reviewer','notion-reviewer@example.test',true)
on conflict (id) do update set active=true;

insert into public.crm_empresas (id,name,slug,active)
values ('a1570000-0000-0000-0000-000000000101','Notion governance proof','notion-governance-proof',true)
on conflict (id) do update set active=true;

insert into public.crm_empresa_members (empresa_id,user_id,role,permissions,active)
values
  ('a1570000-0000-0000-0000-000000000101','a1570000-0000-0000-0000-000000000001','admin','{}'::jsonb,true),
  ('a1570000-0000-0000-0000-000000000101','a1570000-0000-0000-0000-000000000002','admin','{}'::jsonb,true)
on conflict (empresa_id,user_id) do update set active=true;

insert into public.user_roles (user_id,role)
values
  ('a1570000-0000-0000-0000-000000000001','c_level'),
  ('a1570000-0000-0000-0000-000000000002','c_level')
on conflict do nothing;

create function pg_temp.select_fixture_owner(p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
  values (true, p_user_id, true, p_user_id, 'isolated Notion governance fixture owner')
  on conflict (singleton) do update set
    user_id = excluded.user_id,
    active = true,
    appointed_by = excluded.appointed_by,
    appointment_reason = excluded.appointment_reason;
end;
$$;

select pg_temp.select_fixture_owner('a1570000-0000-0000-0000-000000000001');

insert into private.eva_user_capability_overrides (empresa_id,user_id,capability,effect,reason)
values
  ('a1570000-0000-0000-0000-000000000101','a1570000-0000-0000-0000-000000000001','integrations.read','grant','isolated Notion maker proof fixture'),
  ('a1570000-0000-0000-0000-000000000101','a1570000-0000-0000-0000-000000000002','integrations.read','grant','isolated Notion reviewer proof fixture')
on conflict (empresa_id,user_id,capability) do update set effect=excluded.effect,reason=excluded.reason;

insert into public.eva_products (id,code,name,status,launch_mode)
values ('a1570000-0000-0000-0000-000000000201','NOTION_GOVERNANCE_PROOF','Notion governed candidate proof','active','internal')
on conflict (id) do update set status='active';

insert into public.eva_user_product_access (user_id,empresa_id,product_id,access_status,can_open,can_manage,valid_from)
values
  ('a1570000-0000-0000-0000-000000000001','a1570000-0000-0000-0000-000000000101','a1570000-0000-0000-0000-000000000201','enabled',true,true,now()-interval '1 day'),
  ('a1570000-0000-0000-0000-000000000002','a1570000-0000-0000-0000-000000000101','a1570000-0000-0000-0000-000000000201','enabled',true,true,now()-interval '1 day')
on conflict (user_id,empresa_id,product_id) do update set access_status=excluded.access_status,can_open=true,can_manage=true,valid_until=null;

select has_table('public','eva_notion_candidate_changes','governed Notion candidate queue exists');
select has_function('public','eva_notion_candidate_change_create',array['uuid','uuid','text','text','text','text','text','text','jsonb'],'Notion candidate command exists');
select has_function('public','eva_notion_candidate_change_review',array['uuid','text','text'],'independent Notion review command exists');
select has_function('public','eva_notion_candidate_change_record_eden_commit',array['uuid','text'],'Eden commit lineage command exists');
select ok(not has_table_privilege('authenticated','public.eva_notion_candidate_changes','INSERT'),'browser cannot insert Notion candidate changes directly');
select ok(exists(select 1 from pg_policies where schemaname='public' and tablename='eva_notion_candidate_changes' and policyname='eva_notion_candidate_changes_read'),'candidate queue has guarded read policy');

select set_config('request.jwt.claims','{"sub":"a1570000-0000-0000-0000-000000000001","role":"authenticated"}',true);
set local role authenticated;
select is(
  (public.eva_notion_candidate_change_create(
    'a1570000-0000-0000-0000-000000000101','a1570000-0000-0000-0000-000000000201',
    'notion-event-001','price','price_policy_demo','2026-08-20',
    repeat('a',64),repeat('b',64),'{"before":"R$ 10","after":"R$ 20"}'::jsonb
  )->>'externalEffects')::boolean,
  false,
  '[HIGH_RISK:notion_candidate_change_for_sensitive_rules] Notion sensitive change becomes an internal candidate with no external effect'
);

select throws_ok(
  $$select public.eva_notion_candidate_change_review(
    (select id from public.eva_notion_candidate_changes where source_event_id='notion-event-001'),
    'APPROVE_FOR_EDEN_REVIEW','maker cannot self approve'
  )$$,
  '42501','Independent C-Level Notion review required',
  'candidate maker cannot self-approve a sensitive Notion rule change'
);
reset role;

select pg_temp.select_fixture_owner('a1570000-0000-0000-0000-000000000002');
select set_config('request.jwt.claims','{"sub":"a1570000-0000-0000-0000-000000000002","role":"authenticated"}',true);
set local role authenticated;
select is(
  public.eva_notion_candidate_change_review(
    (select id from public.eva_notion_candidate_changes where source_event_id='notion-event-001'),
    'APPROVE_FOR_EDEN_REVIEW','independent policy review complete'
  )->'candidate'->>'state',
  'PENDING_EDEN_REVIEW',
  'independent C-Level review never mutates canonical Eden and instead requires an Eden commit'
);
select is(
  public.eva_notion_candidate_change_record_eden_commit(
    (select id from public.eva_notion_candidate_changes where source_event_id='notion-event-001'),
    repeat('c',40)
  )->'candidate'->>'eden_commit_sha',
  repeat('c',40),
  'approved candidate stores a canonical Eden commit SHA as lineage rather than applying a Notion overwrite'
);
reset role;

select is(
  (select count(*)::integer from public.eva_event_ledger
   where empresa_id='a1570000-0000-0000-0000-000000000101'
     and aggregate_type='integrations.notion_candidate'
     and (payload->>'externalEffects')::boolean=false),
  3,
  'candidate create review and Eden commit lineage are all internal audited events'
);

select * from finish();
rollback;
