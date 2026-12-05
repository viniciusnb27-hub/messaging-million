-- Synthetic database contract only: no patient, provider, or production data.
-- Formato 8 (saudação, depois quem fala): sem resposta, sem follow-up.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into public.crm_empresas(id,name,slug) values ('f9000000-0000-4000-8000-000000000001','Synthetic f8 co','synthetic-f8-co');
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('f9000000-0000-4000-8000-0000000000a1','authenticated','authenticated','f8.owner@example.invalid',now(),now());
insert into public.profiles(id,name,active) values ('f9000000-0000-4000-8000-0000000000a1','Synthetic owner',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values ('f9000000-0000-4000-8000-000000000001','f9000000-0000-4000-8000-0000000000a1','admin',true);
insert into public.agents(id,user_id,name,status)
 values ('f9000000-0000-4000-8000-0000000000b1','f9000000-0000-4000-8000-0000000000a1','Synthetic agent','active');
insert into public.devices(id,user_id,name,instance_name,status)
 values ('f9000000-0000-4000-8000-0000000000c1','f9000000-0000-4000-8000-0000000000a1','Synthetic chip','synthetic-f9-chip','connected');
insert into public.conversations(id,agent_id,device_id,contact_number,contact_name,empresa_id,last_message_at,created_at)
 values ('f9000000-0000-4000-8000-0000000000d1','f9000000-0000-4000-8000-0000000000b1',
   'f9000000-0000-4000-8000-0000000000c1','5541999990001','Maria Silva',
   'f9000000-0000-4000-8000-000000000001',now()-interval '2 hours',now()-interval '3 hours');
insert into public.messages(conversation_id,role,content,created_at) values
 ('f9000000-0000-4000-8000-0000000000d1','user','Oi',now()-interval '150 minutes'),
 ('f9000000-0000-4000-8000-0000000000d1','assistant','Olá! Como posso ajudar?',now()-interval '149 minutes');
insert into private.eva_followup_settings(empresa_id,enabled,business_start,business_end,business_days)
 values ('f9000000-0000-4000-8000-000000000001',true,'00:00','23:59','{1,2,3,4,5,6,7}');
insert into public.blast_campaigns(id,agent_id,user_id,name)
 values ('f9000000-0000-4000-8000-0000000000e1','f9000000-0000-4000-8000-0000000000b1','f9000000-0000-4000-8000-0000000000a1','Synthetic f8 campaign');
insert into public.blast_contacts(id,campaign_id,phone)
 values ('f9000000-0000-4000-8000-0000000000f1','f9000000-0000-4000-8000-0000000000e1','+55 (41) 99999-0001');

set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select count(*)::integer from public.eva_followup_candidates(50)),1,'baseline: follow-up is due');

reset role;
-- Envio DEPOIS das mensagens da conversa: nenhuma resposta do cliente depois do envio.
insert into public.eva_mv_composicoes(empresa_id,campaign_id,contact_id,segmento_slug,formato,seed,registro,peca_ids,simhash,texto_hash,enviado_em)
 values ('f9000000-0000-4000-8000-000000000001','f9000000-0000-4000-8000-0000000000e1','f9000000-0000-4000-8000-0000000000f1',
   'mei_generico',8,'seed','{}'::jsonb,'{}','0','0',now()-interval '100 minutes');
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select count(*)::integer from public.eva_followup_candidates(50)),0,'format 8 without a reply gets no follow-up');

reset role;
-- respondeu_em continua nulo (não é confiável), mas o cliente escreveu depois do envio.
update public.eva_mv_composicoes set enviado_em = now()-interval '200 minutes' where contact_id = 'f9000000-0000-4000-8000-0000000000f1';
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select count(*)::integer from public.eva_followup_candidates(50)),1,'a user message after the send counts as a reply');

reset role;
update public.eva_mv_composicoes set enviado_em = now()-interval '100 minutes', formato = 5 where contact_id = 'f9000000-0000-4000-8000-0000000000f1';
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select count(*)::integer from public.eva_followup_candidates(50)),1,'other formats keep their follow-up');

select ok(pg_get_functiondef('public.eva_followup_candidates(integer)'::regprocedure) like '%with f8 as materialized%'
  and pg_get_functiondef('public.eva_followup_candidates(integer)'::regprocedure) like '%lead_no_reply%'
  and pg_get_functiondef('public.eva_followup_candidates(integer)'::regprocedure) like '%eva_venda_autonoma_candidates%',
  'filter is precomputed once and limited to prospecting touches');

select ok(has_function_privilege('service_role','public.eva_followup_candidates(integer)','execute')
  and not has_function_privilege('authenticated','public.eva_followup_candidates(integer)','execute'),
  'RPC stays service_role only');

select * from finish();
rollback;
