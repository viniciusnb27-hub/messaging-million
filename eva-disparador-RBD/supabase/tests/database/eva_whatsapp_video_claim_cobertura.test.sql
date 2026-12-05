-- 20261031240200: claim do vídeo pelo WhatsApp aceita cobertura por direito ativo (como o portal).
-- Fixtures mínimas; nenhum provedor real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

select extensions.ok(not has_function_privilege('authenticated', 'public.eva_whatsapp_consulta_video_claim(uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_whatsapp_consulta_video_claim(uuid,uuid)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_whatsapp_consulta_video_claim(uuid,uuid)', 'EXECUTE'),
  'só o service_role executa o claim');
select extensions.ok(pg_get_functiondef('public.eva_whatsapp_consulta_video_claim(uuid,uuid)'::regprocedure) like '%eva_clinic_received_pa_entitlement_ids%',
  'o claim usa a cobertura do portal');
select extensions.ok(pg_get_functiondef('public.eva_whatsapp_consulta_video_claim(uuid,uuid)'::regprocedure) like '%NO_COVERAGE%',
  'o claim devolve o motivo da negativa');
select extensions.ok(pg_get_functiondef('public.eva_whatsapp_consulta_video_claim(uuid,uuid)'::regprocedure) like '%status,entitlement_id)%'
  and pg_get_functiondef('public.eva_whatsapp_consulta_video_claim(uuid,uuid)'::regprocedure) like '%eva_clinic_whatsapp_video_expire_unresolved(p_conversation_id)%',
  'o claim guarda o direito usado na sessão e expira tentativas presas');
select extensions.ok(not has_function_privilege('service_role', 'private.eva_clinic_whatsapp_video_restore_use(uuid,text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'private.eva_clinic_whatsapp_video_expire_unresolved(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_clinic_whatsapp_video_restore_use(uuid,text)', 'EXECUTE'),
  'a devolução da cota não tem EXECUTE para nenhum papel da API');
select extensions.ok(not has_function_privilege('authenticated', 'public.eva_clinic_whatsapp_video_session_complete(uuid,text,text,text,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_clinic_whatsapp_video_session_complete(uuid,text,text,text,text)', 'EXECUTE'),
  'o complete continua só do service_role');

set local request.jwt.claims = '{"role":"service_role"}';
select extensions.is(public.eva_whatsapp_consulta_video_claim(gen_random_uuid(), gen_random_uuid())->>'outcome', 'DENIED',
  'conversa inexistente é negada');
select extensions.is(public.eva_whatsapp_consulta_video_claim(gen_random_uuid(), gen_random_uuid())->>'reason', 'NO_ACCOUNT',
  'conversa inexistente = conta não confere');

set local request.jwt.claims = '{"role":"authenticated"}';
select extensions.throws_ok($$select public.eva_whatsapp_consulta_video_claim(gen_random_uuid(), gen_random_uuid())$$, '42501', null,
  'papel comum é recusado');

-- ── Fixture sintética (FKs desligadas só no fixture) ──────────────────────────────────────
insert into public.crm_empresas(id,name,slug) values('e49a0000-0000-4000-8000-000000000001','Trem 49 video','trem49-video');
insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('e49b0000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000491',now(),now(),now()),
 ('e49b0000-0000-4000-8000-000000000002','authenticated','authenticated',null,null,now(),now());
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('e49b0000-0000-4000-8000-000000000001','Synthetic patient','t49.video@example.invalid','5511999000491','52998224725','client','active','supabase'),
 ('e49b0000-0000-4000-8000-000000000002','Synthetic other','t49.other@example.invalid','5511999000491','11144477735','client','active','supabase')
on conflict(user_id) do update set cpf_digits=excluded.cpf_digits,phone=excluded.phone,status='active';
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('e49a0000-0000-4000-8000-000000000001','eva.whatsapp_cadastro_chat',true);
set local session_replication_role = replica;
insert into public.agents(id,user_id,name,status,empresa_id) values
 ('e49c0000-0000-4000-8000-000000000001','e49b0000-0000-4000-8000-000000000002','Agente 49','active','e49a0000-0000-4000-8000-000000000001');
insert into public.agent_clinic_config(agent_id,magic_link_enabled) values('e49c0000-0000-4000-8000-000000000001',true);
insert into public.conversations(id,agent_id,contact_number,status,empresa_id) values
 ('e49d0000-0000-4000-8000-000000000001','e49c0000-0000-4000-8000-000000000001','5511999000491','active','e49a0000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,pipeline_id,stage_id,conversation_id,contact_name,contact_number,empresa_id) values
 ('e49e0000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),'e49d0000-0000-4000-8000-000000000001','Paciente 49',
  '5511999000491','e49a0000-0000-4000-8000-000000000001'),
 ('e49e0000-0000-4000-8000-000000000002',gen_random_uuid(),gen_random_uuid(),null,'Outro 49','5511999000491','e49a0000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode)
select 'e49a0000-0000-4000-8000-000000000001',p.id,'MOBIMEDICAL',gen_random_uuid(),'https://lsx.example.invalid',true,'ACTIVE'
  from public.eva_products p where p.code='MOBIMEDICAL';
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('e49a0000-0000-4000-8000-000000000001','e49e0000-0000-4000-8000-000000000001','e49b0000-0000-4000-8000-000000000001','ACTIVE'),
 ('e49a0000-0000-4000-8000-000000000001','e49e0000-0000-4000-8000-000000000002','e49b0000-0000-4000-8000-000000000002','ACTIVE');
set local session_replication_role = origin;

-- Item 2: dois vínculos ACTIVE na empresa para o mesmo telefone: recusa com motivo claro, não escolhe um.
set local request.jwt.claims = '{"role":"service_role"}';
select extensions.is(public.eva_whatsapp_consulta_video_claim('e49d0000-0000-4000-8000-000000000001', gen_random_uuid()),
  '{"outcome":"DENIED","reason":"AMBIGUOUS_ACCOUNT"}'::jsonb, 'dois vínculos ACTIVE para o telefone: AMBIGUOUS_ACCOUNT');
-- Vínculo único que confere: identidade ok, sem direito = NO_COVERAGE.
update public.eva_client_auth_links set status='REVOKED' where user_id='e49b0000-0000-4000-8000-000000000002';
select extensions.is(public.eva_whatsapp_consulta_video_claim('e49d0000-0000-4000-8000-000000000001', gen_random_uuid())->>'reason',
  'NO_COVERAGE', 'vínculo único que confere: passa da identidade e para na cobertura');
-- Vínculo único de um usuário que não confere (Auth sem telefone): o CPF não vem de outro lugar.
delete from public.eva_client_auth_links where client_id='e49e0000-0000-4000-8000-000000000002';
update public.eva_client_auth_links set user_id='e49b0000-0000-4000-8000-000000000002'
 where client_id='e49e0000-0000-4000-8000-000000000001';
select extensions.is(public.eva_whatsapp_consulta_video_claim('e49d0000-0000-4000-8000-000000000001', gen_random_uuid())->>'reason',
  'NO_ACCOUNT', 'vínculo único que não confere: NO_ACCOUNT');

-- ── Item 1: a cota volta uma vez quando a sessão falha ou expira ───────────────────────────
insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,remaining_uses)
select 'e49f0000-0000-4000-8000-000000000001','e49a0000-0000-4000-8000-000000000001',p.id,
  'e49e0000-0000-4000-8000-000000000001','PRONTO_ATENDIMENTO','ACTIVE',0
  from public.eva_products p where p.code='MOBIMEDICAL';
set local session_replication_role = replica;
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result)
select c.id,'e49a0000-0000-4000-8000-000000000001',p.id,'clinic.whatsapp.video-session','clinic.whatsapp_video_session',
  'e49d0000-0000-4000-8000-000000000001',c.id::text,'{}'::jsonb,'EXECUTING','system.internal','HIGH',true,false,'CLINIC_OPERATION','{}'::jsonb
  from public.eva_products p,
  (values ('e4910000-0000-4000-8000-000000000001'::uuid),('e4910000-0000-4000-8000-000000000002'::uuid),
          ('e4910000-0000-4000-8000-000000000003'::uuid),('e4910000-0000-4000-8000-000000000004'::uuid)) c(id)
 where p.code='MOBIMEDICAL';
insert into private.eva_clinic_whatsapp_video_sessions(id,empresa_id,product_id,conversation_id,beneficiary_client_id,command_id,idempotency_key,status,entitlement_id,updated_at)
select s.id,'e49a0000-0000-4000-8000-000000000001',p.id,'e49d0000-0000-4000-8000-000000000001','e49e0000-0000-4000-8000-000000000001',
  ('e4910000'||substr(s.id::text,9))::uuid,gen_random_uuid(),'COMMIT_PENDING','e49f0000-0000-4000-8000-000000000001',s.at
  from public.eva_products p,
  (values ('e4900000-0000-4000-8000-000000000001'::uuid, now()),
          ('e4900000-0000-4000-8000-000000000002'::uuid, now()),
          ('e4900000-0000-4000-8000-000000000003'::uuid, now()-interval '11 minutes'),
          ('e4900000-0000-4000-8000-000000000004'::uuid, now()-interval '2 minutes')) s(id,at)
 where p.code='MOBIMEDICAL';
set local session_replication_role = origin;

select extensions.ok(public.eva_clinic_whatsapp_video_session_complete('e4900000-0000-4000-8000-000000000001','UNKNOWN',null,null,'provider_outcome_unknown')->>'status'='UNKNOWN',
  'falha da LSX: a sessão vira UNKNOWN');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='e49f0000-0000-4000-8000-000000000001'),1,
  'falha da LSX: a cota volta');
select extensions.ok((select entitlement_restored_at is not null from private.eva_clinic_whatsapp_video_sessions where id='e4900000-0000-4000-8000-000000000001'),
  'a sessão marca que a cota já voltou');
select extensions.is(private.eva_clinic_whatsapp_video_restore_use('e4900000-0000-4000-8000-000000000001','de_novo'),false,
  'devolver de novo não faz nada');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='e49f0000-0000-4000-8000-000000000001'),1,
  'devolver duas vezes não dá cota a mais');
select extensions.throws_ok($$select public.eva_clinic_whatsapp_video_session_complete('e4900000-0000-4000-8000-000000000001','UNKNOWN',null,null,null)$$,
  '23505', null, 'complete repetido é recusado e não devolve de novo');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='e49f0000-0000-4000-8000-000000000001'),1,
  'cota segue igual depois do complete repetido');

select extensions.ok(public.eva_clinic_whatsapp_video_session_complete('e4900000-0000-4000-8000-000000000002','ACTIVE','C-49','https://lsx.example.invalid/s/49',null)->>'status'='ACTIVE',
  'sessão com link: ACTIVE');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='e49f0000-0000-4000-8000-000000000001'),1,
  'sessão que entregou o link não devolve a cota');

select extensions.is(private.eva_clinic_whatsapp_video_expire_unresolved('e49d0000-0000-4000-8000-000000000001'),1,
  'só a tentativa presa há mais de 10 minutos expira');
select extensions.is((select status||':'||safe_error from private.eva_clinic_whatsapp_video_sessions where id='e4900000-0000-4000-8000-000000000003'),
  'UNKNOWN:session_outcome_unresolved', 'tentativa presa vira UNKNOWN');
select extensions.is((select status from private.eva_clinic_whatsapp_video_sessions where id='e4900000-0000-4000-8000-000000000004'),
  'COMMIT_PENDING', 'tentativa recente continua esperando a LSX');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='e49f0000-0000-4000-8000-000000000001'),2,
  'tentativa expirada devolve a cota');
select extensions.is(private.eva_clinic_whatsapp_video_expire_unresolved('e49d0000-0000-4000-8000-000000000001'),0,
  'expirar de novo não acha nada');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='e49f0000-0000-4000-8000-000000000001'),2,
  'expirar de novo não dá cota a mais');
select extensions.is((select count(*)::int from public.eva_event_ledger where aggregate_id='e49f0000-0000-4000-8000-000000000001'
   and event_type='clinic.entitlement.use_restored'),2, 'cada devolução grava um evento');

select * from extensions.finish();
rollback;
