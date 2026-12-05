begin;
create extension if not exists pgtap with schema extensions;

select plan(7);

insert into auth.users (id,instance_id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values ('a1590000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','action-center-clevel@example.test','not-used',now(),'{"provider":"email"}','{}'::jsonb,now(),now())
on conflict (id) do nothing;

insert into public.profiles (id,name,email,active)
values ('a1590000-0000-0000-0000-000000000001','Action Center C-Level','action-center-clevel@example.test',true)
on conflict (id) do update set active=true;

insert into public.crm_empresas (id,name,slug,active)
values ('a1590000-0000-0000-0000-000000000101','Action Center Proof','action-center-proof',true)
on conflict (id) do update set active=true;

insert into public.crm_empresa_members (empresa_id,user_id,role,permissions,active)
values ('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000001','admin','{}'::jsonb,true)
on conflict (empresa_id,user_id) do update set active=true;

insert into public.user_roles (user_id,role)
values ('a1590000-0000-0000-0000-000000000001','c_level')
on conflict do nothing;

insert into private.eva_user_capability_overrides (empresa_id,user_id,capability,effect,reason)
values ('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000001','org.read','grant','isolated Action Center notification proof fixture')
on conflict (empresa_id,user_id,capability) do update set effect=excluded.effect,reason=excluded.reason;

select set_config('request.jwt.claims','{"sub":"a1590000-0000-0000-0000-000000000001","role":"authenticated"}',true);
set local role authenticated;

select has_column('public','eva_action_items','dedupe_key','Action Center stores a stable internal notification dedupe key');
select has_index('public','eva_action_items','eva_action_items_open_notification_dedupe_idx','only open notifications have a dedupe index');

select throws_ok(
  $$select public.eva_action_item_upsert('a1590000-0000-0000-0000-000000000101','Missing key','HIGH','OPEN',null,null,'OPERATIONS','NOTIFICATION',null,'{}'::jsonb,null)$$,
  '22023','Notification dedupe key required',
  'internal notification writer fails closed without a stable dedupe key'
);

select is(
  (public.eva_action_item_upsert('a1590000-0000-0000-0000-000000000101','Provider unknown needs review','CRITICAL','OPEN',null,null,'OPERATIONS','NOTIFICATION',null,'{"dedupeKey":"delivery-unknown:campaign-1"}'::jsonb,'a1590000-0000-0000-0000-000000000201')->'action'->>'id'),
  'a1590000-0000-0000-0000-000000000201',
  'C-Level can create an actionable internal notification without an external effect'
);

select is(
  (public.eva_action_item_upsert('a1590000-0000-0000-0000-000000000101','Provider unknown needs immediate review','CRITICAL','OPEN',null,null,'OPERATIONS','NOTIFICATION',null,'{"dedupeKey":"delivery-unknown:campaign-1"}'::jsonb,'a1590000-0000-0000-0000-000000000202')->'action'->>'id'),
  'a1590000-0000-0000-0000-000000000201',
  '[HIGH_RISK:clevel_internal_notification_center_actionable_deduped] same open company-scoped notification key is atomically deduplicated'
);

select is(
  (select count(*)::integer from public.eva_action_items where empresa_id='a1590000-0000-0000-0000-000000000101' and dedupe_key='delivery-unknown:campaign-1' and status='OPEN'),
  1,
  'deduplicated notification remains one actionable open action'
);

select is(
  (select (payload->>'externalEffects')::boolean from public.eva_event_ledger where empresa_id='a1590000-0000-0000-0000-000000000101' and aggregate_id='a1590000-0000-0000-0000-000000000201' order by occurred_at desc limit 1),
  false,
  'Action Center notification audit remains internal-only'
);

reset role;
select * from finish();
rollback;
