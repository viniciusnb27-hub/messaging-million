-- Synthetic database contract only: no patient, provider, or production data.
-- Mensagem nova de contato que ja e cliente (cortesia) nao derruba a projecao do CRM:
-- 20261028240000 faz o lead ficar na etapa do funil em vez de dar 403 (42501) da guarda.
-- O status vem de um duble de public.eva_client_status_resolve (so nesta transacao).
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('f9a00000-0000-4000-8000-000000000001','authenticated','authenticated','dono.mat@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('f9a00000-0000-4000-8000-000000000001','Synthetic dono',true) on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('f9a10000-0000-4000-8000-000000000001','Materializacao sintetica','materializacao-sintetica',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('f9a10000-0000-4000-8000-000000000001','f9a00000-0000-4000-8000-000000000001','admin',true);
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('f9a20000-0000-4000-8000-000000000001','Funil sintetico','f9a00000-0000-4000-8000-000000000001','f9a10000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,position,empresa_id) values
 ('f9a30000-0000-4000-8000-000000000001','f9a20000-0000-4000-8000-000000000001','Importado',0,'f9a10000-0000-4000-8000-000000000001');
select private.eva_funil_instalar('f9a20000-0000-4000-8000-000000000001');

create table public.funil_teste_status(client_id uuid primary key, status text not null);
create or replace function public.eva_client_status_resolve(p_empresa uuid, p_client_id uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('status',coalesce((select s.status from public.funil_teste_status s where s.client_id=p_client_id),'OPORTUNIDADE'))
$$;

insert into public.agents(id,user_id,name,type,status,llm_provider,crm_enabled,crm_pipeline_id,crm_default_stage_id,crm_assignment,empresa_id) values
 ('f9a40000-0000-4000-8000-000000000001','f9a00000-0000-4000-8000-000000000001','Agente sintetico','receptive','active','openai',true,
  'f9a20000-0000-4000-8000-000000000001',
  (select id from public.pipeline_stages where pipeline_id='f9a20000-0000-4000-8000-000000000001' and funnel_key='NOVO_LEAD'),
  'unassigned','f9a10000-0000-4000-8000-000000000001');

alter table public.crm_leads add column if not exists routing_status text;
alter table public.crm_leads add column if not exists routing_source text;
alter table public.crm_leads add column if not exists routing_due_at timestamptz;

-- Lead em Cortesia (etapa que so a acao do quadro muda) e outro em Em contato.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('f9a50000-0000-4000-8000-000000000001','f9a10000-0000-4000-8000-000000000001','f9a20000-0000-4000-8000-000000000001',
  (select id from public.pipeline_stages where pipeline_id='f9a20000-0000-4000-8000-000000000001' and funnel_key='CORTESIA'),
  'Synthetic cortesia','5511999900101'),
 ('f9a50000-0000-4000-8000-000000000002','f9a10000-0000-4000-8000-000000000001','f9a20000-0000-4000-8000-000000000001',
  (select id from public.pipeline_stages where pipeline_id='f9a20000-0000-4000-8000-000000000001' and funnel_key='EM_CONTATO'),
  'Synthetic oportunidade','5511999900102');
insert into public.crm_lead_identities(empresa_id,lead_id,kind,canonical_value,display_value) values
 ('f9a10000-0000-4000-8000-000000000001','f9a50000-0000-4000-8000-000000000001','phone','5511999900101','5511999900101'),
 ('f9a10000-0000-4000-8000-000000000001','f9a50000-0000-4000-8000-000000000002','phone','5511999900102','5511999900102')
on conflict do nothing;
insert into public.funil_teste_status values('f9a50000-0000-4000-8000-000000000001','CORTESIA');

insert into public.conversations(id,agent_id,contact_number,contact_name,empresa_id,created_at) values
 ('f9a60000-0000-4000-8000-000000000001','f9a40000-0000-4000-8000-000000000001','5511999900101','Synthetic cortesia','f9a10000-0000-4000-8000-000000000001',now()),
 ('f9a60000-0000-4000-8000-000000000002','f9a40000-0000-4000-8000-000000000001','5511999900102','Synthetic oportunidade','f9a10000-0000-4000-8000-000000000001',now());
insert into public.messages(id,conversation_id,role,content,created_at) values
 ('f9a70000-0000-4000-8000-000000000001','f9a60000-0000-4000-8000-000000000001','user','oi',now()),
 ('f9a70000-0000-4000-8000-000000000002','f9a60000-0000-4000-8000-000000000002','user','oi',now());
update private.eva_crm_lead_materialization_cutover set new_event_not_before=now()-interval '1 hour' where singleton;

select set_config('request.jwt.claims','{"role":"service_role"}',true);
select set_config('request.jwt.claim.role','service_role',true);

-- Reproduz o 403 de producao: antes da migration isto dava 42501 "Este contato esta como cortesia...".
select lives_ok($$select public.eva_crm_materialize_lead_for_new_message('f9a70000-0000-4000-8000-000000000001')$$,
  'mensagem de contato em Cortesia nao derruba a projecao');
select is((select s.funnel_key from public.crm_leads l join public.pipeline_stages s on s.id=l.stage_id
    where l.id='f9a50000-0000-4000-8000-000000000001'),'CORTESIA','o lead em Cortesia continua em Cortesia (a guarda vale)');
select is((select conversation_id from public.crm_leads where id='f9a50000-0000-4000-8000-000000000001'),
  'f9a60000-0000-4000-8000-000000000001'::uuid,'a conversa foi ligada ao lead mesmo sem trocar de etapa');
select is((select outcome from private.eva_crm_lead_materialization_events where message_id='f9a70000-0000-4000-8000-000000000001'),
  'materialized','o resultado fica no livro de eventos');

-- Lead sem status de cliente continua indo para a etapa padrao do agente.
select lives_ok($$select public.eva_crm_materialize_lead_for_new_message('f9a70000-0000-4000-8000-000000000002')$$,
  'mensagem de oportunidade materializa');
select is((select s.funnel_key from public.crm_leads l join public.pipeline_stages s on s.id=l.stage_id
    where l.id='f9a50000-0000-4000-8000-000000000002'),'NOVO_LEAD','oportunidade segue para a etapa padrao do agente');

-- A guarda nao foi afrouxada: mover Cortesia a mao continua recusado.
select throws_ok(format('update public.crm_leads set stage_id=%L where id=%L',
    (select id from public.pipeline_stages where pipeline_id='f9a20000-0000-4000-8000-000000000001' and funnel_key='NOVO_LEAD'),
    'f9a50000-0000-4000-8000-000000000001'),
  '42501',null,'a guarda do funil continua recusando a troca manual de etapa');

select * from finish();
rollback;
