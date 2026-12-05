-- Boas-vindas para quem pagou sem passar pelo chat (20261120900000, flag eva.welcome_pagante_sem_chat).
-- Sintético, só rollback, sem provedor. Mostra: flag OFF não muda nada; o caminho antigo
-- (sessão do chat) continua igual; pagante sem chat vira candidato uma vez; quem tem sessão
-- paga não recebe em dobro; sem conversa ativa só conta.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users(id,aud,role,email,raw_app_meta_data,created_at,updated_at) values
 ('d4a00000-0000-4000-8000-000000000001','authenticated','authenticated',null,'{}',now(),now());
insert into public.crm_empresas(id,name,slug) values
 ('d4a10000-0000-4000-8000-000000000001','Welcome pagante test','welcome-pagante-test');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
 values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
insert into public.profiles(id,name,active) values('d4a00000-0000-4000-8000-000000000001','Synthetic owner',true)
 on conflict(id) do update set active=true;
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('d4a10000-0000-4000-8000-000000000001', 'd4a00000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max) values
 ('d4a30000-0000-4000-8000-000000000001','d4a00000-0000-4000-8000-000000000001',
  'd4a10000-0000-4000-8000-000000000001','Synthetic sales agent','receptive','active',null,false,0);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url) values
 ('d4a20000-0000-4000-8000-000000000001','d4a00000-0000-4000-8000-000000000001',
  'Synthetic chip','welcome-pagante-test','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id) values
 ('d4a20000-0000-4000-8000-000000000001','d4a10000-0000-4000-8000-000000000001');
insert into public.pipelines(id,name,owner_id,empresa_id)
values ('d4a70000-0000-4000-8000-000000000001','Pipeline','d4a00000-0000-4000-8000-000000000001','d4a10000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
values ('d4a71000-0000-4000-8000-000000000001','d4a70000-0000-4000-8000-000000000001','Pacientes','d4a10000-0000-4000-8000-000000000001');
-- L1: paga sem chat, conversa ativa. L2: paga E tem sessão do chat paga. L3: paga sem conversa.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('d4a72000-0000-4000-8000-000000000001','d4a10000-0000-4000-8000-000000000001','d4a70000-0000-4000-8000-000000000001','d4a71000-0000-4000-8000-000000000001','Lead 1','5511999000401'),
 ('d4a72000-0000-4000-8000-000000000002','d4a10000-0000-4000-8000-000000000001','d4a70000-0000-4000-8000-000000000001','d4a71000-0000-4000-8000-000000000001','Lead 2','5511999000402'),
 ('d4a72000-0000-4000-8000-000000000003','d4a10000-0000-4000-8000-000000000001','d4a70000-0000-4000-8000-000000000001','d4a71000-0000-4000-8000-000000000001','Lead 3','5511999000403');
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number,status) values
 ('d4a40000-0000-4000-8000-000000000001','d4a30000-0000-4000-8000-000000000001','d4a20000-0000-4000-8000-000000000001','d4a10000-0000-4000-8000-000000000001','5511999000401','active'),
 ('d4a40000-0000-4000-8000-000000000002','d4a30000-0000-4000-8000-000000000001','d4a20000-0000-4000-8000-000000000001','d4a10000-0000-4000-8000-000000000001','5511999000402','active');
-- Cadeia financeira mínima (uma só, compartilhada pelos recebimentos).
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id)
values ('d4a73000-0000-4000-8000-000000000001','d4a10000-0000-4000-8000-000000000001','person','Lead 1','52998224725','d4a72000-0000-4000-8000-000000000001');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents)
values ('d4a74000-0000-4000-8000-000000000001','d4a10000-0000-4000-8000-000000000001','d4a73000-0000-4000-8000-000000000001','d4a72000-0000-4000-8000-000000000001','welcome-pagante','active',3990);
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status)
values ('d4a75000-0000-4000-8000-000000000001','d4a10000-0000-4000-8000-000000000001','d4a74000-0000-4000-8000-000000000001',1,current_date,3990,'paid');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at,raw_event_id)
values ('d4a76000-0000-4000-8000-000000000001','d4a10000-0000-4000-8000-000000000001','d4a75000-0000-4000-8000-000000000001','asaas','welcome-payment','confirmed',3990,now(),'welcome-event');
insert into private.eva_finance_asaas_event_inbox(id,empresa_id,account_ref,event_id,normalized_event)
values ('d4a77000-0000-4000-8000-000000000001','d4a10000-0000-4000-8000-000000000001','fixture-account','welcome-event',
  '{"eventType":"PAYMENT_RECEIVED","paymentStatus":"RECEIVED","paymentId":"welcome-payment","grossAmountCents":3990,"category":"RECEIVED"}');
insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_until,source_ref)
select e.id,'d4a10000-0000-4000-8000-000000000001',p.id,e.client_id,'PA','ACTIVE',2,now()+interval '1 month','asaas:'||e.id
  from public.eva_products p,
  (values ('d4a78000-0000-4000-8000-000000000001'::uuid,'d4a72000-0000-4000-8000-000000000001'::uuid),
          ('d4a78000-0000-4000-8000-000000000002'::uuid,'d4a72000-0000-4000-8000-000000000002'::uuid),
          ('d4a78000-0000-4000-8000-000000000003'::uuid,'d4a72000-0000-4000-8000-000000000003'::uuid)) e(id,client_id)
 where p.code='MOBIMEDICAL';
insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id)
select id,'d4a76000-0000-4000-8000-000000000001','d4a77000-0000-4000-8000-000000000001'
  from public.eva_clinic_entitlements where empresa_id='d4a10000-0000-4000-8000-000000000001';
-- L2 já tem sessão do chat paga (como se o chat tivesse marcado o pagamento).
insert into private.eva_whatsapp_chat_sessions(empresa_id,conversation_id,contact_phone,flow,step,paid_at)
values ('d4a10000-0000-4000-8000-000000000001','d4a40000-0000-4000-8000-000000000002','5511999000402','MENU','PAID',now());

-- 1. Desenho.
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.welcome_pagante_sem_chat'),
  false,'the flag is born off');
select ok(has_function_privilege('service_role','public.eva_welcome_pagante_sem_conversa_count()','execute')
  and not has_function_privilege('authenticated','public.eva_welcome_pagante_sem_conversa_count()','execute')
  and not has_function_privilege('anon','public.eva_welcome_pagante_sem_conversa_count()','execute')
  and not has_function_privilege('authenticated','public.eva_whatsapp_chat_followup_candidates(integer)','execute'),
  'RPCs only for service_role');
select ok((select p.prosecdef and array_to_string(p.proconfig,',') like '%search_path=%'
  from pg_proc p where p.oid='public.eva_welcome_pagante_sem_conversa_count()'::regprocedure),
  'DEFINER with fixed search_path');
select set_config('request.jwt.claims','{"role":"authenticated"}',true);
select throws_ok($$select public.eva_welcome_pagante_sem_conversa_count()$$,'42501','whatsapp_chat_denied','a patient cannot call it');
select set_config('request.jwt.claims','{"role":"service_role"}',true);

-- 2. Flag nova OFF e flag do chat OFF: nada muda.
select is((select count(*)::integer from public.eva_whatsapp_chat_followup_candidates(50)),0,'both flags off: no candidate');
select is(public.eva_welcome_pagante_sem_conversa_count(),0,'both flags off: nothing counted');
select is(public.eva_whatsapp_chat_followup_mark('d4a78000-0000-4000-8000-000000000001','WELCOME_PAID'),false,
  'flag off: the new mark does nothing');

-- 3. Só a flag do chat: caminho antigo igual (WELCOME da sessão), sem WELCOME_PAID.
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
values('d4a10000-0000-4000-8000-000000000001','eva.whatsapp_cadastro_chat',true);
select is((select count(*)::integer from public.eva_whatsapp_chat_followup_candidates(50)),1,'chat flag only: only the old path');
select is((select kind||':'||step||':'||conversation_id::text from public.eva_whatsapp_chat_followup_candidates(50)),
  'WELCOME:PAID:d4a40000-0000-4000-8000-000000000002','the old WELCOME is unchanged (session id, step PAID)');
select is((select session_id from public.eva_whatsapp_chat_followup_candidates(50)),
  (select id from private.eva_whatsapp_chat_sessions where conversation_id='d4a40000-0000-4000-8000-000000000002'),
  'and still keyed by the session');

-- 4. Flag nova ligada.
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
values('d4a10000-0000-4000-8000-000000000001','eva.welcome_pagante_sem_chat',true);
select is((select kind||':'||step from public.eva_whatsapp_chat_followup_candidates(50)
  where conversation_id='d4a40000-0000-4000-8000-000000000001'),'WELCOME_PAID:PAID','a payer without chat becomes a candidate');
select is((select session_id from public.eva_whatsapp_chat_followup_candidates(50)
  where conversation_id='d4a40000-0000-4000-8000-000000000001'),'d4a78000-0000-4000-8000-000000000001'::uuid,
  'keyed by the entitlement');
select is((select count(*)::integer from public.eva_whatsapp_chat_followup_candidates(50)
  where kind='WELCOME_PAID' and conversation_id='d4a40000-0000-4000-8000-000000000002'),0,
  'who has a paid chat session is not welcomed twice');
select is((select count(*)::integer from public.eva_whatsapp_chat_followup_candidates(50)),2,'old WELCOME + new WELCOME_PAID');
select is(public.eva_welcome_pagante_sem_conversa_count(),1,'a payer with no active conversation is only counted');
select is(public.eva_whatsapp_chat_followup_mark('d4a78000-0000-4000-8000-000000000003','WELCOME_PAID'),false,
  'and cannot be marked (nothing is sent)');
select is(public.eva_whatsapp_chat_followup_mark('d4a78000-0000-4000-8000-000000000002','WELCOME_PAID'),false,
  'the chat payer cannot be marked through the new path');

-- 5. Marca: uma vez só, e o cliente não é bem-vindo de novo por outro recebimento.
select is(public.eva_whatsapp_chat_followup_mark('d4a78000-0000-4000-8000-000000000001','WELCOME_PAID'),true,'marked once');
select is(public.eva_whatsapp_chat_followup_mark('d4a78000-0000-4000-8000-000000000001','WELCOME_PAID'),false,'never twice');
select is((select count(*)::integer from public.eva_whatsapp_chat_followup_candidates(50)
  where kind='WELCOME_PAID'),0,'no longer a candidate');
insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_until,source_ref)
select 'd4a78000-0000-4000-8000-000000000004','d4a10000-0000-4000-8000-000000000001',id,'d4a72000-0000-4000-8000-000000000001',
  'PA','ACTIVE',2,now()+interval '1 month','asaas:renovacao' from public.eva_products where code='MOBIMEDICAL';
insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id)
values ('d4a78000-0000-4000-8000-000000000004','d4a76000-0000-4000-8000-000000000001','d4a77000-0000-4000-8000-000000000001');
select is((select count(*)::integer from public.eva_whatsapp_chat_followup_candidates(50)
  where kind='WELCOME_PAID'),0,'a second payment from the same client is not welcomed again');

-- 5b. Só o PRIMEIRO recebimento do cliente: o recebimento antigo volta a ser o candidato e a renovação não.
update private.eva_clinic_received_entitlements set created_at = now() - interval '1 hour', welcome_sent_at = null
 where entitlement_id = 'd4a78000-0000-4000-8000-000000000001';
select is((select array_agg(session_id) from public.eva_whatsapp_chat_followup_candidates(50) where kind='WELCOME_PAID'),
  array['d4a78000-0000-4000-8000-000000000001'::uuid], 'only the first receipt of the client is welcomed, never the renewal');
update private.eva_clinic_received_entitlements set created_at = now() - interval '2 hours'
 where entitlement_id = 'd4a78000-0000-4000-8000-000000000004';
select is((select array_agg(session_id) from public.eva_whatsapp_chat_followup_candidates(50) where kind='WELCOME_PAID'),
  array['d4a78000-0000-4000-8000-000000000004'::uuid], 'whichever receipt came first is the one welcomed');
update private.eva_clinic_received_entitlements set created_at = now() where entitlement_id = 'd4a78000-0000-4000-8000-000000000004';
-- 5c. Sessão do chat paga ligada pelo user_id (telefone diferente) também tira o cliente do caminho novo.
insert into public.eva_client_auth_links(empresa_id,client_id,user_id)
values ('d4a10000-0000-4000-8000-000000000001','d4a72000-0000-4000-8000-000000000001','d4a00000-0000-4000-8000-000000000001');
insert into private.eva_whatsapp_chat_sessions(empresa_id,conversation_id,contact_phone,flow,step,paid_at,user_id)
values ('d4a10000-0000-4000-8000-000000000001','d4a40000-0000-4000-8000-000000000001','5511999000999','MENU','PAID',now(),'d4a00000-0000-4000-8000-000000000001');
select is((select count(*)::integer from public.eva_whatsapp_chat_followup_candidates(50) where kind='WELCOME_PAID'),0,
  'a paid chat session linked by user_id (other phone) is not welcomed twice');
delete from private.eva_whatsapp_chat_sessions where conversation_id='d4a40000-0000-4000-8000-000000000001';
delete from public.eva_client_auth_links where client_id='d4a72000-0000-4000-8000-000000000001';

-- 6. Caminho antigo continua marcando igual.
select is(public.eva_whatsapp_chat_followup_mark((select id from private.eva_whatsapp_chat_sessions
  where conversation_id='d4a40000-0000-4000-8000-000000000002'),'WELCOME'),true,'old WELCOME marked once');
select is(public.eva_whatsapp_chat_followup_mark((select id from private.eva_whatsapp_chat_sessions
  where conversation_id='d4a40000-0000-4000-8000-000000000002'),'WELCOME'),false,'old WELCOME never twice');

-- 7. Janela de 2 dias.
update private.eva_clinic_received_entitlements set created_at=now()-interval '3 days';
select is(public.eva_welcome_pagante_sem_conversa_count(),0,'older than 2 days: ignored');

select * from finish();
rollback;
