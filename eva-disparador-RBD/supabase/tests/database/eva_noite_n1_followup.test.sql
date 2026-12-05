-- Synthetic database contract only: no patient, provider, or production data.
-- Noite N1 (20261027160000): portão de envio (janela 8h-20h, teto por chip), lembrete de
-- pagamento em 24 h e janela travada na RPC do dono. Tudo desligado por padrão.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Superfície e padrões.
select ok(has_function_privilege('service_role','public.eva_followup_send_gate(uuid)','execute')
  and not has_function_privilege('authenticated','public.eva_followup_send_gate(uuid)','execute')
  and not has_function_privilege('anon','public.eva_followup_send_gate(uuid)','execute'),
  'send gate is service_role only');
select ok(not has_function_privilege('authenticated','private.eva_followup_payment_reminders(integer)','execute')
  and not has_function_privilege('anon','private.eva_followup_payment_reminders(integer)','execute'),
  'payment reminder source is not an API surface');
select ok(has_function_privilege('authenticated','public.eva_followup_settings_set(uuid,boolean,integer,time,time)','execute')
  and not has_function_privilege('service_role','public.eva_followup_settings_set(uuid,boolean,integer,time,time)','execute'),
  'owner RPC stays signed-in only');
select ok(pg_get_functiondef('public.eva_followup_settings_set(uuid,boolean,integer,time,time)'::regprocedure)
  like '%followup_window_8_20%', 'owner RPC refuses a window outside 8h-20h');
select is((select column_default from information_schema.columns
  where table_schema='private' and table_name='eva_followup_settings' and column_name='max_per_chip_day'),'30',
  'default chip ceiling is 30 follow-ups per day');
select is((select column_default from information_schema.columns
  where table_schema='private' and table_name='eva_followup_settings' and column_name='payment_reminder_minutes'),'1440',
  'default payment reminder is 24h');
select is((select count(*)::integer from private.eva_followup_templates
  where empresa_id is null and touch_kind='payment_abandoned'),2,'two default payment templates (30 min and 24 h)');
select is((select count(*)::integer from private.eva_followup_settings where enabled),0,'no company starts enabled');

-- Fixtures sintéticas: empresa, agente, chip e conversa com cliente que tem cobrança.
insert into public.crm_empresas(id,name,slug) values ('c1000000-0000-4000-8000-000000000001','Synthetic n1 co','synthetic-n1-co');
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('c1000000-0000-4000-8000-0000000000a1','authenticated','authenticated','n1.owner@example.invalid',now(),now());
insert into public.profiles(id,name,active) values ('c1000000-0000-4000-8000-0000000000a1','Synthetic owner',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values ('c1000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-0000000000a1','admin',true);
insert into public.agents(id,user_id,name,status) values ('c1000000-0000-4000-8000-0000000000b1','c1000000-0000-4000-8000-0000000000a1','Synthetic agent','active');
insert into public.devices(id,user_id,name,instance_name,status) values
 ('c1000000-0000-4000-8000-0000000000c1','c1000000-0000-4000-8000-0000000000a1','Synthetic chip','synthetic-n1-chip','connected');
insert into public.conversations(id,agent_id,device_id,contact_number,contact_name,empresa_id,last_message_at,created_at) values
 ('c1000000-0000-4000-8000-0000000000d1','c1000000-0000-4000-8000-0000000000b1','c1000000-0000-4000-8000-0000000000c1',
  '5541999910001','Ana Souza','c1000000-0000-4000-8000-000000000001',now()-interval '1 hour',now()-interval '30 hours'),
 ('c1000000-0000-4000-8000-0000000000d2','c1000000-0000-4000-8000-0000000000b1','c1000000-0000-4000-8000-0000000000c1',
  '5541999910002','Bia Lima','c1000000-0000-4000-8000-000000000001',now()-interval '1 hour',now()-interval '30 hours');
-- A última mensagem é do cliente: não é "lead sem resposta".
insert into public.messages(conversation_id,role,content,created_at) values
 ('c1000000-0000-4000-8000-0000000000d1','assistant','Segue o link',now()-interval '26 hours'),
 ('c1000000-0000-4000-8000-0000000000d1','user','ok',now()-interval '25 hours'),
 ('c1000000-0000-4000-8000-0000000000d2','assistant','Segue o link',now()-interval '26 hours'),
 ('c1000000-0000-4000-8000-0000000000d2','user','ok',now()-interval '25 hours');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,phone,legacy_source,legacy_id) values
 ('c1000000-0000-4000-8000-0000000000e1','c1000000-0000-4000-8000-000000000001','person','Ana Souza','5541999910001','test','n1-cu-a'),
 ('c1000000-0000-4000-8000-0000000000e2','c1000000-0000-4000-8000-000000000001','person','Bia Lima','5541999910002','test','n1-cu-b');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id) values
 ('c1000000-0000-4000-8000-0000000000f1','c1000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-0000000000e1','n1-a','active',5990,'test','n1-ct-a'),
 ('c1000000-0000-4000-8000-0000000000f2','c1000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-0000000000e2','n1-b','active',5990,'test','n1-ct-b');
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id) values
 ('c1000000-0000-4000-8000-000000000101','c1000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-0000000000f1',1,current_date,5990,'pending','test','n1-in-a'),
 ('c1000000-0000-4000-8000-000000000102','c1000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-0000000000f2',1,current_date,5990,'pending','test','n1-in-b');
-- Ana: link gerado há 26 h. Bia: link gerado há 10 h (ainda não é hora do lembrete).
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,payment_url,created_at) values
 ('c1000000-0000-4000-8000-000000000201','c1000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000101','asaas','n1-pay-a','pending',5990,'https://www.asaas.com/i/n1a',now()-interval '26 hours'),
 ('c1000000-0000-4000-8000-000000000202','c1000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000102','asaas','n1-pay-b','pending',5990,'https://www.asaas.com/i/n1b',now()-interval '10 hours');

-- Relógio controlado pelo fuso da empresa: um fuso onde agora é meio-dia e outro onde é madrugada.
create temp table n1_zone as select
  (select name from pg_timezone_names where name like 'Etc/GMT%'
    and (now() at time zone name)::time between time '11:00' and time '15:00' limit 1) as noon,
  (select name from pg_timezone_names where name like 'Etc/GMT%'
    and (now() at time zone name)::time between time '01:00' and time '05:00' limit 1) as night;
grant select on n1_zone to service_role;
select isnt((select noon from n1_zone),null,'a noon zone exists for the test');

-- Empresa ligada, configuração mais larga que 8h-20h: o limite de 8h-20h vale mesmo assim.
insert into private.eva_followup_settings(empresa_id,enabled,business_start,business_end,business_days,min_gap_minutes,timezone)
 values ('c1000000-0000-4000-8000-000000000001',true,'00:00','23:59','{1,2,3,4,5,6,7}',5,(select noon from n1_zone));

set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);

select is((public.eva_followup_send_gate('c1000000-0000-4000-8000-0000000000d1')->>'allowed')::boolean,true,
  'gate opens at noon');
select is(public.eva_followup_send_gate('c1000000-0000-4000-8000-0000000000ff')->>'reason',
  'conversation_unavailable','gate refuses an unknown conversation');
select is((select count(*)::integer from public.eva_followup_candidates(50)
  where touch_kind='payment_abandoned' and step_no=2),0,'no 24h reminder before the 30 min step was tried');

-- Passo 1 tentado há 25 h: o lembrete da Ana é devido; o da Bia (link de 10 h) não.
reset role;
insert into private.eva_followup_touches(empresa_id,conversation_id,touch_kind,step_no,subject_ref,anchor_at,status,created_at,finished_at) values
 ('c1000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-0000000000d1','payment_abandoned',1,
  'c1000000-0000-4000-8000-000000000201',now()-interval '26 hours','SENT',now()-interval '25 hours',now()-interval '25 hours'),
 ('c1000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-0000000000d2','payment_abandoned',1,
  'c1000000-0000-4000-8000-000000000202',now()-interval '10 hours','SENT',now()-interval '9 hours',now()-interval '9 hours');
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);

select is((select count(*)::integer from public.eva_followup_candidates(50)
  where touch_kind='payment_abandoned' and step_no=2 and subject_ref='c1000000-0000-4000-8000-000000000201'),1,
  '24h reminder is due for the unpaid link');
select is((select count(*)::integer from public.eva_followup_candidates(50)
  where touch_kind='payment_abandoned' and subject_ref='c1000000-0000-4000-8000-000000000202'),0,
  'a link generated 10h ago gets no reminder yet');
select is((select vars->>'link' from public.eva_followup_candidates(50)
  where touch_kind='payment_abandoned' and step_no=2 limit 1),'https://www.asaas.com/i/n1a',
  'the reminder carries the payment link');
select is((select vars->>'nome' from public.eva_followup_candidates(50)
  where touch_kind='payment_abandoned' and step_no=2 limit 1),' Ana','the reminder greets by first name');

-- Madrugada: nem o portão nem o lembrete passam, mesmo com a configuração aberta.
reset role;
update private.eva_followup_settings set timezone=(select night from n1_zone) where empresa_id='c1000000-0000-4000-8000-000000000001';
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_followup_send_gate('c1000000-0000-4000-8000-0000000000d1')->>'reason','outside_window',
  'gate refuses at night even with a 00:00-23:59 setting');
select is((select count(*)::integer from public.eva_followup_candidates(50)
  where touch_kind='payment_abandoned' and step_no=2),0,'no 24h reminder at night');
reset role;
update private.eva_followup_settings set timezone=(select noon from n1_zone) where empresa_id='c1000000-0000-4000-8000-000000000001';
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);

-- Reservar o passo 2 uma vez: some da lista (at-most-once) e a duplicata não reserva.
select ok(public.eva_followup_claim('payment_abandoned',2,'c1000000-0000-4000-8000-000000000201',
  'c1000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-0000000000d1', now()-interval '26 hours') is not null,
  'step 2 claim wins');
select is((select count(*)::integer from public.eva_followup_candidates(50)
  where touch_kind='payment_abandoned' and step_no=2),0,'claimed reminder leaves the list');

-- Teto por chip: um toque de qualquer conversa do mesmo chip hoje basta com teto 1.
reset role;
update private.eva_followup_settings set max_per_chip_day=1 where empresa_id='c1000000-0000-4000-8000-000000000001';
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_followup_send_gate('c1000000-0000-4000-8000-0000000000d2')->>'reason','chip_daily_limit',
  'chip daily ceiling blocks the send before the touch is reserved');

-- Empresa desligada: o portão nega.
reset role;
update private.eva_followup_settings set enabled=false where empresa_id='c1000000-0000-4000-8000-000000000001';
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_followup_send_gate('c1000000-0000-4000-8000-0000000000d2')->>'reason','disabled',
  'disabled company never passes the gate');
select is((select count(*)::integer from public.eva_followup_candidates(50)),0,'disabled company has no candidates');

reset role;
set local role anon;
select throws_ok($$select public.eva_followup_send_gate('c1000000-0000-4000-8000-0000000000d1')$$,'42501',null,'anon cannot call the gate');

select * from finish();
rollback;
