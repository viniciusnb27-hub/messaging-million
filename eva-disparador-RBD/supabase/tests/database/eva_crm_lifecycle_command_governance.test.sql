begin;

create extension if not exists pgtap with schema extensions;
select plan(24);

set local session_replication_role = replica;
insert into auth.users(id,instance_id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
  ('a1590000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','lifecycle-manager@example.test','not-used',now(),'{}'::jsonb,'{}'::jsonb,now(),now()),
  ('a1590000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000000','authenticated','authenticated','lifecycle-seller-one@example.test','not-used',now(),'{}'::jsonb,'{}'::jsonb,now(),now()),
  ('a1590000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000000','authenticated','authenticated','lifecycle-seller-two@example.test','not-used',now(),'{}'::jsonb,'{}'::jsonb,now(),now())
on conflict(id) do nothing;
set local session_replication_role = origin;

insert into public.profiles(id,name,email,active) values
  ('a1590000-0000-0000-0000-000000000001','Lifecycle manager','lifecycle-manager@example.test',true),
  ('a1590000-0000-0000-0000-000000000002','Lifecycle seller one','lifecycle-seller-one@example.test',true),
  ('a1590000-0000-0000-0000-000000000003','Lifecycle seller two','lifecycle-seller-two@example.test',true)
on conflict(id) do update set active=true;

insert into public.crm_empresas(id,name,slug,active)
values('a1590000-0000-0000-0000-000000000101','CRM lifecycle governance proof','crm-lifecycle-governance-proof',true)
on conflict(id) do update set active=true;
insert into public.crm_empresa_members(empresa_id,user_id,role,permissions,active) values
  ('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000001','admin','{}'::jsonb,true),
  ('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000002','seller','{}'::jsonb,true),
  ('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000003','seller','{}'::jsonb,true)
on conflict(empresa_id,user_id) do update set active=true;
insert into public.user_roles(user_id,role) values
  ('a1590000-0000-0000-0000-000000000002','seller'),
  ('a1590000-0000-0000-0000-000000000003','seller')
on conflict do nothing;
insert into private.eva_user_capability_overrides(empresa_id,user_id,capability,effect,reason) values
  ('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000001','sales.pipeline.manage','grant','isolated CRM lifecycle governance manager fixture'),
  ('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000001','sales.proposal.manage','grant','isolated CRM lifecycle governance manager fixture')
on conflict(empresa_id,user_id,capability) do update set effect=excluded.effect,reason=excluded.reason;

insert into public.eva_products(id,code,name,status,launch_mode,sales_enabled)
values('a1590000-0000-0000-0000-000000000201','LIFECYCLE_GOVERNANCE_PROOF','Lifecycle governance proof product','active','internal',true)
on conflict(id) do update set status='active',sales_enabled=true;
insert into public.eva_user_product_access(user_id,empresa_id,product_id,access_status,can_open,can_sell,valid_from) values
  ('a1590000-0000-0000-0000-000000000002','a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000201','enabled',true,true,now()-interval '1 day'),
  ('a1590000-0000-0000-0000-000000000003','a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000201','enabled',true,true,now()-interval '1 day')
on conflict(user_id,empresa_id,product_id) do update set access_status=excluded.access_status,can_sell=excluded.can_sell,valid_from=excluded.valid_from,valid_until=null;

insert into public.pipelines(id,name,owner_id,position,empresa_id)
values('a1590000-0000-0000-0000-000000000301','CRM lifecycle governed pipeline','a1590000-0000-0000-0000-000000000001',0,'a1590000-0000-0000-0000-000000000101');
insert into public.pipeline_stages(id,pipeline_id,name,position,color,empresa_id)
values('a1590000-0000-0000-0000-000000000302','a1590000-0000-0000-0000-000000000301','New',0,'slate','a1590000-0000-0000-0000-000000000101');
insert into public.pipeline_sellers(pipeline_id,seller_id,position,empresa_id) values
  ('a1590000-0000-0000-0000-000000000301','a1590000-0000-0000-0000-000000000002',0,'a1590000-0000-0000-0000-000000000101'),
  ('a1590000-0000-0000-0000-000000000301','a1590000-0000-0000-0000-000000000003',1,'a1590000-0000-0000-0000-000000000101');
insert into public.pipeline_rr_state(pipeline_id,last_index,empresa_id)
values('a1590000-0000-0000-0000-000000000301',-1,'a1590000-0000-0000-0000-000000000101')
on conflict(pipeline_id) do update set last_index=-1,empresa_id=excluded.empresa_id;
insert into private.eva_sales_seller_profiles(empresa_id,seller_user_id,employment_type,max_open_leads,max_new_assignments_per_hour,active) values
  ('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000002','PJ',0,10,true),
  ('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000003','PJ',10,10,true)
on conflict(empresa_id,seller_user_id) do update set employment_type=excluded.employment_type,max_open_leads=excluded.max_open_leads,max_new_assignments_per_hour=excluded.max_new_assignments_per_hour,active=true;
insert into private.eva_sales_seller_routing_presence(empresa_id,seller_user_id,status,updated_at) values
  ('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000002','available',now()),
  ('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000003','available',now())
on conflict(empresa_id,seller_user_id) do update set status=excluded.status,available_until=null,updated_at=excluded.updated_at;
insert into public.crm_lead_intake_queues(id,empresa_id,name,active)
values('a1590000-0000-0000-0000-000000000303','a1590000-0000-0000-0000-000000000101','Lifecycle proof parked queue',true);
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,lifecycle_status,lead_queue_id) values
  ('a1590000-0000-0000-0000-000000000401','a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000301','a1590000-0000-0000-0000-000000000302','Capacity proof customer','active','a1590000-0000-0000-0000-000000000303'),
  ('a1590000-0000-0000-0000-000000000402','a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000301','a1590000-0000-0000-0000-000000000302','Presence proof customer','active','a1590000-0000-0000-0000-000000000303'),
  ('a1590000-0000-0000-0000-000000000403','a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000301','a1590000-0000-0000-0000-000000000302','SLA proof customer','active','a1590000-0000-0000-0000-000000000303'),
  ('a1590000-0000-0000-0000-000000000404','a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000301','a1590000-0000-0000-0000-000000000302','Product proof customer','active','a1590000-0000-0000-0000-000000000303');

select set_config('request.jwt.claims','{"sub":"a1590000-0000-0000-0000-000000000001","role":"authenticated"}',true);
set local role authenticated;

select is(
  public.eva_crm_round_robin_assign('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000401','a1590000-0000-0000-0000-000000000201','capacity-proof')->>'sellerUserId',
  'a1590000-0000-0000-0000-000000000003',
  '[HIGH_RISK:seller_round_robin_presence_capacity_sla] seller at open-lead capacity is excluded from governed round-robin');
reset role;
select is((select routed_product_id from public.crm_leads where id='a1590000-0000-0000-0000-000000000401')::text,'a1590000-0000-0000-0000-000000000201','round-robin persists product context on the canonical CRM lead');
select is((select external_effect from public.eva_commands where idempotency_key='capacity-proof'),false,'round-robin Command Bus record remains internal only');

update private.eva_sales_seller_profiles set max_open_leads=10 where empresa_id='a1590000-0000-0000-0000-000000000101' and seller_user_id='a1590000-0000-0000-0000-000000000002';
update private.eva_sales_seller_routing_presence set status='away' where empresa_id='a1590000-0000-0000-0000-000000000101' and seller_user_id='a1590000-0000-0000-0000-000000000003';
select set_config('request.jwt.claims','{"sub":"a1590000-0000-0000-0000-000000000001","role":"authenticated"}',true);
set local role authenticated;
select is(
  public.eva_crm_round_robin_assign('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000402','a1590000-0000-0000-0000-000000000201','presence-proof')->>'sellerUserId',
  'a1590000-0000-0000-0000-000000000002',
  '[HIGH_RISK:seller_round_robin_presence_capacity_sla] unavailable seller is excluded from governed round-robin');

reset role;
update private.eva_sales_seller_routing_presence set status='available' where empresa_id='a1590000-0000-0000-0000-000000000101' and seller_user_id='a1590000-0000-0000-0000-000000000003';
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,lifecycle_status,assigned_seller_id,next_action_at) values
('a1590000-0000-0000-0000-000000000405','a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000301','a1590000-0000-0000-0000-000000000302','Overdue SLA blocker','active','a1590000-0000-0000-0000-000000000002',now()-interval '1 hour');
update public.pipeline_rr_state set last_index=1 where pipeline_id='a1590000-0000-0000-0000-000000000301';
select set_config('request.jwt.claims','{"sub":"a1590000-0000-0000-0000-000000000001","role":"authenticated"}',true);
set local role authenticated;
select is(
  public.eva_crm_round_robin_assign('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000403','a1590000-0000-0000-0000-000000000201','sla-proof')->>'sellerUserId',
  'a1590000-0000-0000-0000-000000000003',
  '[HIGH_RISK:seller_round_robin_presence_capacity_sla] seller with overdue SLA work is excluded even when next in rotation');

reset role;
update public.eva_user_product_access set access_status='disabled' where empresa_id='a1590000-0000-0000-0000-000000000101' and user_id='a1590000-0000-0000-0000-000000000002' and product_id='a1590000-0000-0000-0000-000000000201';
update public.pipeline_rr_state set last_index=1 where pipeline_id='a1590000-0000-0000-0000-000000000301';
select set_config('request.jwt.claims','{"sub":"a1590000-0000-0000-0000-000000000001","role":"authenticated"}',true);
set local role authenticated;
select is(
  public.eva_crm_round_robin_assign('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000404','a1590000-0000-0000-0000-000000000201','product-proof')->>'sellerUserId',
  'a1590000-0000-0000-0000-000000000003',
  '[HIGH_RISK:seller_round_robin_presence_capacity_sla] seller without enabled product authorization is excluded from routing');
reset role;
select is((select count(*)::integer from public.crm_lead_audit_events where lead_id in ('a1590000-0000-0000-0000-000000000401','a1590000-0000-0000-0000-000000000402','a1590000-0000-0000-0000-000000000403','a1590000-0000-0000-0000-000000000404') and action='lead_round_robin_assigned'),4,'every governed assignment has canonical CRM audit evidence');
select ok(not has_table_privilege('authenticated','private.eva_sales_seller_routing_presence','UPDATE'),'browser role cannot bypass routing presence command');

select set_config('request.jwt.claims','{"sub":"a1590000-0000-0000-0000-000000000001","role":"authenticated"}',true);
set local role authenticated;
select is(
  jsonb_array_length(public.eva_customer_success_schedule_cadence('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000401','2026-08-20 12:00:00+00','a1590000-0000-0000-0000-000000000201')->'commands'),
  4,
  '[HIGH_RISK:customer_cs_cadence_d1_d7_d30_quarterly] CS scheduling materializes all four internal cadence commands');
reset role;
select is((select count(*)::integer from public.eva_operational_records where empresa_id='a1590000-0000-0000-0000-000000000101' and customer_id='a1590000-0000-0000-0000-000000000401' and record_type='CS_TOUCHPOINT'),4,'CS cadence persists four typed operational touchpoints');
select is((select array_agg((metadata->>'cadence') order by due_at) from public.eva_operational_records where empresa_id='a1590000-0000-0000-0000-000000000101' and customer_id='a1590000-0000-0000-0000-000000000401' and record_type='CS_TOUCHPOINT'),array['D1','D7','D30','QUARTERLY']::text[],'CS cadence due dates retain D1 D7 D30 and quarterly semantics');
select is((select bool_and((metadata->>'externalEffects')::boolean=false) from public.eva_operational_records where empresa_id='a1590000-0000-0000-0000-000000000101' and customer_id='a1590000-0000-0000-0000-000000000401' and record_type='CS_TOUCHPOINT'),true,'CS cadence commands declare no external effect');
select set_config('request.jwt.claims','{"sub":"a1590000-0000-0000-0000-000000000001","role":"authenticated"}',true);
set local role authenticated;
select is(
  jsonb_array_length(public.eva_customer_success_schedule_cadence('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000401','2026-08-20 12:00:00+00','a1590000-0000-0000-0000-000000000201')->'commands'),
  4,
  'same CS anchor replays idempotently through the Command Bus');
reset role;
select is((select count(*)::integer from public.eva_operational_records where empresa_id='a1590000-0000-0000-0000-000000000101' and customer_id='a1590000-0000-0000-0000-000000000401' and record_type='CS_TOUCHPOINT'),4,'same CS anchor creates no duplicate touchpoints');

insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,status) values
('a1590000-0000-0000-0000-000000000501','a1590000-0000-0000-0000-000000000101','person','Expansion customer','active');
insert into public.eva_finance_offers(id,empresa_id,name,billing_interval,amount_cents,active) values
('a1590000-0000-0000-0000-000000000502','a1590000-0000-0000-0000-000000000101','Existing service','monthly',10000,true);
insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,source_lead_id,contract_number,status,gross_amount_cents) values
('a1590000-0000-0000-0000-000000000503','a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000501','a1590000-0000-0000-0000-000000000502','a1590000-0000-0000-0000-000000000401','LIFECYCLE-EXPANSION-001','active',10000);
select set_config('request.jwt.claims','{"sub":"a1590000-0000-0000-0000-000000000001","role":"authenticated"}',true);
set local role authenticated;
select is(
  public.eva_crm_create_expansion_opportunity('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000401','a1590000-0000-0000-0000-000000000503','a1590000-0000-0000-0000-000000000201','Expansion from customer need','expansion-proof')->'command'->>'status',
  'EXECUTED',
  '[HIGH_RISK:expansion_creates_new_opportunity] expansion becomes a separate Command Bus opportunity');
reset role;
select is((select count(*)::integer from public.eva_operational_records where empresa_id='a1590000-0000-0000-0000-000000000101' and record_type='EXPANSION_OPPORTUNITY' and customer_id='a1590000-0000-0000-0000-000000000401'),1,'expansion creates one separate CRM operational record');
select is((select offer_id from public.eva_finance_contracts where id='a1590000-0000-0000-0000-000000000503')::text,'a1590000-0000-0000-0000-000000000502','expansion command does not silently mutate the source contract');
select is((select external_effect from public.eva_commands where idempotency_key='expansion-proof'),false,'expansion command remains internal and never initiates a checkout or payment');
select set_config('request.jwt.claims','{"sub":"a1590000-0000-0000-0000-000000000001","role":"authenticated"}',true);
set local role authenticated;
select throws_ok(
  $$select public.eva_crm_round_robin_assign('a1590000-0000-0000-0000-000000000101','a1590000-0000-0000-0000-000000000401','a1590000-0000-0000-0000-000000000201','already-owned')$$,
  '42501',
  'Lead already has an owner; use an authorized transfer instead',
  'round-robin refuses to overwrite a persisted lead owner');

reset role;
select has_function('public','eva_crm_round_robin_assign',array['uuid','uuid','uuid','text'],'governed CRM round-robin RPC exists');
select has_function('public','eva_customer_success_schedule_cadence',array['uuid','uuid','timestamp with time zone','uuid'],'governed CS cadence RPC exists');
select has_function('public','eva_crm_create_expansion_opportunity',array['uuid','uuid','uuid','uuid','text','text'],'governed expansion opportunity RPC exists');
select is((select external_effect from public.eva_command_catalog where command_type='customer.cs.touchpoint.upsert'),false,'CS Command Bus catalog is permanently internal');
select is((select external_effect from public.eva_command_catalog where command_type='crm.expansion.opportunity.create'),false,'expansion Command Bus catalog is permanently internal');

select * from finish();
rollback;
