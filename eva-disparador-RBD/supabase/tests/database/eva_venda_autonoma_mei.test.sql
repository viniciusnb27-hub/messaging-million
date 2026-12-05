-- Synthetic database contract only: no patient, provider, or production data.
-- Escala S3 (20261031140100): venda autônoma MEI/PF atrás da flag eva.venda_autonoma_mei (OFF).
-- Contexto do turno, toque de oferta do plano depois da consulta grátis e boas-vindas depois do
-- pagamento confirmado e da ativação conferida na LSX, pelo motor de follow-up já existente.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Superfície e padrões.
select ok(has_function_privilege('service_role','public.eva_venda_autonoma_context(uuid)','execute')
  and not has_function_privilege('authenticated','public.eva_venda_autonoma_context(uuid)','execute')
  and not has_function_privilege('anon','public.eva_venda_autonoma_context(uuid)','execute'),
  'context is service_role only');
select ok(not has_function_privilege('authenticated','private.eva_venda_autonoma_candidates(integer)','execute')
  and not has_function_privilege('anon','private.eva_venda_autonoma_candidates(integer)','execute'),
  'candidate source is not an API surface');
select ok(has_function_privilege('service_role','public.eva_followup_candidates(integer)','execute')
  and not has_function_privilege('authenticated','public.eva_followup_candidates(integer)','execute'),
  'followup candidates stay service_role only');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.venda_autonoma_mei'),false,
  'flag is born OFF');
select is((select count(*)::integer from private.eva_followup_templates
  where empresa_id is null and touch_kind in ('venda_plan_offer','venda_welcome')),2,'two default texts');
select ok((select body from private.eva_followup_templates where empresa_id is null and touch_kind='venda_plan_offer')
  like '%responda SAIR%','plan offer carries the opt-out instruction');
select ok(pg_get_functiondef('public.eva_followup_candidates(integer)'::regprocedure) like '%eva_followup_payment_reminders%'
  and pg_get_functiondef('public.eva_followup_candidates(integer)'::regprocedure) like '%eva_venda_autonoma_candidates%'
  and pg_get_functiondef('public.eva_followup_candidates(integer)'::regprocedure) like '%eva_contact_whatsapp_blocked%',
  'public candidates keep N1 reminders and opt-out filter and add the new source');

-- Fixtures sintéticas (chaves estrangeiras desligadas só para montar recibos e sincronizações).
set local session_replication_role = replica;
insert into public.crm_empresas(id,name,slug) values ('c3000000-0000-4000-8000-000000000001','Synthetic s3 co','synthetic-s3-co');
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('c3000000-0000-4000-8000-0000000000a1','authenticated','authenticated','s3.owner@example.invalid',now(),now());
insert into public.agents(id,user_id,name,status) values ('c3000000-0000-4000-8000-0000000000b1','c3000000-0000-4000-8000-0000000000a1','Synthetic agent','active');
insert into public.devices(id,user_id,name,instance_name,status) values
 ('c3000000-0000-4000-8000-0000000000c1','c3000000-0000-4000-8000-0000000000a1','Synthetic chip','synthetic-s3-chip','connected');
-- d1 Ana: pagou e foi ativada. d2 Bia: pagou e a LSX ainda não confirmou. d3 Carla: fez a
-- consulta grátis ontem e não assinou. d4 Duda: tem cobrança aberta.
insert into public.conversations(id,agent_id,device_id,contact_number,contact_name,empresa_id,last_message_at,created_at) values
 ('c3000000-0000-4000-8000-0000000000d1','c3000000-0000-4000-8000-0000000000b1','c3000000-0000-4000-8000-0000000000c1','5541999930001','Ana Souza','c3000000-0000-4000-8000-000000000001',now()-interval '3 hours',now()-interval '3 days'),
 ('c3000000-0000-4000-8000-0000000000d2','c3000000-0000-4000-8000-0000000000b1','c3000000-0000-4000-8000-0000000000c1','5541999930002','Bia Lima','c3000000-0000-4000-8000-000000000001',now()-interval '3 hours',now()-interval '3 days'),
 ('c3000000-0000-4000-8000-0000000000d3','c3000000-0000-4000-8000-0000000000b1','c3000000-0000-4000-8000-0000000000c1','5541999930003','Carla Dias','c3000000-0000-4000-8000-000000000001',now()-interval '1 day',now()-interval '3 days'),
 ('c3000000-0000-4000-8000-0000000000d4','c3000000-0000-4000-8000-0000000000b1','c3000000-0000-4000-8000-0000000000c1','5541999930004','Duda Reis','c3000000-0000-4000-8000-000000000001',now()-interval '1 hour',now()-interval '3 days');
insert into public.messages(conversation_id,role,content,created_at) values
 ('c3000000-0000-4000-8000-0000000000d4','user','oi',now()-interval '30 hours'),
 ('c3000000-0000-4000-8000-0000000000d4','assistant','Pelo link abaixo você faz seu cadastro: https://p.example/entrada-clinica?challenge=x',now()-interval '30 hours'),
 ('c3000000-0000-4000-8000-0000000000d4','user','voltei',now()-interval '1 minute');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('c3000000-0000-4000-8000-0000000000e1','c3000000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),'Ana Souza','5541999930001'),
 ('c3000000-0000-4000-8000-0000000000e2','c3000000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),'Bia Lima','5541999930002'),
 ('c3000000-0000-4000-8000-0000000000e3','c3000000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),'Carla Dias','5541999930003');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,phone,legacy_source,legacy_id) values
 ('c3000000-0000-4000-8000-0000000000f1','c3000000-0000-4000-8000-000000000001','person','Ana Souza','5541999930001','test','s3-cu-a'),
 ('c3000000-0000-4000-8000-0000000000f2','c3000000-0000-4000-8000-000000000001','person','Bia Lima','5541999930002','test','s3-cu-b'),
 ('c3000000-0000-4000-8000-0000000000f4','c3000000-0000-4000-8000-000000000001','person','Duda Reis','5541999930004','test','s3-cu-d');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id) values
 ('c3000000-0000-4000-8000-000000000101','c3000000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-0000000000f1','c3000000-0000-4000-8000-0000000000e1','s3-a','active',3990,'test','s3-ct-a'),
 ('c3000000-0000-4000-8000-000000000102','c3000000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-0000000000f2','c3000000-0000-4000-8000-0000000000e2','s3-b','active',3990,'test','s3-ct-b'),
 ('c3000000-0000-4000-8000-000000000104','c3000000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-0000000000f4',null,'s3-d','draft',3990,'test','s3-ct-d');
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id) values
 ('c3000000-0000-4000-8000-000000000201','c3000000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-000000000101',1,current_date,3990,'paid','test','s3-in-a'),
 ('c3000000-0000-4000-8000-000000000202','c3000000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-000000000102',1,current_date,3990,'paid','test','s3-in-b'),
 ('c3000000-0000-4000-8000-000000000204','c3000000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-000000000104',1,current_date,3990,'pending','test','s3-in-d');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at,created_at) values
 ('c3000000-0000-4000-8000-000000000301','c3000000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-000000000201','asaas','s3-pay-a','confirmed',3990,now()-interval '2 hours',now()-interval '3 hours'),
 ('c3000000-0000-4000-8000-000000000302','c3000000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-000000000202','asaas','s3-pay-b','confirmed',3990,now()-interval '2 hours',now()-interval '3 hours'),
 ('c3000000-0000-4000-8000-000000000304','c3000000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-000000000204','asaas','s3-pay-d','pending',3990,null,now()-interval '5 hours');
-- Ativação conferida na LSX só para a Ana (sincronização VERIFIED como PAGANTE, depois do pagamento).
insert into private.eva_clinic_financial_syncs(id,empresa_id,product_id,client_id,actor_user_id,native_session_id,proof_hash,cpf_sha256,
  config_sha256,financial_version,financial_state,status,consent_command_id,dispatch_command_id,receipt_command_id,provider_patient_id,tag_id,receipt_hash,updated_at) values
 (gen_random_uuid(),'c3000000-0000-4000-8000-000000000001',gen_random_uuid(),'c3000000-0000-4000-8000-0000000000e1','c3000000-0000-4000-8000-0000000000a1',
  gen_random_uuid(),repeat('a',64),repeat('b',64),repeat('c',64),repeat('d',64),'{"financialStatus":"PAGANTE","billingMode":"MONTHLY"}','VERIFIED',
  gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),'123','203',repeat('e',64),now()-interval '1 hour'),
 -- A da Bia é da degustação (não conta como ativação do plano pago).
 (gen_random_uuid(),'c3000000-0000-4000-8000-000000000001',gen_random_uuid(),'c3000000-0000-4000-8000-0000000000e2','c3000000-0000-4000-8000-0000000000a1',
  gen_random_uuid(),repeat('a',64),repeat('b',64),repeat('c',64),repeat('f',64),'{"financialStatus":"PAGANTE","billingMode":"TRIAL"}','VERIFIED',
  gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),'124','203',repeat('e',64),now()-interval '1 hour');
-- Carla terminou a consulta grátis há 20 h.
insert into private.eva_clinic_consultation_terminal_receipts(attempt_id,empresa_id,product_id,client_id,consultation_code,status,ended_at,
  receipt_hash,doctor_cpf_hash,doctor_crm_hash,command_id) values
 (gen_random_uuid(),'c3000000-0000-4000-8000-000000000001',gen_random_uuid(),'c3000000-0000-4000-8000-0000000000e3','s3-consulta-1','FINISHED',
  now()-interval '20 hours',repeat('1',64),repeat('2',64),repeat('3',64),gen_random_uuid());
set local session_replication_role = origin;

-- Relógio controlado: um fuso onde agora é meio-dia.
create temp table s3_zone as select
  (select name from pg_timezone_names where name like 'Etc/GMT%'
    and (now() at time zone name)::time between time '11:00' and time '15:00' limit 1) as noon;
grant select on s3_zone to service_role;
insert into private.eva_followup_settings(empresa_id,enabled,business_start,business_end,business_days,min_gap_minutes,timezone)
 values ('c3000000-0000-4000-8000-000000000001',true,'08:00','20:00','{1,2,3,4,5,6,7}',5,(select noon from s3_zone));

-- Flag desligada: nada muda.
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_venda_autonoma_context('c3000000-0000-4000-8000-0000000000d4'),null,'flag OFF: context is null');
select is((select count(*)::integer from public.eva_followup_candidates(50) where touch_kind like 'venda_%'),0,
  'flag OFF: no new touches');

-- Flag ligada para a empresa sintética.
reset role;
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values ('c3000000-0000-4000-8000-000000000001','eva.venda_autonoma_mei',true);
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);

select is((public.eva_venda_autonoma_context('c3000000-0000-4000-8000-0000000000d4')->>'pending_payment')::boolean,true,
  'context sees the open charge');
select is((public.eva_venda_autonoma_context('c3000000-0000-4000-8000-0000000000d4')->>'portal_link_sent')::boolean,true,
  'context sees the portal link already sent');
select ok((public.eva_venda_autonoma_context('c3000000-0000-4000-8000-0000000000d4')->>'hours_since_previous_user')::numeric >= 29,
  'context measures the time since the previous customer message (comeback)');
select is((public.eva_venda_autonoma_context('c3000000-0000-4000-8000-0000000000d3')->>'trial_used')::boolean,true,
  'context sees the free consultation already used');
select is((public.eva_venda_autonoma_context('c3000000-0000-4000-8000-0000000000d1')->>'pending_payment')::boolean,false,
  'paid customer has no open charge');
select ok(public.eva_venda_autonoma_context('c3000000-0000-4000-8000-0000000000d4')::text !~ '5541999930004|Duda',
  'context carries no phone or name');

select is((select count(*)::integer from public.eva_followup_candidates(50)
  where touch_kind='venda_welcome' and subject_ref='c3000000-0000-4000-8000-000000000101'),1,
  'paid and activated in the LSX: welcome is due');
select is((select vars->>'nome' from public.eva_followup_candidates(50) where touch_kind='venda_welcome' limit 1),' Ana',
  'welcome greets by first name');
-- Alinhamento 27/10 (20261031140200): compra feita pelo chat da C1 já recebe as boas-vindas do
-- chat, então o toque venda_welcome não repete. Sem sessão do chat, nada muda.
reset role;
select is(private.eva_venda_chat_welcome_owned('c3000000-0000-4000-8000-0000000000d1'),false,
  'no chat session: the welcome stays with venda_welcome');
insert into private.eva_whatsapp_chat_sessions(empresa_id,conversation_id,contact_phone,step,status,paid_at,welcome_sent_at)
 values ('c3000000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-0000000000d1','5541999930001','PAID','COMPLETED',now()-interval '2 hours',now()-interval '1 hour');
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select count(*)::integer from public.eva_followup_candidates(50)
  where touch_kind='venda_welcome' and subject_ref='c3000000-0000-4000-8000-000000000101'),0,
  'bought in the chat (C1 welcome already sent): venda_welcome does not repeat it');
reset role;
delete from private.eva_whatsapp_chat_sessions where conversation_id='c3000000-0000-4000-8000-0000000000d1';
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select count(*)::integer from public.eva_followup_candidates(50)
  where touch_kind='venda_welcome' and subject_ref='c3000000-0000-4000-8000-000000000101'),1,
  'without the chat session the welcome is due again');
select ok(not has_function_privilege('authenticated','private.eva_venda_chat_welcome_owned(uuid)','execute')
  and not has_function_privilege('anon','private.eva_venda_chat_welcome_owned(uuid)','execute'),
  'chat welcome helper is not an API surface');
reset role;
select ok((select body from private.eva_followup_templates where empresa_id is null and touch_kind='venda_plan_offer')
  not like '%portal%' and (select body from private.eva_followup_templates where empresa_id is null and touch_kind='venda_plan_offer')
  like '%responda SAIR%','plan offer text no longer sends the customer to the portal and keeps the opt-out');
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);

select is((select count(*)::integer from public.eva_followup_candidates(50)
  where touch_kind='venda_welcome' and subject_ref='c3000000-0000-4000-8000-000000000102'),0,
  'paid but LSX activation not confirmed (trial sync only): no welcome yet');
select is((select count(*)::integer from public.eva_followup_candidates(50)
  where touch_kind='venda_plan_offer' and conv_id='c3000000-0000-4000-8000-0000000000d3'),1,
  'free consultation done and no plan: plan offer is due');

-- Uma vez só: reservar tira da lista.
select ok(public.eva_followup_claim('venda_welcome',1,'c3000000-0000-4000-8000-000000000101',
  'c3000000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-0000000000d1',now()-interval '2 hours') is not null,
  'welcome claim wins');
select is((select count(*)::integer from public.eva_followup_candidates(50) where touch_kind='venda_welcome'),0,
  'claimed welcome leaves the list');

-- Opt-out (SAIR) vale para o toque novo também.
reset role;
insert into public.crm_contact_suppressions(empresa_id,channel,reason,source,destination_hash)
 values ('c3000000-0000-4000-8000-000000000001','whatsapp','opt_out','test',
  encode(extensions.digest('5541999930003','sha256'),'hex'));
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select count(*)::integer from public.eva_followup_candidates(50)
  where touch_kind='venda_plan_offer' and conv_id='c3000000-0000-4000-8000-0000000000d3'),0,
  'customer who answered SAIR gets no plan offer');

reset role;
set local role anon;
select throws_ok($$select public.eva_venda_autonoma_context('c3000000-0000-4000-8000-0000000000d1')$$,'42501',null,
  'anon cannot read the context');

select * from finish();
rollback;
