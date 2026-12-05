-- Link assinado do portal (public.eva_patient_first_access_whatsapp_issue) para um
-- cliente cujo lead ficou em outra conversa: ensure_crm_lead_for_ai mantém o
-- conversation_id antigo quando acha o lead pelo telefone, então a conversa nova
-- (outro chip da empresa) não tem lead próprio. Dados sintéticos, sem provedor.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into public.crm_empresas(id,name,slug) values('f1020000-0000-4000-8000-000000000001','First Access Issue Test','first-access-issue-test') on conflict(id) do nothing;
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true) on conflict(code) do update set status='active';
insert into auth.users(id,email) values('f1010000-0000-4000-8000-000000000001','first-access-issue@example.invalid') on conflict(id) do nothing;
insert into public.profiles(id,name,active) values('f1010000-0000-4000-8000-000000000001','Synthetic agent owner',true) on conflict(id) do update set active=true;
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('f1020000-0000-4000-8000-000000000001', 'f1010000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.pipelines(id,name,owner_id,empresa_id) values('f1060000-0000-4000-8000-000000000001','Synthetic','f1010000-0000-4000-8000-000000000001','f1020000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values('f1070000-0000-4000-8000-000000000001','f1060000-0000-4000-8000-000000000001','Synthetic','f1020000-0000-4000-8000-000000000001');
insert into public.agents(id,user_id,empresa_id,name,type,status,crm_enabled,crm_pipeline_id,crm_default_stage_id)
values('f1030000-0000-4000-8000-000000000001','f1010000-0000-4000-8000-000000000001','f1020000-0000-4000-8000-000000000001','Synthetic SPIN','receptive','active',true,'f1060000-0000-4000-8000-000000000001','f1070000-0000-4000-8000-000000000001');
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url) values
  ('f1040000-0000-4000-8000-000000000001','f1010000-0000-4000-8000-000000000001','Chip 1','first-access-chip-1','uazapi','connected','https://provider.invalid'),
  ('f1040000-0000-4000-8000-000000000002','f1010000-0000-4000-8000-000000000001','Chip 2','first-access-chip-2','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id,assigned_by,product_key) values
  ('f1040000-0000-4000-8000-000000000001','f1020000-0000-4000-8000-000000000001','f1010000-0000-4000-8000-000000000001','MOBIMEDICAL'),
  ('f1040000-0000-4000-8000-000000000002','f1020000-0000-4000-8000-000000000001','f1010000-0000-4000-8000-000000000001','MOBIMEDICAL');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
select 'f1020000-0000-4000-8000-000000000001',p.id,'MOBIMEDICAL',true,'OFF','f1030000-0000-4000-8000-000000000001','https://lsx.invalid'
from public.eva_products p where p.code='MOBIMEDICAL';

-- Conversa antiga ATIVA no chip 1, com o lead do cliente.
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number,status) values
  ('f1050000-0000-4000-8000-000000000001','f1030000-0000-4000-8000-000000000001','f1040000-0000-4000-8000-000000000001','f1020000-0000-4000-8000-000000000001','5541988887777','active');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,conversation_id,contact_name,contact_number,lifecycle_status)
values('f1080000-0000-4000-8000-000000000001','f1020000-0000-4000-8000-000000000001','f1060000-0000-4000-8000-000000000001','f1070000-0000-4000-8000-000000000001','f1050000-0000-4000-8000-000000000001','Synthetic','5541988887777','active');
-- O mesmo cliente escreve para o chip 2: conversa nova.
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number,status) values
  ('f1050000-0000-4000-8000-000000000002','f1030000-0000-4000-8000-000000000001','f1040000-0000-4000-8000-000000000002','f1020000-0000-4000-8000-000000000001','5541988887777','active');
insert into public.messages(id,conversation_id,role,content,source_device_id) values
  ('f1090000-0000-4000-8000-000000000002','f1050000-0000-4000-8000-000000000002','user','Oi','f1040000-0000-4000-8000-000000000002');
-- Telefone sem lead nenhum.
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number,status) values
  ('f1050000-0000-4000-8000-000000000003','f1030000-0000-4000-8000-000000000001','f1040000-0000-4000-8000-000000000002','f1020000-0000-4000-8000-000000000001','5541977776666','active');
insert into public.messages(id,conversation_id,role,content,source_device_id) values
  ('f1090000-0000-4000-8000-000000000003','f1050000-0000-4000-8000-000000000003','user','Oi','f1040000-0000-4000-8000-000000000002');

select set_config('request.jwt.claims','{"role":"service_role"}',true);
-- As flags de chips (uma conversa por cliente) ficam desligadas, como em produção.
delete from private.eva_feature_flag_overrides where empresa_id='f1020000-0000-4000-8000-000000000001' and flag_key like 'eva.chips%';

select is((public.ensure_crm_lead_for_ai('f1050000-0000-4000-8000-000000000002')).id,'f1080000-0000-4000-8000-000000000001'::uuid,
  'CRM materializer finds the existing lead by phone');
select is((select conversation_id from public.crm_leads where id='f1080000-0000-4000-8000-000000000001'),'f1050000-0000-4000-8000-000000000001'::uuid,
  'the lead stays on the old active conversation');

select is(public.eva_patient_first_access_whatsapp_issue('f1050000-0000-4000-8000-000000000002','f1090000-0000-4000-8000-000000000002',
  'f1030000-0000-4000-8000-000000000001','f1040000-0000-4000-8000-000000000002')->>'outcome','ISSUED',
  'a new conversation of a customer whose lead is on another active conversation gets the signed link');
select ok((select lead_id='f1080000-0000-4000-8000-000000000001' and conversation_id='f1050000-0000-4000-8000-000000000002'
  and agent_id='f1030000-0000-4000-8000-000000000001' and device_id='f1040000-0000-4000-8000-000000000002' and status='ISSUED'
  from private.eva_patient_first_access_challenges where inbound_message_id='f1090000-0000-4000-8000-000000000002'),
  'the challenge binds the existing lead and the new conversation');
select is((select conversation_id from public.crm_leads where id='f1080000-0000-4000-8000-000000000001'),'f1050000-0000-4000-8000-000000000001'::uuid,
  'issuing the link does not move the lead out of its conversation');
select is((select count(*)::integer from public.eva_event_ledger where event_type='clinic.patient.first-access.lead-reconciled'
  and aggregate_id='f1080000-0000-4000-8000-000000000001'),0,'no closed-conversation reconciliation is recorded');
select is(public.eva_patient_first_access_whatsapp_issue('f1050000-0000-4000-8000-000000000002','f1090000-0000-4000-8000-000000000002',
  'f1030000-0000-4000-8000-000000000001','f1040000-0000-4000-8000-000000000002')->>'replayed','true',
  'the same inbound message replays the same challenge');

select is(public.eva_patient_first_access_whatsapp_issue('f1050000-0000-4000-8000-000000000003','f1090000-0000-4000-8000-000000000003',
  'f1030000-0000-4000-8000-000000000001','f1040000-0000-4000-8000-000000000002')->>'outcome','DENIED',
  'a phone without any lead is still denied');

update public.crm_leads set lifecycle_status='lost' where id='f1080000-0000-4000-8000-000000000001';
insert into public.messages(id,conversation_id,role,content,source_device_id) values
  ('f1090000-0000-4000-8000-000000000004','f1050000-0000-4000-8000-000000000002','user','Oi de novo','f1040000-0000-4000-8000-000000000002');
select is(public.eva_patient_first_access_whatsapp_issue('f1050000-0000-4000-8000-000000000002','f1090000-0000-4000-8000-000000000004',
  'f1030000-0000-4000-8000-000000000001','f1040000-0000-4000-8000-000000000002')->>'outcome','DENIED',
  'a lead that is not active on another conversation is not reused');

select * from finish();
rollback;
