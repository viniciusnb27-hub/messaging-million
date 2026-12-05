-- Run only against an isolated schema copy; all fixture data is rolled back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id,email) values
 ('b1100000-0000-4000-8000-000000000001','receipt-creator@example.invalid'),
 ('b1100000-0000-4000-8000-000000000002','receipt-other@example.invalid'),
 ('b1100000-0000-4000-8000-000000000003','receipt-owner@example.invalid');
insert into public.profiles(id,active) values
 ('b1100000-0000-4000-8000-000000000001',true),
 ('b1100000-0000-4000-8000-000000000002',true),
 ('b1100000-0000-4000-8000-000000000003',true)
on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('b1100000-0000-4000-8000-000000000001','admin'),
 ('b1100000-0000-4000-8000-000000000002','admin'),
 ('b1100000-0000-4000-8000-000000000003','c_level');
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason)
values (true,'b1100000-0000-4000-8000-000000000003','Synthetic receipt owner');
insert into public.crm_empresas(id,name,slug) values
 ('b2100000-0000-4000-8000-000000000001','Receipt company','receipt-company');
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('b2100000-0000-4000-8000-000000000001', 'b1100000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status) values
 ('b3100000-0000-4000-8000-000000000001','b1100000-0000-4000-8000-000000000001',
 'b2100000-0000-4000-8000-000000000001','Receipt agent','prospecting','active');
insert into public.devices(id,user_id,name,instance_name,provider,status) values
 ('b4100000-0000-4000-8000-000000000001','b1100000-0000-4000-8000-000000000001',
 'Receipt device one','receipt-one','uazapi','connected'),
 ('b4100000-0000-4000-8000-000000000002','b1100000-0000-4000-8000-000000000001',
 'Receipt device two','receipt-two','uazapi','connected');
-- Production only accepts a campaign device assigned to the campaign company
-- (trigger assert_blast_campaign_tenant_integrity).
insert into public.device_empresa_assignments(device_id,empresa_id) values
 ('b4100000-0000-4000-8000-000000000001','b2100000-0000-4000-8000-000000000001');
insert into public.blast_campaigns(id,user_id,empresa_id,agent_id,device_id,name,status,channel) values
 ('b5100000-0000-4000-8000-000000000001','b1100000-0000-4000-8000-000000000001',
 'b2100000-0000-4000-8000-000000000001','b3100000-0000-4000-8000-000000000001',
 'b4100000-0000-4000-8000-000000000001','Synthetic paused campaign','paused','whatsapp');
insert into public.blast_contacts(id,campaign_id,phone,status,sent_device_id,provider_message_id)
select ('b6100000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
 'b5100000-0000-4000-8000-000000000001','551199800000'||n,
 case when n=4 then 'delivery_unknown'::public.contact_status else 'sent'::public.contact_status end,
 case when n=3 then 'b4100000-0000-4000-8000-000000000002'::uuid else 'b4100000-0000-4000-8000-000000000001'::uuid end,
 case when n=4 then 'current-new-message' else 'shared-current-message' end
 from generate_series(1,4) n;
insert into public.blast_delivery_attempts(id,contact_id,campaign_id,device_id,outcome,provider_message_id)
values ('b7100000-0000-4000-8000-000000000001','b6100000-0000-4000-8000-000000000004',
 'b5100000-0000-4000-8000-000000000001','b4100000-0000-4000-8000-000000000001','confirmed','historic-message');

create temp table campaign_before as select to_jsonb(c) as row from public.blast_campaigns c;
create temp table contacts_before as select id, to_jsonb(c) as row from public.blast_contacts c;
create temp table attempt_before as select to_jsonb(a) as row from public.blast_delivery_attempts a;
create function pg_temp.record_receipt(p_id text,p_status text default 'delivered') returns jsonb
language sql as $$ select public.eva_whatsapp_receipt_record(
 'b4100000-0000-4000-8000-000000000001',p_id,p_status); $$;
create function pg_temp.read_receipts() returns jsonb language sql as $$
 select public.eva_blast_receipts_read('b5100000-0000-4000-8000-000000000001',
 array(select id from public.blast_contacts where campaign_id='b5100000-0000-4000-8000-000000000001'));
$$;

select extensions.ok(not has_table_privilege('authenticated','private.eva_whatsapp_provider_receipts','SELECT'),
 'Authenticated cannot read the private receipt authority');
select extensions.ok(not has_table_privilege('service_role','private.eva_whatsapp_provider_receipts','INSERT'),
 'Even service writes use the receipt function');
select extensions.ok(not has_function_privilege('anon','public.eva_whatsapp_receipt_record(uuid,text,text)','EXECUTE'),
 'Anonymous cannot record receipts');
select extensions.ok(not has_function_privilege('authenticated','public.eva_whatsapp_receipt_record(uuid,text,text)','EXECUTE'),
 'Authenticated cannot forge provider receipts');
select extensions.ok(not has_function_privilege('anon','public.eva_blast_receipts_read(uuid,uuid[])','EXECUTE'),
 'Anonymous cannot read campaign receipts');
select extensions.ok((select relrowsecurity from pg_class where oid='private.eva_whatsapp_provider_receipts'::regclass),
 'Receipt table has RLS enabled');

select set_config('request.jwt.claim.role','authenticated',true);
select extensions.throws_ok($q$select pg_temp.record_receipt('bad-role')$q$,
 '42501','receipt_service_role_required','Writer enforces service identity inside function');
select set_config('request.jwt.claim.role','service_role',true);
select extensions.throws_ok($q$select pg_temp.record_receipt('bad id')$q$,
 '22023','receipt_invalid_request','Whitespace IDs are rejected');
select extensions.throws_ok($q$select pg_temp.record_receipt(repeat('x',513))$q$,
 '22023','receipt_invalid_request','Oversized IDs are rejected');
select extensions.throws_ok($q$select pg_temp.record_receipt('valid','accepted')$q$,
 '22023','receipt_invalid_request','Only observed delivered/read receipts are recorded');
select extensions.throws_ok($q$select public.eva_whatsapp_receipt_record(
 'b4100000-0000-4000-8000-000000000009','missing-device','read')$q$,
 '22023','receipt_provider_device_invalid','Unknown provider device is rejected');

-- Read first: no synthetic delivered timestamp, and duplicates change nothing.
select extensions.is((pg_temp.record_receipt('shared-current-message','read')->>'new_observation')::boolean,
 true,'First read is persisted');
create temp table first_receipt as select * from private.eva_whatsapp_provider_receipts;
select extensions.is((pg_temp.record_receipt('shared-current-message','read')->>'new_observation')::boolean,
 false,'Duplicate read is explicitly idempotent');
select extensions.ok((select delivered_observed_at is null and read_observed_at is not null
 from private.eva_whatsapp_provider_receipts where provider_message_id='shared-current-message'),
 'Read does not invent provider delivery time');
select extensions.is((pg_temp.record_receipt('shared-current-message')->>'matched_contacts')::integer,
 2,'Two duplicate contacts can share one exact provider message');
select extensions.is((select read_observed_at from private.eva_whatsapp_provider_receipts where provider_message_id='shared-current-message'),
 (select read_observed_at from first_receipt),'Later delivered does not overwrite the first read observation');
select extensions.is((pg_temp.record_receipt('shared-current-message')->>'new_observation')::boolean,
 false,'Duplicate delivered is explicitly idempotent');
select extensions.is((pg_temp.record_receipt('historic-message')->>'matched_attempts')::integer,
 1,'An old provider message matches its own historical attempt');

-- Durable before any contact or attempt exists; read-through needs no sweep.
select extensions.is((pg_temp.record_receipt('early-message')->>'pending')::boolean,
 true,'Receipt before worker persistence is durably pending, not discarded');
insert into public.blast_contacts(id,campaign_id,phone,status,sent_device_id,provider_message_id) values
 ('b6100000-0000-4000-8000-000000000005','b5100000-0000-4000-8000-000000000001',
 '5511998000005','sent','b4100000-0000-4000-8000-000000000001','early-message');
insert into public.blast_delivery_attempts(id,contact_id,campaign_id,device_id,outcome,provider_message_id) values
 ('b7100000-0000-4000-8000-000000000002','b6100000-0000-4000-8000-000000000005',
 'b5100000-0000-4000-8000-000000000001','b4100000-0000-4000-8000-000000000001','confirmed','early-message');

select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claim.sub','b1100000-0000-4000-8000-000000000001',true);
create temp table read_result as select pg_temp.read_receipts() as value;
select extensions.is((select (value->>'unique_delivered_messages')::integer from read_result),
 2,'Distinct current message metrics do not double-count duplicated contacts or old attempts');
select extensions.is((select (value->>'unique_read_messages')::integer from read_result),
 1,'Read count is one unique current message');
select extensions.is((select receipt->>'receipt_key' from read_result,jsonb_array_elements(value->'contacts') receipt
 where receipt->>'contact_id'='b6100000-0000-4000-8000-000000000003'),
 null::text,'Same message ID on another device has no receipt');
select extensions.is((select receipt->>'delivered_observed_at' from read_result,jsonb_array_elements(value->'contacts') receipt
 where receipt->>'contact_id'='b6100000-0000-4000-8000-000000000004'),
 null::text,'Historical attempt does not certify a different current contact message');
select extensions.ok((select receipt->>'delivered_observed_at' is not null from read_result,jsonb_array_elements(value->'attempts') receipt
 where receipt->>'attempt_id'='b7100000-0000-4000-8000-000000000001'),
 'Historical attempt remains independently visible');
select extensions.ok((select receipt->>'delivered_observed_at' is not null from read_result,jsonb_array_elements(value->'contacts') receipt
 where receipt->>'contact_id'='b6100000-0000-4000-8000-000000000005'),
 'Early receipt correlates immediately on the first read after contact commit');
select extensions.ok((select receipt->>'delivered_observed_at' is not null from read_result,jsonb_array_elements(value->'attempts') receipt
 where receipt->>'attempt_id'='b7100000-0000-4000-8000-000000000002'),
 'Early receipt also correlates after attempt persistence');
select extensions.ok((select value::text not like '%shared-current-message%' from read_result),
 'Read model exposes no raw provider ID');
select extensions.is(jsonb_array_length(public.eva_blast_receipts_read(
 'b5100000-0000-4000-8000-000000000001','{}'::uuid[])->'contacts'),0,
 'Empty displayed page returns no contacts');
select extensions.throws_ok($q$select public.eva_blast_receipts_read(
 'b5100000-0000-4000-8000-000000000001',array_fill(gen_random_uuid(),array[1001]))$q$,
 '22023','receipt_read_invalid_request','Read page bound is enforced server-side');

select set_config('request.jwt.claim.sub','b1100000-0000-4000-8000-000000000002',true);
select extensions.throws_ok('select pg_temp.read_receipts()',
 '42501','receipt_read_not_authorized','An unrelated administrator does not acquire creator or audited-owner access');
select set_config('request.jwt.claim.sub','b1100000-0000-4000-8000-000000000003',true);
select extensions.lives_ok('select pg_temp.read_receipts()',
 'Audited singleton owner retains the established active-company read exception');
select set_config('request.jwt.claim.sub','b1100000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claim.role','service_role',true);
update public.profiles set active=false where id='b1100000-0000-4000-8000-000000000001';
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.throws_ok('select pg_temp.read_receipts()',
 '42501','receipt_read_not_authorized','Inactive profile cannot read receipts');
select set_config('request.jwt.claim.role','service_role',true);
update public.profiles set active=true where id='b1100000-0000-4000-8000-000000000001';
select set_config('request.jwt.claim.role','authenticated',true);

-- Prove the portal gate is honored even in a clean schema without legacy
-- portal helpers. The negative fixture and function replacement are rolled back.
create temp table portal_definition as select pg_get_functiondef('public.eva_assert_portal_session_if_enforced()'::regprocedure) as definition;
create or replace function public.eva_assert_portal_session_if_enforced() returns boolean
language sql stable security definer set search_path=pg_catalog as $$ select false; $$;
select extensions.throws_ok('select pg_temp.read_receipts()',
 '42501','receipt_read_not_authorized','Portal-session denial cannot be bypassed by the receipt reader');
do $$ begin execute (select definition from portal_definition); end; $$;

select extensions.ok(not exists(select to_jsonb(c) from public.blast_campaigns c except select row from campaign_before),
 'Recording and reading receipts never resumes or changes campaigns');
select extensions.ok(not exists(select to_jsonb(c) from public.blast_contacts c join contacts_before b using(id) except select row from contacts_before),
 'All original contact fields including delivery_unknown and leases are unchanged');
select extensions.ok(not exists(select to_jsonb(a) from public.blast_delivery_attempts a where a.id='b7100000-0000-4000-8000-000000000001' except select row from attempt_before),
 'Historical attempt outcome is unchanged');
select extensions.is((select count(*)::integer from public.agent_message_jobs),0,
 'No reply or dispatch jobs were created');
select * from extensions.finish();
rollback;
