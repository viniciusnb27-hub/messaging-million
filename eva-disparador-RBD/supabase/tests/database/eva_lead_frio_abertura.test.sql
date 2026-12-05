-- Synthetic database contract only: no patient, provider, or production data.
-- 20261026270000: abertura por template, follow-up 15 min/2 h/24 h e oferta do plano para o
-- lead de anúncio, atrás da flag eva.ad_lead_approach e do liga/desliga por campanha.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok((select not enabled from private.eva_feature_flag_defaults where flag_key = 'eva.ad_lead_approach'),
  'flag starts off');
select ok((select bool_and(relrowsecurity) from pg_class where oid in
  ('public.eva_ad_lead_campaigns'::regclass, 'public.eva_ad_lead_openings'::regclass)),
  'ad lead tables keep RLS');
select ok(not has_table_privilege('anon', 'public.eva_ad_lead_openings', 'select')
  and not has_table_privilege('authenticated', 'public.eva_ad_lead_openings', 'insert'),
  'openings are written only by the service');
select ok(has_function_privilege('service_role', 'public.eva_ad_lead_opening_register(uuid,text,text,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_ad_lead_opening_register(uuid,text,text,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_ad_lead_context(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.eva_ad_lead_variant_results(uuid,timestamptz)', 'execute'),
  'register and context are service_role only');
select ok(not (select prosecdef from pg_proc where oid = 'public.eva_ad_lead_variant_results(uuid,timestamptz)'::regprocedure)
  and not (select prosecdef from pg_proc where oid = 'public.eva_ad_lead_campaign_set(uuid,text,boolean,text,text)'::regprocedure),
  'screen RPCs are SECURITY INVOKER');
select is((select count(*)::integer from private.eva_followup_templates
            where empresa_id is null and touch_kind = 'ad_lead_opener' and active), 3,
  'three opener variants for the A/B test');

-- Synthetic company, agent, chip and a fresh conversation for a lead from an ad.
insert into public.crm_empresas(id,name,slug) values ('f7000000-0000-4000-8000-000000000001','Synthetic ad lead co','synthetic-ad-lead-co');
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('f7000000-0000-4000-8000-0000000000a1','authenticated','authenticated','adlead.owner@example.invalid',now(),now());
insert into public.profiles(id,name,active) values ('f7000000-0000-4000-8000-0000000000a1','Synthetic owner',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values ('f7000000-0000-4000-8000-000000000001','f7000000-0000-4000-8000-0000000000a1','admin',true);
insert into public.agents(id,user_id,name,status)
 values ('f7000000-0000-4000-8000-0000000000b1','f7000000-0000-4000-8000-0000000000a1','Synthetic agent','active');
insert into public.devices(id,user_id,name,instance_name,status)
 values ('f7000000-0000-4000-8000-0000000000c1','f7000000-0000-4000-8000-0000000000a1','Synthetic chip','synthetic-f7-chip','connected');
insert into public.conversations(id,agent_id,device_id,contact_number,contact_name,empresa_id,last_message_at,created_at) values
 ('f7000000-0000-4000-8000-0000000000d1','f7000000-0000-4000-8000-0000000000b1','f7000000-0000-4000-8000-0000000000c1',
  '5541999970001','Maria Silva','f7000000-0000-4000-8000-000000000001',null,now() - interval '1 minute'),
 ('f7000000-0000-4000-8000-0000000000d2','f7000000-0000-4000-8000-0000000000b1','f7000000-0000-4000-8000-0000000000c1',
  '5541999970002','João Lima','f7000000-0000-4000-8000-000000000001',null,now() - interval '1 minute');
insert into private.eva_followup_settings(empresa_id,enabled,business_start,business_end,business_days)
 values ('f7000000-0000-4000-8000-000000000001',true,'00:00','23:59','{1,2,3,4,5,6,7}');

set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_ad_lead_opening_register('f7000000-0000-4000-8000-0000000000d1','meta_ads','consulta-gratis-cwb')->>'status',
  'FLAG_OFF', 'flag off: nothing is recorded');
select is((select count(*)::integer from public.eva_ad_lead_openings), 0, 'no opening while the flag is off');

reset role;
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values ('f7000000-0000-4000-8000-000000000001','eva.ad_lead_approach',true);
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_ad_lead_opening_register('f7000000-0000-4000-8000-0000000000d2','landing_page','pagina-sem-cadastro')->>'status',
  'CAMPAIGN_OFF', 'unknown campaign stays off');
select is((select count(*)::integer from public.eva_followup_candidates(50) where conv_id = 'f7000000-0000-4000-8000-0000000000d2'),
  0, 'a campaign that is off sends nothing');

-- The owner turns the campaign on (RLS: admin of the company).
reset role;
set local role authenticated;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"f7000000-0000-4000-8000-0000000000a1"}',true);
select lives_ok($$select public.eva_ad_lead_campaign_set('f7000000-0000-4000-8000-000000000001','Consulta-Gratis-CWB',true,
  'Consulta grátis Curitiba','sua consulta grátis')$$, 'admin turns the campaign on');
select is((select enabled from public.eva_ad_lead_campaigns where campaign_key = 'consulta-gratis-cwb'), true,
  'campaign key is normalised and enabled');

reset role;
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_ad_lead_opening_register('f7000000-0000-4000-8000-0000000000d1','meta_ads','consulta-gratis-cwb')->>'status',
  'PENDING', 'enabled campaign: the opening is pending');
select ok((select variant between 1 and 3 from public.eva_ad_lead_openings
            where conversation_id = 'f7000000-0000-4000-8000-0000000000d1'), 'a variant is drawn and recorded');
select is((public.eva_ad_lead_opening_register('f7000000-0000-4000-8000-0000000000d1','meta_ads','consulta-gratis-cwb')->>'duplicate')::boolean,
  true, 'register is idempotent per conversation');

select is((select touch_kind || ':' || step_no from public.eva_followup_candidates(50)
            where conv_id = 'f7000000-0000-4000-8000-0000000000d1'),
  'ad_lead_opener:' || (select variant from public.eva_ad_lead_openings
                         where conversation_id = 'f7000000-0000-4000-8000-0000000000d1'),
  'the first message is the drawn variant, with no LLM');
select is((select vars->>'campanha' || '|' || (vars->>'oferta') || '|' || (vars->>'nome')
             from public.eva_followup_candidates(50) where conv_id = 'f7000000-0000-4000-8000-0000000000d1'),
  'Consulta grátis Curitiba|sua consulta grátis| Maria', 'name, campaign and offer reach the template');
select is((public.eva_ad_lead_context('f7000000-0000-4000-8000-0000000000d1')->>'campaign'),
  'Consulta grátis Curitiba', 'process-message reads the campaign');

-- The opener goes out; 20 minutes later the lead has not answered: the 15-minute step is due
-- even with the 45-minute minimum gap of the generic follow-ups.
select ok(public.eva_followup_claim('ad_lead_opener',
  (select variant from public.eva_ad_lead_openings where conversation_id = 'f7000000-0000-4000-8000-0000000000d1'),
  (select id::text from public.eva_ad_lead_openings where conversation_id = 'f7000000-0000-4000-8000-0000000000d1'),
  'f7000000-0000-4000-8000-000000000001','f7000000-0000-4000-8000-0000000000d1',
  (select created_at from public.eva_ad_lead_openings where conversation_id = 'f7000000-0000-4000-8000-0000000000d1')) is not null,
  'opener claim wins');
reset role;
update public.eva_ad_lead_openings set created_at = now() - interval '20 minutes'
 where conversation_id = 'f7000000-0000-4000-8000-0000000000d1';
update private.eva_followup_touches set status = 'SENT', created_at = now() - interval '20 minutes',
  anchor_at = now() - interval '20 minutes';
insert into public.messages(conversation_id,role,content,created_at) values
 ('f7000000-0000-4000-8000-0000000000d1','assistant','Oi Maria, vi que você pediu sua consulta grátis.',now() - interval '20 minutes');
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select string_agg(touch_kind || ':' || step_no, ',') from public.eva_followup_candidates(50)
            where conv_id = 'f7000000-0000-4000-8000-0000000000d1'),
  'ad_lead_no_reply:1', 'no answer after 15 minutes: first ad follow-up, and no generic lead_no_reply');

-- Two hours: the second step.
select ok(public.eva_followup_claim('ad_lead_no_reply',1,
  (select id::text from public.eva_ad_lead_openings where conversation_id = 'f7000000-0000-4000-8000-0000000000d1'),
  'f7000000-0000-4000-8000-000000000001','f7000000-0000-4000-8000-0000000000d1',
  (select created_at from public.eva_ad_lead_openings where conversation_id = 'f7000000-0000-4000-8000-0000000000d1')) is not null,
  'first ad follow-up claimed');
select is((select count(*)::integer from public.eva_followup_candidates(50)
            where conv_id = 'f7000000-0000-4000-8000-0000000000d1'), 0, 'the 2-hour step waits');
reset role;
update public.eva_ad_lead_openings set created_at = now() - interval '3 hours'
 where conversation_id = 'f7000000-0000-4000-8000-0000000000d1';
update private.eva_followup_touches set status = 'SENT', anchor_at = now() - interval '3 hours',
  created_at = now() - interval '2 hours';
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select touch_kind || ':' || step_no from public.eva_followup_candidates(50)
            where conv_id = 'f7000000-0000-4000-8000-0000000000d1'),
  'ad_lead_no_reply:2', 'no answer after 2 hours: second ad follow-up');

-- The lead did the free consultation: plan offer, once.
reset role;
delete from private.eva_followup_touches where touch_kind = 'ad_lead_no_reply';
insert into public.messages(conversation_id,role,content,created_at) values
 ('f7000000-0000-4000-8000-0000000000d1','user','sim',now() - interval '2 hours'),
 ('f7000000-0000-4000-8000-0000000000d1','assistant','Aqui está o link do portal.',now() - interval '119 minutes');
insert into public.appointments(user_id,agent_id,contact_number,contact_name,start_time,status) values
 ('f7000000-0000-4000-8000-0000000000a1','f7000000-0000-4000-8000-0000000000b1','+55 (41) 99997-0001','Maria Silva',
  now() - interval '1 hour','completed');
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select ok(exists (select 1 from public.eva_followup_candidates(50)
                   where conv_id = 'f7000000-0000-4000-8000-0000000000d1' and touch_kind = 'ad_lead_plan_offer'),
  'after the first consultation the plan is offered');
select is((public.eva_ad_lead_context('f7000000-0000-4000-8000-0000000000d1')->>'trial_used')::boolean, true,
  'process-message knows the free consultation was used');

-- Result of the A/B test measured in sales (#767).
reset role;
insert into public.conversation_outcomes(empresa_id,conversation_id,outcome,amount_cents,source,idempotency_key)
 values ('f7000000-0000-4000-8000-000000000001','f7000000-0000-4000-8000-0000000000d1','won',3990,'manual','synthetic-ad-lead-won');
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select won::integer || ':' || won_amount_cents || ':' || replied
             from public.eva_ad_lead_variant_results('f7000000-0000-4000-8000-000000000001', now() - interval '1 day')
            where campaign_key = 'consulta-gratis-cwb'),
  '1:3990:1', 'variant results count sales, revenue and replies');

-- Flag off again: the generic engine takes the conversation back and the context is empty.
reset role;
update private.eva_feature_flag_overrides set enabled = false where empresa_id = 'f7000000-0000-4000-8000-000000000001';
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_ad_lead_context('f7000000-0000-4000-8000-0000000000d1'), null, 'flag off: no context');
select is((select count(*)::integer from public.eva_followup_candidates(50) where touch_kind like 'ad_lead_%'), 0,
  'flag off: no ad lead touch');

reset role;
set local role anon;
select throws_ok($$select public.eva_ad_lead_opening_register('f7000000-0000-4000-8000-0000000000d1','meta_ads','x')$$,
  '42501', null, 'anon cannot register');

select * from finish();
rollback;
