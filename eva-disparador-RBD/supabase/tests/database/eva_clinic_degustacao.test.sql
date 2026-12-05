-- Synthetic database contract only: no patient, provider, or production data.
-- Degustação MobiMedical (20261026210000): 1 consulta grátis (padrão) ou N dias
-- da ativação do portal, sem cobrança; uma por cliente, telefone e CPF; a
-- venda concede e registra quem; acabou, o estado é CANCELADO (LSX inativa) e
-- o agendador emite trial.ended para o CRM.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok(not has_table_privilege('authenticated','private.eva_clinic_degustacoes','select')
  and not has_table_privilege('service_role','private.eva_clinic_degustacoes','insert')
  and not has_table_privilege('authenticated','private.eva_clinic_degustacao_settings','select')
  and not has_table_privilege('service_role','private.eva_clinic_degustacao_ledger','select'),'degustação tables have no API access');
select ok((select bool_and(relrowsecurity) from pg_class where oid in ('private.eva_clinic_degustacoes'::regclass,
  'private.eva_clinic_degustacao_settings'::regclass,'private.eva_clinic_degustacao_ledger'::regclass)),'degustação tables keep RLS');
select ok((select bool_and(exists(select 1 from pg_policy p where p.polrelid=c.oid)) from pg_class c
  where c.oid in ('private.eva_clinic_degustacoes'::regclass,'private.eva_clinic_degustacao_settings'::regclass,
    'private.eva_clinic_degustacao_ledger'::regclass)),'degustação tables have a policy');
select ok(has_function_privilege('service_role','public.eva_clinic_degustacao_tick(integer)','execute')
  and not has_function_privilege('authenticated','public.eva_clinic_degustacao_tick(integer)','execute')
  and not has_function_privilege('anon','public.eva_clinic_degustacao_grant(uuid,uuid,text,text,text)','execute'),
  'only the service role runs the tick; anon never grants');
select ok((select bool_and(p.prosecdef and p.proconfig=array['search_path=""'] and not has_function_privilege('anon',p.oid,'execute'))
  from pg_proc p where p.oid in ('public.eva_clinic_degustacao_grant(uuid,uuid,text,text,text)'::regprocedure,
    'public.eva_clinic_degustacao_settings(uuid)'::regprocedure,
    'public.eva_clinic_degustacao_settings_set(uuid,text,integer,text)'::regprocedure,
    'public.eva_clinic_degustacao_list(uuid)'::regprocedure,
    'public.eva_clinic_degustacao_tick(integer)'::regprocedure,
    'private.eva_clinic_trial_active(uuid)'::regprocedure)),'RPCs are definers with an empty search_path');
select is((select count(*)::integer from pg_proc where proname='eva_clinic_degustacao_patch'),0,'the patch helper is removed');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.clinic_trial'),false,'the flag starts off');
select ok(position('''TRIAL''' in pg_get_functiondef('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure))>0
  and position('lsxTag' in pg_get_functiondef('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure))>0
  and position('lsxTag' in pg_get_functiondef('public.eva_clinic_financial_sync_command(uuid,uuid,text,jsonb)'::regprocedure))>0,
  'the LSX reconciliation accepts TRIAL and carries the Degustação tag');

-- Dono (C-Level), vendedor, dois pacientes do portal e quatro leads.
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('dd010000-0000-4000-8000-000000000001','authenticated','authenticated','owner.trial@example.invalid',now(),now()),
 ('dd010000-0000-4000-8000-000000000002','authenticated','authenticated','seller.trial@example.invalid',now(),now()),
 ('dd010000-0000-4000-8000-000000000003','authenticated','authenticated','patient1.trial@example.invalid',now(),now()),
 ('dd010000-0000-4000-8000-000000000004','authenticated','authenticated','patient4.trial@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('dd010000-0000-4000-8000-000000000001','Synthetic owner',true),
 ('dd010000-0000-4000-8000-000000000002','Synthetic seller',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('dd010000-0000-4000-8000-000000000001','c_level'),('dd010000-0000-4000-8000-000000000002','seller') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'dd010000-0000-4000-8000-000000000001','dd010000-0000-4000-8000-000000000001','Synthetic degustação certification; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('dd010000-0000-4000-8000-000000000001','Synthetic owner','owner.trial@example.invalid',null,null,'c_level','active','supabase'),
 ('dd010000-0000-4000-8000-000000000002','Synthetic seller','seller.trial@example.invalid',null,null,'seller','active','supabase'),
 ('dd010000-0000-4000-8000-000000000003','Synthetic patient 1','patient1.trial@example.invalid','5511988004001','52998224725','client','active','supabase'),
 ('dd010000-0000-4000-8000-000000000004','Synthetic patient 4','patient4.trial@example.invalid','5511988004004','11144477735','client','active','supabase');
-- 20261026490400: the portal phone is confirmed (first-access OTP) before a free trial starts.
update auth.users set phone=case id when 'dd010000-0000-4000-8000-000000000003'::uuid then '5511988004001' else '5511988004004' end,
 phone_confirmed_at=now() where id in ('dd010000-0000-4000-8000-000000000003','dd010000-0000-4000-8000-000000000004');
insert into public.crm_empresas(id,name,slug,active) values ('dd020000-0000-4000-8000-000000000001','Trial Test','trial-test',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('dd020000-0000-4000-8000-000000000001','dd010000-0000-4000-8000-000000000001','admin',true),
 ('dd020000-0000-4000-8000-000000000001','dd010000-0000-4000-8000-000000000002','admin',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('dd030000-0000-4000-8000-000000000001','dd010000-0000-4000-8000-000000000001','dd020000-0000-4000-8000-000000000001','Synthetic clinic agent','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('dd020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','dd030000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('dd040000-0000-4000-8000-000000000001','Synthetic Trial','dd010000-0000-4000-8000-000000000001','dd020000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('dd050000-0000-4000-8000-000000000001','dd040000-0000-4000-8000-000000000001','Synthetic','dd020000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('dd060000-0000-4000-8000-000000000001','dd020000-0000-4000-8000-000000000001','dd040000-0000-4000-8000-000000000001','dd050000-0000-4000-8000-000000000001','Synthetic lead 1','5511988004001'),
 ('dd060000-0000-4000-8000-000000000002','dd020000-0000-4000-8000-000000000001','dd040000-0000-4000-8000-000000000001','dd050000-0000-4000-8000-000000000001','Synthetic lead 2 same phone','(11) 98800-4001'),
 ('dd060000-0000-4000-8000-000000000003','dd020000-0000-4000-8000-000000000001','dd040000-0000-4000-8000-000000000001','dd050000-0000-4000-8000-000000000001','Synthetic lead 3 no phone',null),
 ('dd060000-0000-4000-8000-000000000004','dd020000-0000-4000-8000-000000000001','dd040000-0000-4000-8000-000000000001','dd050000-0000-4000-8000-000000000001','Synthetic lead 4','5511988004004');

-- Catálogo com o Individual 203 da LSX (como no teste da cortesia).
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('dd020000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'dd010000-0000-4000-8000-000000000001');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('dd020000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('dd070000-0000-4000-8000-000000000001','dd020000-0000-4000-8000-000000000001','mobimedical','Individual','monthly',3990,true,'trial-fixture','pa_individual');
select set_config('request.jwt.claim.role','service_role',true);
select is(public.eva_finance_approve_patient_plan_offer('dd020000-0000-4000-8000-000000000001','dd010000-0000-4000-8000-000000000001',
  'dd070000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'INDIVIDUAL','synthetic laboratory','trial-individual',
  now()-interval '1 day',now()+interval '1 year','trial-approval-1','Synthetic approval; no provider effects')->>'totalLives','1','Individual offer approved');
select set_config('request.jwt.claim.role','',true);

create function pg_temp.state(p_client uuid) returns jsonb language sql as $$
  select private.eva_patient_plan_financial_state('dd020000-0000-4000-8000-000000000001',
    (select id from public.eva_products where code='MOBIMEDICAL'),p_client) $$;
create function pg_temp.trial(p_client uuid) returns private.eva_clinic_degustacoes language sql as $$
  select * from private.eva_clinic_degustacoes where client_id=p_client $$;
create function pg_temp.events(p_type text,p_client uuid) returns integer language sql as $$
  select count(*)::integer from public.eva_event_ledger where event_type=p_type and payload->>'client_id'=p_client::text $$;

-- Flag desligada: nada é concedido nem configurado.
select set_config('request.jwt.claim.role','service_role',true);
select throws_ok($$select public.eva_clinic_degustacao_grant('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000001',
  'SPIN','agent:dd030000-0000-4000-8000-000000000001','Oferta no SPIN')$$,'42501','clinic_degustacao_disabled','with the flag off nothing is granted');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('dd020000-0000-4000-8000-000000000001','eva.clinic_trial',true);
select throws_ok($$select public.eva_clinic_degustacao_grant('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000001',
  'SPIN',' ','Oferta no SPIN')$$,'22023','clinic_degustacao_grantor_required','the service role must say who granted');
select throws_ok($$select public.eva_clinic_degustacao_grant('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000001',
  'VENDEDOR','agent:x','Oferta')$$,'22023','clinic_degustacao_grantor_required','the service role grants only as SPIN or revenda');
select throws_ok($$select public.eva_clinic_degustacao_grant('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000003',
  'SPIN','agent:dd030000-0000-4000-8000-000000000001','Oferta no SPIN')$$,'22023','clinic_degustacao_phone_required','a phone is required');

-- SPIN concede: CONCEDIDA, o prazo ainda não corre.
select is(public.eva_clinic_degustacao_grant('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000001',
  'SPIN','agent:dd030000-0000-4000-8000-000000000001','Oferta no SPIN')->>'outcome','GRANTED','SPIN grants the trial');
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000001')).status,'CONCEDIDA','it waits for the portal');
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000001')).kind,'CONSULTA','the default is one consultation');
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000001')).granted_by_ref,'agent:dd030000-0000-4000-8000-000000000001','who granted is recorded');
select is(public.eva_clinic_degustacao_grant('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000001',
  'SPIN','agent:dd030000-0000-4000-8000-000000000001','De novo')->>'replayed','true','granting again is a replay');
select is(public.eva_clinic_degustacao_grant('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000002',
  'SPIN','agent:dd030000-0000-4000-8000-000000000001','Outro lead')->>'denyReason','PHONE_ALREADY_USED','one trial per phone');
select is((select count(*)::integer from private.eva_clinic_degustacoes where client_id='dd060000-0000-4000-8000-000000000002'),0,
  'and the second lead gets no row');
select is(pg_temp.state('dd060000-0000-4000-8000-000000000001')->>'financialStatus','PENDENTE','no access before the portal');
select is((select count(*)::integer from private.eva_clinic_trial_active('dd020000-0000-4000-8000-000000000001')),0,'not active yet');
select set_config('request.jwt.claim.role','',true);

-- Ativação do portal: o vínculo ACTIVE liga a degustação e o prazo começa.
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
 values('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000001','dd010000-0000-4000-8000-000000000003','ACTIVE');
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000001')).status,'ATIVA','the portal activation starts the trial');
select ok((pg_temp.trial('dd060000-0000-4000-8000-000000000001')).cpf_sha256 is not null,'the CPF hash is bound at activation');
select is(pg_temp.state('dd060000-0000-4000-8000-000000000001')->>'financialStatus','PAGANTE','the trial client is PAGANTE');
select is(pg_temp.state('dd060000-0000-4000-8000-000000000001')->>'providerPlanId','203','as an LSX Individual');
select is(pg_temp.state('dd060000-0000-4000-8000-000000000001')->>'billingMode','TRIAL','paid by nobody');
select is(pg_temp.state('dd060000-0000-4000-8000-000000000001')->>'lsxTag','TRIAL','tagged Degustação in LSX');
select is(pg_temp.state('dd060000-0000-4000-8000-000000000001')->>'planLabel','Degustação: 1 consulta grátis','the portal label');
select is(pg_temp.state('dd060000-0000-4000-8000-000000000001')->>'trialConsultationsLeft','1','one consultation left');
select is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('dd020000-0000-4000-8000-000000000001',
  current_setting('test.product')::uuid,'dd060000-0000-4000-8000-000000000001')),1,'the pronto atendimento has evidence');
select is((select count(*)::integer from public.eva_finance_contracts where source_lead_id='dd060000-0000-4000-8000-000000000001'),0,'no contract');
select is(pg_temp.events('trial.started','dd060000-0000-4000-8000-000000000001'),1,'trial.started is in the ledger');
select ok((select bool_and(not (payload ? 'cpf') and not (payload ? 'phone')) from public.eva_event_ledger
  where event_type in ('trial.started','trial.ended','consultation.used')),'events carry no personal data');
select ok((select bool_and(aggregate_type='client' and aggregate_id='dd060000-0000-4000-8000-000000000001') from public.eva_event_ledger
  where event_type='trial.started' and payload->>'client_id'='dd060000-0000-4000-8000-000000000001'),'events are on the client aggregate');
select set_config('request.jwt.claim.role','service_role',true);
select results_eq($$select client_id,kind from private.eva_clinic_trial_active('dd020000-0000-4000-8000-000000000001')$$,
  $$values ('dd060000-0000-4000-8000-000000000001'::uuid,'CONSULTA'::text)$$,'the status function sees DEGUSTACAO');
select set_config('request.jwt.claim.role','',true);

-- Consulta usada (recibo terminal FINISHED): acabou, LSX inativa, CRM recebe trial.ended.
insert into private.eva_clinic_emergency_sessions(id,empresa_id,product_id,beneficiary_client_id,actor_user_id,idempotency_key,status,access_kind)
 values('dd080000-0000-4000-8000-000000000001','dd020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  'dd060000-0000-4000-8000-000000000001','dd010000-0000-4000-8000-000000000003',gen_random_uuid(),'FINISHED','PAID');
insert into private.eva_clinic_consultation_terminal_receipts(attempt_id,empresa_id,product_id,client_id,consultation_code,status,ended_at,
  receipt_hash,doctor_cpf_hash,doctor_crm_hash,command_id)
 values('dd080000-0000-4000-8000-000000000001','dd020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  'dd060000-0000-4000-8000-000000000001','synthetic-consult-1','FINISHED',now(),repeat('a',64),repeat('b',64),repeat('c',64),
  (pg_temp.trial('dd060000-0000-4000-8000-000000000001')).grant_command_id);
select is(pg_temp.state('dd060000-0000-4000-8000-000000000001')->>'financialStatus','CANCELADO','after the consultation access ends');
select is(pg_temp.state('dd060000-0000-4000-8000-000000000001')->>'billingMode','TRIAL','with billing mode TRIAL for the LSX reconciliation');
select is(pg_temp.state('dd060000-0000-4000-8000-000000000001')->>'canConsultPaid','false','the pronto atendimento closes');
select is(pg_temp.state('dd060000-0000-4000-8000-000000000001')->>'trialEnded','true','marked so the status goes back to lead');
select set_config('request.jwt.claim.role','service_role',true);
select is((select count(*)::integer from private.eva_clinic_trial_active('dd020000-0000-4000-8000-000000000001')),0,'no longer DEGUSTACAO');
select is(public.eva_clinic_degustacao_tick(100)->>'ended','1','the scheduler ends it');
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000001')).status,'ENCERRADA','ENCERRADA');
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000001')).close_reason,'consultation_used','because the consultation was used');
select is(pg_temp.events('consultation.used','dd060000-0000-4000-8000-000000000001'),1,'consultation.used is in the ledger');
select is((select payload->>'access_kind' from public.eva_event_ledger where event_type='consultation.used'
  and payload->>'client_id'='dd060000-0000-4000-8000-000000000001'),'TRIAL','consultation.used says TRIAL');
select is((select payload->>'end_reason' from public.eva_event_ledger where event_type='trial.ended'
  and payload->>'client_id'='dd060000-0000-4000-8000-000000000001'),'consultation_used','trial.ended carries end_reason');
select is((select payload->>'next_action' from public.eva_event_ledger where event_type='trial.ended'
  and payload->>'client_id'='dd060000-0000-4000-8000-000000000001'),'OFFER_PLAN','trial.ended sends the client to the sale');
select is((select status from public.eva_clinic_entitlements where source_ref like 'clinic-degustacao:%'
  and client_id='dd060000-0000-4000-8000-000000000001'),'EXPIRED','the PA entitlement expires');
select is(public.eva_clinic_degustacao_tick(100)->>'ended','0','the tick is idempotent');
select set_config('request.jwt.claim.role','',true);
select throws_ok($$update private.eva_clinic_degustacoes set status='ATIVA',closed_at=null where client_id='dd060000-0000-4000-8000-000000000001'$$,
  '42501','clinic_degustacao_record_immutable','an ended trial stays ended');

-- Diretoria: padrão 7 dias; vendedor fora do lead é recusado; Diretoria concede.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"dd010000-0000-4000-8000-000000000002"}',true);
set local role authenticated;
select is(public.eva_clinic_degustacao_settings('dd020000-0000-4000-8000-000000000001')->>'allowed','false','a seller does not see the settings');
select throws_ok($$select public.eva_clinic_degustacao_settings_set('dd020000-0000-4000-8000-000000000001','DIAS',7,'Teste')$$,
  '42501',null,'a seller cannot change the default');
select throws_ok($$select public.eva_clinic_degustacao_grant('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000004',
  'VENDEDOR',null,'Oferta')$$,'42501',null,'a seller outside the lead cannot grant');
select throws_ok($$select public.eva_clinic_degustacao_grant('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000004',
  'SPIN',null,'Oferta')$$,'42501','clinic_degustacao_grantor_denied','a signed-in user cannot act as SPIN');
reset role;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"dd010000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(public.eva_clinic_degustacao_settings('dd020000-0000-4000-8000-000000000001')#>>'{settings,kind}','CONSULTA','default is CONSULTA');
select is(public.eva_clinic_degustacao_settings_set('dd020000-0000-4000-8000-000000000001','DIAS',7,'Campanha de 7 dias')#>>'{settings,kind}',
  'DIAS','the Diretoria sets 7 days for the product');
select is(public.eva_clinic_degustacao_grant('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000004',
  'DIRETORIA',null,'Paciente indicado')->>'outcome','GRANTED','the Diretoria grants');
reset role;
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000004')).granted_by_ref,'user:dd010000-0000-4000-8000-000000000001','the user who granted');
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000004')).kind,'DIAS','the product default applies');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
 values('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000004','dd010000-0000-4000-8000-000000000004','ACTIVE');
select is(pg_temp.state('dd060000-0000-4000-8000-000000000004')->>'planLabel',
  'Degustação até '||to_char((now() at time zone 'America/Sao_Paulo')::date+6,'DD/MM'),'7 days counting today');

-- Passada a data: CANCELADO e o agendador encerra por data.
alter table private.eva_clinic_degustacoes disable trigger eva_clinic_degustacoes_guard;
update private.eva_clinic_degustacoes set portal_activated_at=now()-interval '8 days',ends_at=now()-interval '1 day'
 where client_id='dd060000-0000-4000-8000-000000000004';
alter table private.eva_clinic_degustacoes enable trigger eva_clinic_degustacoes_guard;
select is(pg_temp.state('dd060000-0000-4000-8000-000000000004')->>'financialStatus','CANCELADO','after the date access ends');
select set_config('request.jwt.claim.role','service_role',true);
select is(public.eva_clinic_degustacao_tick(100)->>'ended','1','the scheduler ends it by date');
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000004')).close_reason,'expired_date','because the date passed');
select set_config('request.jwt.claim.role','',true);

-- A Diretoria lista quem concedeu.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"dd010000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(jsonb_array_length(public.eva_clinic_degustacao_list('dd020000-0000-4000-8000-000000000001')->'items'),2,'two trials listed');
reset role;

-- 20261026490400 (revisão de 25/10, item 19): prova de posse antes da consulta grátis.
insert into auth.users(id,aud,role,email,phone,phone_confirmed_at,created_at,updated_at) values
 ('dd010000-0000-4000-8000-000000000005','authenticated','authenticated','patient5.trial@example.invalid','5511988004005',null,now(),now()),
 ('dd010000-0000-4000-8000-000000000006','authenticated','authenticated','patient6.trial@example.invalid','5511988004006',now(),now(),now()),
 ('dd010000-0000-4000-8000-000000000007','authenticated','authenticated','patient7.trial@example.invalid','+5511988004001',now(),now(),now());
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('dd010000-0000-4000-8000-000000000005','Synthetic patient 5','patient5.trial@example.invalid','5511988004005','12345678909','client','active','supabase'),
 ('dd010000-0000-4000-8000-000000000006','Synthetic patient 6','patient6.trial@example.invalid','5511988004006','98765432100','client','active','supabase'),
 ('dd010000-0000-4000-8000-000000000007','Synthetic patient 7','patient7.trial@example.invalid','5511988004007','22233344405','client','active','supabase');
-- The CPF of patient 6 already belongs to someone else with another name.
insert into public.eva_finance_customers(empresa_id,person_kind,legal_name,document)
 values('dd020000-0000-4000-8000-000000000001','person','Outra Pessoa Qualquer','98765432100');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('dd060000-0000-4000-8000-000000000005','dd020000-0000-4000-8000-000000000001','dd040000-0000-4000-8000-000000000001','dd050000-0000-4000-8000-000000000001','Synthetic lead 5','5511988004005'),
 ('dd060000-0000-4000-8000-000000000006','dd020000-0000-4000-8000-000000000001','dd040000-0000-4000-8000-000000000001','dd050000-0000-4000-8000-000000000001','Synthetic lead 6','5511988004006'),
 ('dd060000-0000-4000-8000-000000000007','dd020000-0000-4000-8000-000000000001','dd040000-0000-4000-8000-000000000001','dd050000-0000-4000-8000-000000000001','Synthetic lead 7','5511988004007');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select set_config('request.jwt.claim.role','service_role',true);
select is((select count(*)::integer from (select public.eva_clinic_degustacao_grant('dd020000-0000-4000-8000-000000000001',c,
  'SPIN','agent:dd030000-0000-4000-8000-000000000001','Oferta no SPIN')->>'outcome' o
  from unnest(array['dd060000-0000-4000-8000-000000000005','dd060000-0000-4000-8000-000000000006',
    'dd060000-0000-4000-8000-000000000007']::uuid[]) c) g where g.o='GRANTED'),3,'three more trials granted');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000005','dd010000-0000-4000-8000-000000000005','ACTIVE'),
 ('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000006','dd010000-0000-4000-8000-000000000006','ACTIVE'),
 ('dd020000-0000-4000-8000-000000000001','dd060000-0000-4000-8000-000000000007','dd010000-0000-4000-8000-000000000007','ACTIVE');
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000005')).status,'CONCEDIDA','an unconfirmed portal phone does not start the trial');
select is(pg_temp.state('dd060000-0000-4000-8000-000000000005')->>'financialStatus','PENDENTE','and gives no access');
select is((select evidence->>'reasonCode' from public.eva_data_quality_issues where entity_type='clinic.degustacao'
  and entity_id=(pg_temp.trial('dd060000-0000-4000-8000-000000000005')).id and status='OPEN'),'PHONE_NOT_CONFIRMED','the Diretoria sees why');
select ok((select not (evidence ? 'cpf') and not (evidence ? 'phone') and not (evidence ? 'name') from public.eva_data_quality_issues
  where entity_type='clinic.degustacao' and entity_id=(pg_temp.trial('dd060000-0000-4000-8000-000000000005')).id),'with no personal data');
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000006')).status,'CONCEDIDA','a name that does not match the CPF does not start it');
select is((select evidence->>'reasonCode' from public.eva_data_quality_issues where entity_type='clinic.degustacao'
  and entity_id=(pg_temp.trial('dd060000-0000-4000-8000-000000000006')).id and status='OPEN'),'CPF_NAME_MISMATCH','name x CPF is reviewed');
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000007')).status,'CANCELADA','a confirmed phone already used by another trial cancels it');
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000007')).close_reason,'phone_already_used','one free trial per phone');
-- The patient confirms the phone: the scheduler starts the trial.
update auth.users set phone_confirmed_at=now() where id='dd010000-0000-4000-8000-000000000005';
select public.eva_clinic_degustacao_tick(100);
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000005')).status,'ATIVA','after the confirmation the trial starts');
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000005')).portal_phone_sha256,encode(extensions.digest('11988004005','sha256'),'hex'),
  'bound to the confirmed phone');
select ok(private.eva_clinic_degustacao_same_name('José da Silva','JOSE SILVA')
  and not private.eva_clinic_degustacao_same_name('José da Silva','Maria da Silva'),'names compare first and last name, without accents');
select set_config('request.jwt.claim.role','',true);

-- 20261026750000 (decisão do dono, 26/10): padrão 1 consulta; quem já recebeu não muda.
select is((select column_default from information_schema.columns where table_schema='private'
  and table_name='eva_clinic_degustacao_settings' and column_name='kind'),'''CONSULTA''::text','the column default is CONSULTA');
select is((select column_default from information_schema.columns where table_schema='private'
  and table_name='eva_clinic_degustacao_settings' and column_name='consultations'),'1','the column default is one consultation');
select is(private.eva_clinic_degustacao_config('dd020000-0000-4000-8000-000000000001'::uuid,gen_random_uuid())->>'kind','CONSULTA',
  'a product without settings defaults to one consultation');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"dd010000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(public.eva_clinic_degustacao_settings_set('dd020000-0000-4000-8000-000000000001','CONSULTA',7,'Decisão do dono 26/10')#>>'{settings,kind}',
  'CONSULTA','the Diretoria goes back to one consultation');
reset role;
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000004')).kind,'DIAS','a trial already granted keeps its mode');
select is((pg_temp.trial('dd060000-0000-4000-8000-000000000004')).days_granted,7,'and its days');

select * from finish();
rollback;
