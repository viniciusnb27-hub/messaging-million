-- A reply from a campaign contact routes to the campaign agent until the tenant
-- executes a conversation history reset; contacts sent before that reset no
-- longer reuse the old campaign, contacts sent after it still do, and another
-- tenant's reset changes nothing. All fixtures are synthetic and rolled back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id,email) values
 ('c1000000-0000-4000-8000-000000000001','reset-cutoff-owner@example.invalid');
-- Production only accepts agent owners with an active EVA profile
-- (private.crm_agent_company_access -> private.eva_profile_is_active).
insert into public.profiles(id,name,active) values
 ('c1000000-0000-4000-8000-000000000001','Reset cutoff owner',true)
on conflict (id) do update set active=true;
insert into public.crm_empresas(id,name,slug) values
 ('c1100000-0000-4000-8000-000000000001','Reset cutoff fixture','reset-cutoff-fixture'),
 ('c1100000-0000-4000-8000-000000000002','Reset cutoff other','reset-cutoff-other');
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('c1100000-0000-4000-8000-000000000001', 'c1000000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status) values
 ('c1200000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000001',
  'c1100000-0000-4000-8000-000000000001','Reset cutoff campaign agent','prospecting','active');
insert into public.devices(id,user_id,name,instance_name,provider,status) values
 ('c1300000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000001',
  'Reset cutoff chip','resetcutoffchip1','uazapi','connected');
insert into public.device_empresa_assignments(device_id,empresa_id) values
 ('c1300000-0000-4000-8000-000000000001','c1100000-0000-4000-8000-000000000001');
insert into public.blast_campaigns(id,agent_id,user_id,empresa_id,name,status) values
 ('c1400000-0000-4000-8000-000000000001','c1200000-0000-4000-8000-000000000001',
  'c1000000-0000-4000-8000-000000000001','c1100000-0000-4000-8000-000000000001','Old campaign','paused');
insert into public.blast_contacts(id,campaign_id,phone,status,sent_device_id,sent_at) values
 ('c1500000-0000-4000-8000-000000000001','c1400000-0000-4000-8000-000000000001','5511988880001','sent',
  'c1300000-0000-4000-8000-000000000001',now()-interval '2 days');
-- A campaign reply needs the campaign agent actively bound to the chip and a live
-- campaign reply scope (20261024260000_eva_inbound_campaign_reply_eligibility).
insert into public.agent_devices(agent_id,device_id,lifecycle) values
 ('c1200000-0000-4000-8000-000000000001','c1300000-0000-4000-8000-000000000001','active');
insert into private.eva_whatsapp_agent_reply_scopes(empresa_id,device_id,agent_id,route_kind,campaign_id,
  active,expires_at,max_attempts,reason) values
 ('c1100000-0000-4000-8000-000000000001','c1300000-0000-4000-8000-000000000001',
  'c1200000-0000-4000-8000-000000000001','campaign_reply','c1400000-0000-4000-8000-000000000001',
  true,now()+interval '1 day',10,'Synthetic reset cutoff campaign scope');

create function pg_temp.route(p_phone text) returns text language sql as $$
 select route_reason from public.resolve_inbound_route('c1300000-0000-4000-8000-000000000001',p_phone) $$;
create function pg_temp.reset(p_empresa uuid,p_key text) returns void language sql as $$
 insert into public.eva_commands(empresa_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
  required_capability,risk_class,external_effect,dry_run,reason_code,actor_user_id,approved_by,approved_at)
 values(p_empresa,'conversation.history.reset','conversation_history',p_empresa,p_key,'{}'::jsonb,'EXECUTED',
  '*','HIGH',false,false,'CONVERSATION_HISTORY_RESET','c1000000-0000-4000-8000-000000000001',
  'c1000000-0000-4000-8000-000000000001',now()) $$;

select extensions.is(pg_temp.route('+55 (11) 98888-0001'),'blast',
 'before any reset a campaign reply routes to the campaign agent');

select pg_temp.reset('c1100000-0000-4000-8000-000000000002','reset-cutoff-other-0001');
select extensions.is(pg_temp.route('5511988880001'),'blast',
 'another tenant''s history reset does not cut this tenant''s campaign');

select pg_temp.reset('c1100000-0000-4000-8000-000000000001','reset-cutoff-own-0001');
select extensions.isnt(pg_temp.route('5511988880001'),'blast',
 'a contact sent before the tenant''s history reset no longer reuses the old campaign');

insert into public.blast_contacts(id,campaign_id,phone,status,sent_device_id,sent_at) values
 ('c1500000-0000-4000-8000-000000000002','c1400000-0000-4000-8000-000000000001','5511988880002','sent',
  'c1300000-0000-4000-8000-000000000001',now()+interval '1 minute');
select extensions.is(pg_temp.route('5511988880002'),'blast',
 'a contact sent after the reset still routes to its campaign');

select extensions.ok(position('conversation.history.reset' in
 pg_get_functiondef('public.resolve_inbound_route(uuid,text)'::regprocedure))>0,
 'the deployed resolver carries the history reset cutoff');
select extensions.ok(not has_function_privilege('anon','public.resolve_inbound_route(uuid,text)','EXECUTE')
 and not has_function_privilege('authenticated','public.resolve_inbound_route(uuid,text)','EXECUTE'),
 'the resolver stays closed to anon and authenticated');

select * from extensions.finish();
rollback;
