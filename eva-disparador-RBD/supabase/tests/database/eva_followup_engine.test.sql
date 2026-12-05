-- Synthetic database contract only: no patient, provider, or production data.
-- Frente 5 (20261025190400): motor de follow-up por template, tudo desligado.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok(not has_table_privilege('authenticated','private.eva_followup_touches','select')
  and not has_table_privilege('service_role','private.eva_followup_touches','select')
  and not has_table_privilege('service_role','private.eva_followup_settings','select')
  and not has_table_privilege('service_role','private.eva_followup_templates','select'),
  'followup tables have no API access');
select ok((select bool_and(relrowsecurity) from pg_class where oid in
  ('private.eva_followup_settings'::regclass,'private.eva_followup_templates'::regclass,
   'private.eva_followup_touches'::regclass)),'followup tables keep RLS');
select ok(has_function_privilege('service_role','public.eva_followup_candidates(integer)','execute')
  and not has_function_privilege('authenticated','public.eva_followup_candidates(integer)','execute')
  and not has_function_privilege('anon','public.eva_followup_claim(text,integer,text,uuid,uuid,timestamptz)','execute'),
  'engine RPCs are service_role only');
select ok(not has_function_privilege('service_role','public.eva_followup_settings_set(uuid,boolean,integer,time,time)','execute')
  and has_function_privilege('authenticated','public.eva_followup_settings_set(uuid,boolean,integer,time,time)','execute'),
  'owner RPCs are signed-in only');
select is((select count(*)::integer from private.eva_followup_templates where empresa_id is null
  and touch_kind in ('lead_no_reply','proposal_pending','signup_incomplete','payment_abandoned')),8,
  'eight default templates');
select is((select count(*)::integer from private.eva_followup_settings where enabled),0,'no company starts enabled');

-- Synthetic company, agent, chip and a conversation waiting for the customer.
insert into public.crm_empresas(id,name,slug) values ('f5000000-0000-4000-8000-000000000001','Synthetic follow-up co','synthetic-followup-co');
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('f5000000-0000-4000-8000-0000000000a1','authenticated','authenticated','followup.owner@example.invalid',now(),now());
insert into public.profiles(id,name,active) values ('f5000000-0000-4000-8000-0000000000a1','Synthetic owner',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values ('f5000000-0000-4000-8000-000000000001','f5000000-0000-4000-8000-0000000000a1','admin',true);
insert into public.agents(id,user_id,name,status)
 values ('f5000000-0000-4000-8000-0000000000b1','f5000000-0000-4000-8000-0000000000a1','Synthetic agent','active');
insert into public.devices(id,user_id,name,instance_name,status)
 values ('f5000000-0000-4000-8000-0000000000c1','f5000000-0000-4000-8000-0000000000a1','Synthetic chip','synthetic-f5-chip','connected');
insert into public.conversations(id,agent_id,device_id,contact_number,contact_name,empresa_id,last_message_at,created_at)
 values ('f5000000-0000-4000-8000-0000000000d1','f5000000-0000-4000-8000-0000000000b1',
   'f5000000-0000-4000-8000-0000000000c1','5541999990001','Maria Silva',
   'f5000000-0000-4000-8000-000000000001',now()-interval '2 hours',now()-interval '3 hours');
insert into public.messages(conversation_id,role,content,created_at) values
 ('f5000000-0000-4000-8000-0000000000d1','user','Oi',now()-interval '150 minutes'),
 ('f5000000-0000-4000-8000-0000000000d1','assistant','Olá! Como posso ajudar?',now()-interval '149 minutes');

set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select count(*)::integer from public.eva_followup_candidates(50)),0,'nothing is due while disabled');

-- Enable with every hour of every day open, so the check does not depend on the clock.
reset role;
insert into private.eva_followup_settings(empresa_id,enabled,business_start,business_end,business_days)
 values ('f5000000-0000-4000-8000-000000000001',true,'00:00','23:59','{1,2,3,4,5,6,7}');
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);

select is((select touch_kind||':'||step_no from public.eva_followup_candidates(50)),'lead_no_reply:1',
  'first lead follow-up is due after 1h without an answer');
select is((select vars->>'nome' from public.eva_followup_candidates(50)),' Maria','name variable is the first name');
select is(public.eva_followup_engine_enabled_empresas(),array['f5000000-0000-4000-8000-000000000001']::uuid[],
  'legacy cron can see which companies the engine serves');

select ok(public.eva_followup_claim('lead_no_reply',1,'f5000000-0000-4000-8000-0000000000d1',
  'f5000000-0000-4000-8000-000000000001','f5000000-0000-4000-8000-0000000000d1',
  (select anchor_ts from public.eva_followup_candidates(50))) is not null,'first claim wins');
select is((select count(*)::integer from public.eva_followup_candidates(50)),0,'minimum gap holds the next step');
select is(public.eva_followup_claim('lead_no_reply',1,'f5000000-0000-4000-8000-0000000000d1',
  'f5000000-0000-4000-8000-000000000001','f5000000-0000-4000-8000-0000000000d1',
  (select m.created_at from public.messages m where m.conversation_id='f5000000-0000-4000-8000-0000000000d1'
    and m.role='user')),null,'duplicate claim returns nothing');

-- A touch that ended SKIPPED (chip down, inactive agent...) leaves the list: it would never be
-- claimed again and used to hold one of the p_limit places, starving newer follow-ups.
reset role;
update private.eva_followup_touches set status='SKIPPED', reason='device_unavailable',
  finished_at=now(), created_at=now()-interval '10 minutes';
update private.eva_followup_settings set min_gap_minutes=5 where empresa_id='f5000000-0000-4000-8000-000000000001';
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select count(*)::integer from public.eva_followup_candidates(50)),0,
  'a skipped touch is not offered again');

-- Closed days send nothing.
reset role;
delete from private.eva_followup_touches;
update private.eva_followup_settings set business_days='{}' where empresa_id='f5000000-0000-4000-8000-000000000001';
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select count(*)::integer from public.eva_followup_candidates(50)),0,'closed days send nothing');

-- An inactive template is never used.
reset role;
update private.eva_followup_settings set business_days='{1,2,3,4,5,6,7}' where empresa_id='f5000000-0000-4000-8000-000000000001';
update private.eva_followup_templates set active=false where touch_kind='lead_no_reply' and step_no=1;
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select count(*)::integer from public.eva_followup_candidates(50)),0,'inactive template sends nothing');

reset role;
set local role anon;
select throws_ok($$select * from public.eva_followup_candidates(1)$$,'42501',null,'anon cannot read candidates');

select * from finish();
rollback;
