-- LSX -> EVA: cadastro confirmado depois da consulta de degustação (20261031250100). A consulta
-- feita enfileira um pedido (idempotente); o worker lê a LSX e a EVA substitui e-mail, nascimento
-- e endereço com auditoria; o nome só troca pushName; o telefone de login NÃO muda (fica no campo
-- "telefone confirmado na LSX"); flag desligada não faz nada; outra empresa fica isolada.
-- Sintético, tudo volta no rollback, nenhuma chamada à LSX.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Estrutura, RLS e grants ───────────────────────────────────────────────────────────────
select extensions.ok((select relrowsecurity from pg_class where oid=t::regclass),format('%s has RLS on',t))
 from unnest(array['private.eva_clinic_lsx_cadastro_jobs','private.eva_clinic_lsx_cadastro_audit']) t;
select extensions.ok(not has_table_privilege(r,t,p),format('%s has no %s on %s',r,p,t))
 from unnest(array['anon','authenticated','service_role']) r,unnest(array['SELECT','INSERT','UPDATE','DELETE']) p,
  unnest(array['private.eva_clinic_lsx_cadastro_jobs','private.eva_clinic_lsx_cadastro_audit']) t;
select extensions.hasnt_column('private','eva_clinic_lsx_cadastro_jobs',c,format('jobs never store %s',c))
 from unnest(array['cpf','phone','email','name','address','birth_date']) c;
select extensions.ok((select prosecdef and proconfig @> array['search_path=""'] from pg_proc where oid=f::regprocedure),format('%s is definer with empty search path',f))
 from unnest(array['public.eva_clinic_lsx_cadastro_claim(uuid,uuid,integer)',
  'public.eva_clinic_lsx_cadastro_finish(uuid,uuid,text,text,text,jsonb)']) f;
select extensions.ok(has_function_privilege('service_role',f,'EXECUTE') and not has_function_privilege('anon',f,'EXECUTE')
 and not has_function_privilege('authenticated',f,'EXECUTE'),format('%s is executable by service_role only',f))
 from unnest(array['public.eva_clinic_lsx_cadastro_claim(uuid,uuid,integer)',
  'public.eva_clinic_lsx_cadastro_finish(uuid,uuid,text,text,text,jsonb)']) f;
select extensions.ok(not (select prosecdef from pg_proc where oid='public.eva_clinic_lsx_cadastro_phone(uuid)'::regprocedure)
 and has_function_privilege('authenticated','public.eva_clinic_lsx_cadastro_phone(uuid)','EXECUTE')
 and not has_function_privilege('anon','public.eva_clinic_lsx_cadastro_phone(uuid)','EXECUTE'),
 'the screen read is security invoker for signed-in users');
select extensions.ok(not has_function_privilege(r,f,'EXECUTE'),format('%s cannot execute %s',r,f))
 from unnest(array['anon','authenticated','service_role']) r,
  unnest(array['private.eva_clinic_lsx_cadastro_on_consultation()',
   'private.eva_clinic_lsx_cadastro_apply(private.eva_clinic_lsx_cadastro_jobs,jsonb)',
   'private.eva_clinic_lsx_cadastro_close(private.eva_clinic_lsx_cadastro_jobs,text,text,text,text[],jsonb)']) f;
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.lsx_cadastro_pos_consulta'),false,'flag defaults off');
select extensions.has_trigger('private','eva_clinic_degustacoes','eva_clinic_lsx_cadastro_after_consultation','a finished free consultation queues the pull');

-- ── Fixture: empresa A (MobiMedical) com dois pacientes; empresa B com um ──────────────────
insert into auth.users(id,aud,role,email,phone,phone_confirmed_at,email_confirmed_at,raw_user_meta_data,created_at,updated_at) values
 ('f5100000-0000-4000-8000-000000000001','authenticated','authenticated','owner.f51@example.invalid',null,null,now(),'{}',now(),now()),
 ('f5100000-0000-4000-8000-000000000003','authenticated','authenticated','paciente.f51@login.com.br','5541992345678',now(),now(),'{}',now(),now());
insert into public.profiles(id,name,active) values ('f5100000-0000-4000-8000-000000000001','Synthetic owner',true)
 on conflict(id) do update set active=true;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('f5100000-0000-4000-8000-000000000001','Synthetic owner','owner.f51@example.invalid',null,null,'c_level','active','supabase'),
 ('f5100000-0000-4000-8000-000000000003','Freemobi - Intermediação','paciente.f51@login.com.br','5541992345678','11144477735','client','active','portal_self_registration');
insert into public.crm_empresas(id,name,slug,active) values
 ('f5110000-0000-4000-8000-000000000001','F51 A','f51-a',true),('f5110000-0000-4000-8000-000000000002','F51 B','f51-b',true);
-- O agente da empresa B exige vínculo ativo do dono do agente com a B (crm_assign_agent_company).
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('f5110000-0000-4000-8000-000000000001','f5100000-0000-4000-8000-000000000001','admin',true),
 ('f5110000-0000-4000-8000-000000000002','f5100000-0000-4000-8000-000000000001','admin',true);
insert into public.eva_products(code,name,status) values('MOBIMEDICAL','MobiMedical','active') on conflict(code) do update set status='active';
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
select set_config('test.a','f5110000-0000-4000-8000-000000000001',true);
select set_config('test.b','f5110000-0000-4000-8000-000000000002',true);
insert into public.agents(id,user_id,empresa_id,name,type,status) values
 ('f5130000-0000-4000-8000-000000000001','f5100000-0000-4000-8000-000000000001','f5110000-0000-4000-8000-000000000001','Synthetic A','receptive','active'),
 ('f5130000-0000-4000-8000-000000000002','f5100000-0000-4000-8000-000000000001','f5110000-0000-4000-8000-000000000002','Synthetic B','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata) values
 ('f5110000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','f5130000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}'),
 ('f5110000-0000-4000-8000-000000000002',current_setting('test.product')::uuid,'MOBIMEDICAL','f5130000-0000-4000-8000-000000000002','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('f5140000-0000-4000-8000-000000000001','F51 A','f5100000-0000-4000-8000-000000000001','f5110000-0000-4000-8000-000000000001'),
 ('f5140000-0000-4000-8000-000000000002','F51 B','f5100000-0000-4000-8000-000000000001','f5110000-0000-4000-8000-000000000002');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
 ('f5150000-0000-4000-8000-000000000001','f5140000-0000-4000-8000-000000000001','Synthetic','f5110000-0000-4000-8000-000000000001'),
 ('f5150000-0000-4000-8000-000000000002','f5140000-0000-4000-8000-000000000002','Synthetic','f5110000-0000-4000-8000-000000000002');
insert into public.conversations(id,agent_id,empresa_id,contact_number,contact_name,status) values
 ('f5170000-0000-4000-8000-000000000001','f5130000-0000-4000-8000-000000000001','f5110000-0000-4000-8000-000000000001',
  '5541992345678','Freemobi - Intermediação','active');
-- A1: nome é pushName; A2: nome real (vira divergência); B1: outra empresa, mesmo e-mail novo.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number,primary_email,conversation_id) values
 ('f5160000-0000-4000-8000-000000000001','f5110000-0000-4000-8000-000000000001','f5140000-0000-4000-8000-000000000001',
  'f5150000-0000-4000-8000-000000000001','Freemobi - Intermediação','5541992345678','antigo.f51@exemplo.com.br','f5170000-0000-4000-8000-000000000001'),
 ('f5160000-0000-4000-8000-000000000002','f5110000-0000-4000-8000-000000000001','f5140000-0000-4000-8000-000000000001',
  'f5150000-0000-4000-8000-000000000001','Maria Souza','5541991110000',null,null),
 ('f5160000-0000-4000-8000-000000000003','f5110000-0000-4000-8000-000000000002','f5140000-0000-4000-8000-000000000002',
  'f5150000-0000-4000-8000-000000000002','Cliente B','5541993330000','novo.f51@exemplo.com.br',null);
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('f5110000-0000-4000-8000-000000000001','f5160000-0000-4000-8000-000000000001','f5100000-0000-4000-8000-000000000003','ACTIVE');
insert into private.eva_customer_documents(empresa_id,lead_id,kind,document,source) values
 ('f5110000-0000-4000-8000-000000000001','f5160000-0000-4000-8000-000000000002','cpf','52998224725','pgtap'),
 ('f5110000-0000-4000-8000-000000000002','f5160000-0000-4000-8000-000000000003','cpf','39053344705','pgtap');
insert into public.eva_customer_profiles(lead_id,empresa_id,birth_date,address) values
 ('f5160000-0000-4000-8000-000000000001','f5110000-0000-4000-8000-000000000001',date '1980-01-01','{"city":"Cidade antiga"}');
-- Degustações ativas (linhas sintéticas). O comando da concessão existe: o UPDATE da consulta
-- reconfere a FK de linha criada nesta mesma transação.
set local session_replication_role = replica;
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code)
select ('f5190000-0000-4000-8000-00000000000'||n)::uuid,
  (case when n=3 then 'f5110000-0000-4000-8000-000000000002' else 'f5110000-0000-4000-8000-000000000001' end)::uuid,
  current_setting('test.product')::uuid,'patient.clinic.financial.consent','patient.clinic.financial',
  ('f5180000-0000-4000-8000-00000000000'||n)::uuid,'f51-degustacao-grant-'||n,'{}','EXECUTED','patient.plan.self','HIGH',false,
  'CLINIC_LSX_PROFILE_MIRROR'
from generate_series(1,3) n;
insert into private.eva_clinic_degustacoes(id,empresa_id,product_id,client_id,status,kind,consultations_granted,days_granted,
  phone_sha256,cpf_sha256,granted_via,granted_by_ref,reason,grant_command_id,portal_activated_at,ends_at) values
 ('f5180000-0000-4000-8000-000000000001','f5110000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  'f5160000-0000-4000-8000-000000000001','ATIVA','CONSULTA',1,30,repeat('a',64),repeat('d',64),'DIRETORIA','pgTAP fixture','pgTAP F51',
  'f5190000-0000-4000-8000-000000000001',now()-interval '1 day',now()+interval '29 days'),
 ('f5180000-0000-4000-8000-000000000002','f5110000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  'f5160000-0000-4000-8000-000000000002','ATIVA','CONSULTA',1,30,repeat('b',64),repeat('e',64),'DIRETORIA','pgTAP fixture','pgTAP F51',
  'f5190000-0000-4000-8000-000000000002',now()-interval '1 day',now()+interval '29 days'),
 ('f5180000-0000-4000-8000-000000000003','f5110000-0000-4000-8000-000000000002',current_setting('test.product')::uuid,
  'f5160000-0000-4000-8000-000000000003','ATIVA','CONSULTA',1,30,repeat('c',64),repeat('f',64),'DIRETORIA','pgTAP fixture','pgTAP F51',
  'f5190000-0000-4000-8000-000000000003',now()-interval '1 day',now()+interval '29 days');
set local session_replication_role = origin;

create function pg_temp.as_service() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 perform set_config('request.jwt.claim.role','service_role',true);
 perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.as_user(p uuid) returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claims',json_build_object('role','authenticated','sub',p)::text,true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 perform set_config('request.jwt.claim.sub',p::text,true);
end; $$;
create function pg_temp.jobs(p_client uuid) returns integer language sql as $$
 select count(*)::integer from private.eva_clinic_lsx_cadastro_jobs where client_id=p_client;
$$;
-- O agendador grava a consulta feita (eva_clinic_degustacao_tick: consultations_used).
create function pg_temp.consulta_feita(p_degustacao uuid,p_used integer) returns void language sql as $$
 update private.eva_clinic_degustacoes set consultations_used=p_used where id=p_degustacao;
$$;
create function pg_temp.claim(p_empresa uuid) returns jsonb language sql as $$
 select public.eva_clinic_lsx_cadastro_claim(p_empresa,current_setting('test.product')::uuid,10);
$$;

-- ── Flag desligada: nada é enfileirado e o claim não pega nada ─────────────────────────────
select pg_temp.consulta_feita('f5180000-0000-4000-8000-000000000001',1);
select extensions.is(pg_temp.jobs('f5160000-0000-4000-8000-000000000001'),0,'flag off: a finished consultation queues nothing');
select pg_temp.as_service();
select extensions.is(pg_temp.claim(current_setting('test.a')::uuid)->>'enabled','false','flag off: the worker claims nothing');
select set_config('request.jwt.claims','',true);
select pg_temp.consulta_feita('f5180000-0000-4000-8000-000000000001',0);

-- ── Flag ligada só na empresa A: um pedido por consulta, idempotente ───────────────────────
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values(current_setting('test.a')::uuid,'eva.lsx_cadastro_pos_consulta',true);
select pg_temp.consulta_feita('f5180000-0000-4000-8000-000000000001',1);
select extensions.is(pg_temp.jobs('f5160000-0000-4000-8000-000000000001'),1,'a finished free consultation queues one pull job');
-- O mesmo evento de novo (o agendador regrava a mesma consulta) não abre outro pedido.
select pg_temp.consulta_feita('f5180000-0000-4000-8000-000000000001',0);
select pg_temp.consulta_feita('f5180000-0000-4000-8000-000000000001',1);
select extensions.is(pg_temp.jobs('f5160000-0000-4000-8000-000000000001'),1,'the same consultation never queues twice');
select extensions.is((select count(*)::integer from public.eva_event_ledger where event_type='clinic.lsx.patient.cadastro_pull.queued'
 and payload->>'clientId'='f5160000-0000-4000-8000-000000000001'),1,'one queued event in the ledger');
select pg_temp.consulta_feita('f5180000-0000-4000-8000-000000000002',1);
-- Empresa B (flag desligada lá) fica de fora.
select pg_temp.consulta_feita('f5180000-0000-4000-8000-000000000003',1);
select extensions.is(pg_temp.jobs('f5160000-0000-4000-8000-000000000003'),0,'another company with the flag off queues nothing');

-- ── Claim: só service_role; só a empresa pedida; CPF para o worker ─────────────────────────
select pg_temp.as_user('f5100000-0000-4000-8000-000000000001');
set local role authenticated;
select extensions.throws_ok($q$select public.eva_clinic_lsx_cadastro_claim(current_setting('test.a')::uuid,current_setting('test.product')::uuid,10)$q$,
 '42501',null,'a signed-in user cannot claim');
reset role;
select pg_temp.as_service();
select set_config('test.claim',pg_temp.claim(current_setting('test.a')::uuid)::text,true);
select extensions.is(jsonb_array_length(current_setting('test.claim')::jsonb->'records'),2,'the claim hands the two patients of company A');
select extensions.ok(not exists(select 1 from jsonb_array_elements(current_setting('test.claim')::jsonb->'records') r
 where r->>'clientId'='f5160000-0000-4000-8000-000000000003'),'a patient of another company is never claimed');
select set_config('test.r1',(select r::text from jsonb_array_elements(current_setting('test.claim')::jsonb->'records') r
 where r->>'clientId'='f5160000-0000-4000-8000-000000000001'),true);
select set_config('test.r2',(select r::text from jsonb_array_elements(current_setting('test.claim')::jsonb->'records') r
 where r->>'clientId'='f5160000-0000-4000-8000-000000000002'),true);
select extensions.is(current_setting('test.r1')::jsonb->>'cpf','11144477735','the CPF of the portal account is the LSX key');
select extensions.is(current_setting('test.r2')::jsonb->>'cpf','52998224725','without an account the CPF document is the key');

-- ── Finish (A1): e-mail, nascimento e endereço substituídos; nome pushName trocado; telefone não ─
select set_config('test.f1',public.eva_clinic_lsx_cadastro_finish(
 (current_setting('test.r1')::jsonb->>'jobId')::uuid,(current_setting('test.r1')::jsonb->>'leaseId')::uuid,'SUCCEEDED','read','101',
 '{"name":"Paciente Confirmada da Silva","email":"novo.f51@exemplo.com.br","phone":"41988887777","birthDate":"1990-05-17",
   "address":{"street":"Rua das Flores","number":"10","city":"Curitiba","state":"PR","zipCode":"80000000"}}'::jsonb)::text,true);
select extensions.is(current_setting('test.f1')::jsonb->>'status','SUCCEEDED','the pull finishes');
select extensions.is((select primary_email from public.crm_leads where id='f5160000-0000-4000-8000-000000000001'),'novo.f51@exemplo.com.br',
 'the LSX e-mail replaces the EVA e-mail (an e-mail of another company does not block it)');
select extensions.is((select birth_date from public.eva_customer_profiles where lead_id='f5160000-0000-4000-8000-000000000001'),date '1990-05-17',
 'the LSX birth date replaces the EVA one');
select extensions.is((select address->>'city' from public.eva_customer_profiles where lead_id='f5160000-0000-4000-8000-000000000001'),'Curitiba',
 'the LSX address replaces the EVA one');
select extensions.is((select contact_name from public.crm_leads where id='f5160000-0000-4000-8000-000000000001'),'Paciente Confirmada da Silva',
 'a pushName is replaced by the LSX name');
select extensions.is((select contact_number from public.crm_leads where id='f5160000-0000-4000-8000-000000000001'),'5541992345678',
 'the WhatsApp of the lead does not change');
select extensions.is((select phone from public.eva_identity_profiles where user_id='f5100000-0000-4000-8000-000000000003'),'5541992345678',
 'the login phone of the profile does not change');
select extensions.is((select phone from auth.users where id='f5100000-0000-4000-8000-000000000003'),'5541992345678',
 'the auth phone does not change');
select extensions.is((select lsx_confirmed_phone from public.eva_customer_profiles where lead_id='f5160000-0000-4000-8000-000000000001'),'5541988887777',
 'the LSX phone is kept as "telefone confirmado na LSX"');
select extensions.is((select count(*)::integer from private.eva_clinic_lsx_cadastro_audit where lead_id='f5160000-0000-4000-8000-000000000001'
 and action='UPDATED' and source='lsx_pos_consulta'),5,'each change is audited (name, e-mail, birth date, address, LSX phone)');
select extensions.ok(exists(select 1 from private.eva_clinic_lsx_cadastro_audit where lead_id='f5160000-0000-4000-8000-000000000001'
 and field='email' and before_value='antigo.f51@exemplo.com.br' and after_value='novo.f51@exemplo.com.br'),'the audit keeps before and after');
select extensions.ok(exists(select 1 from private.eva_clinic_lsx_cadastro_audit where lead_id='f5160000-0000-4000-8000-000000000001'
 and field='birth_date' and before_value='1980-01-01' and after_value='1990-05-17'),'the birth date change is audited');
select extensions.is((select lead_data#>>'{cadastro_lsx,email}' from public.conversations where id='f5170000-0000-4000-8000-000000000001'),
 'novo.f51@exemplo.com.br','the CRM card (conversation lead_data) shows the confirmed e-mail');
select extensions.is((select lead_data#>>'{cadastro_lsx,phoneDiffersFromWhatsapp}' from public.conversations where id='f5170000-0000-4000-8000-000000000001'),
 'true','the card knows the LSX phone differs from the WhatsApp');
select extensions.ok(not exists(select 1 from public.eva_event_ledger where aggregate_type='clinic.lsx_cadastro_pull'
 and (payload::text like '%@%' or payload::text like '%98888%' or payload::text like '%Curitiba%' or payload::text like '%11144477735%')),
 'the ledger never carries personal data');

-- ── Finish (A2): nome real diferente vira divergência, sem troca ───────────────────────────
select public.eva_clinic_lsx_cadastro_finish((current_setting('test.r2')::jsonb->>'jobId')::uuid,(current_setting('test.r2')::jsonb->>'leaseId')::uuid,
 'SUCCEEDED','read',null,'{"name":"Maria Aparecida Souza","email":"maria.f51@exemplo.com.br"}'::jsonb);
select extensions.is((select contact_name from public.crm_leads where id='f5160000-0000-4000-8000-000000000002'),'Maria Souza',
 'a real EVA name is never replaced');
select extensions.ok(exists(select 1 from private.eva_clinic_lsx_cadastro_audit where lead_id='f5160000-0000-4000-8000-000000000002'
 and field='name' and action='DIVERGENCE'),'the name divergence is recorded');
select extensions.ok(exists(select 1 from public.eva_data_quality_issues where entity_id='f5160000-0000-4000-8000-000000000002'
 and issue_code='lsx_name_divergent' and not evidence::text like '%Maria%'),'the divergence is a quality item without personal data');

-- ── Isolamento: a empresa B não foi tocada ─────────────────────────────────────────────────
select extensions.is((select contact_name||'|'||primary_email from public.crm_leads where id='f5160000-0000-4000-8000-000000000003'),
 'Cliente B|novo.f51@exemplo.com.br','the lead of another company is untouched');
select extensions.is((select count(*)::integer from private.eva_clinic_lsx_cadastro_audit where empresa_id=current_setting('test.b')::uuid),0,
 'no audit row in another company');

-- ── Tela: a equipe da empresa lê o telefone confirmado na LSX com o selo ───────────────────
select set_config('request.jwt.claims','',true);
select pg_temp.as_user('f5100000-0000-4000-8000-000000000001');
set local role authenticated;
select extensions.is(public.eva_clinic_lsx_cadastro_phone('f5160000-0000-4000-8000-000000000001')->>'lsxPhone','5541988887777',
 'a member of the company reads the LSX phone');
select extensions.is(public.eva_clinic_lsx_cadastro_phone('f5160000-0000-4000-8000-000000000001')->>'differsFromWhatsapp','true',
 'the screen gets "diferente do WhatsApp"');
reset role;

-- ── Retry com backoff e lease ──────────────────────────────────────────────────────────────
select pg_temp.as_service();
select pg_temp.consulta_feita('f5180000-0000-4000-8000-000000000001',0);
select pg_temp.consulta_feita('f5180000-0000-4000-8000-000000000001',2);
select set_config('test.claim2',pg_temp.claim(current_setting('test.a')::uuid)::text,true);
select set_config('test.r3',(current_setting('test.claim2')::jsonb->'records'->0)::text,true);
select extensions.is(public.eva_clinic_lsx_cadastro_finish((current_setting('test.r3')::jsonb->>'jobId')::uuid,
 (current_setting('test.r3')::jsonb->>'leaseId')::uuid,'RETRY','lsx_unavailable')->>'status','PENDING','a transient LSX failure retries later');
select extensions.ok((select next_attempt_at>now() and attempts=1 from private.eva_clinic_lsx_cadastro_jobs
 where id=(current_setting('test.r3')::jsonb->>'jobId')::uuid),'retry waits with backoff');
select extensions.throws_ok(format($q$select public.eva_clinic_lsx_cadastro_finish(%L,%L,'SUCCEEDED','read',null,'{}'::jsonb)$q$,
 current_setting('test.r3')::jsonb->>'jobId',current_setting('test.r3')::jsonb->>'leaseId'),'55000',null,'a lost lease cannot write');
select extensions.throws_ok(format($q$select public.eva_clinic_lsx_cadastro_finish(%L,%L,'SUCCEEDED','read',null,'{"medicalRecord":"x"}'::jsonb)$q$,
 current_setting('test.r3')::jsonb->>'jobId',current_setting('test.r3')::jsonb->>'leaseId'),'22023',null,'a field outside the allowed list is refused (LGPD)');

select * from extensions.finish();
rollback;
