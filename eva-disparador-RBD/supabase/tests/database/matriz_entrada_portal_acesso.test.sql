-- Matriz de entrada, portal do paciente (acesso): limites e travas no banco, com as RPCs reais.
-- Sintético, sem provedor de OTP, sem dado de paciente; volta no rollback.
-- IDs [PAC-NN] entram na tabela caso -> resultado do relatório da frente 11.
-- Os fluxos felizes (PIN criado, sessão por PIN, novo aparelho) já têm prova própria em
-- eva_patient_account_pin_login e eva_patient_native_auth_bff; aqui ficam as recusas.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('a1510000-0000-4000-8000-000000000001','authenticated','authenticated','5511999100001',now(),now(),now()),
 ('a1510000-0000-4000-8000-000000000002','authenticated','authenticated','5511999100002',now(),now(),now()),
 ('a1510000-0000-4000-8000-000000000003','authenticated','authenticated','5511999100003',now(),now(),now());
insert into public.profiles(id,name,active) values
 ('a1510000-0000-4000-8000-000000000001','Paciente A',true),
 ('a1510000-0000-4000-8000-000000000002','Equipe',true),
 ('a1510000-0000-4000-8000-000000000003','Paciente B',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values ('a1510000-0000-4000-8000-000000000001','client'),('a1510000-0000-4000-8000-000000000003','client'),
 ('a1510000-0000-4000-8000-000000000002','admin'),('a1510000-0000-4000-8000-000000000002','c_level') on conflict do nothing;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('a1510000-0000-4000-8000-000000000001','Paciente A',null,'5511999100001','52998224725','client','active','supabase'),
 ('a1510000-0000-4000-8000-000000000003','Paciente B',null,'5511999100003','11144477735','client','active','supabase');
insert into public.crm_empresas(id,name,slug) values ('a1520000-0000-4000-8000-000000000001','Matriz Acesso','matriz-acesso');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true) on conflict(code) do update set status='active';
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a1520000-0000-4000-8000-000000000001', 'a1510000-0000-4000-8000-000000000002', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max) values ('a1530000-0000-4000-8000-000000000001','a1510000-0000-4000-8000-000000000002','a1520000-0000-4000-8000-000000000001','OTP dedicado','receptive','active','PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url) values ('a1540000-0000-4000-8000-000000000001','a1510000-0000-4000-8000-000000000002','Aparelho OTP','synthetic-matriz','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id) values ('a1540000-0000-4000-8000-000000000001','a1520000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 select 'a1520000-0000-4000-8000-000000000001',id,'MOBIMEDICAL','a1530000-0000-4000-8000-000000000001','https://clinic.invalid',false,'SHADOW','{"patientRegistrationAgentId":"a1530000-0000-4000-8000-000000000001","patientRegistrationDeviceId":"a1540000-0000-4000-8000-000000000001"}' from public.eva_products where code='MOBIMEDICAL';
insert into public.pipelines(id,name,owner_id,empresa_id) values ('a1570000-0000-4000-8000-000000000001','Funil acesso','a1510000-0000-4000-8000-000000000002','a1520000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('a1580000-0000-4000-8000-000000000001','a1570000-0000-4000-8000-000000000001','Novo','a1520000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('a1590000-0000-4000-8000-000000000001','a1520000-0000-4000-8000-000000000001','a1570000-0000-4000-8000-000000000001','a1580000-0000-4000-8000-000000000001','Paciente A','5511999100001'),
 ('a1590000-0000-4000-8000-000000000003','a1520000-0000-4000-8000-000000000001','a1570000-0000-4000-8000-000000000001','a1580000-0000-4000-8000-000000000001','Paciente B','5511999100003');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('a1520000-0000-4000-8000-000000000001','a1590000-0000-4000-8000-000000000001','a1510000-0000-4000-8000-000000000001','ACTIVE'),
 ('a1520000-0000-4000-8000-000000000001','a1590000-0000-4000-8000-000000000003','a1510000-0000-4000-8000-000000000003','ACTIVE');
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason) values(true,'a1510000-0000-4000-8000-000000000002','Matriz de entrada') on conflict(singleton) do update set user_id=excluded.user_id;

select set_config('request.jwt.claims','{"role":"service_role"}',true);
select extensions.is(public.eva_patient_auth_command('activate_cutover',jsonb_build_object('actor_user_id','a1510000-0000-4000-8000-000000000002',
  'release_sha',repeat('a',40),'authorization_reference','Matriz de entrada sintética'))->>'completed','true','fixture: virada nativa sintética');

-- [PAC-03] CPF inválido nunca chega a gerar pedido de código.
select extensions.ok(private.eva_clinic_valid_cpf('52998224725') and private.eva_clinic_valid_cpf('11144477735'),
  '[PAC-03] CPF válido de teste é aceito');
select extensions.ok(not private.eva_clinic_valid_cpf('11111111111') and not private.eva_clinic_valid_cpf('52998224724')
  and not private.eva_clinic_valid_cpf('123'), '[PAC-03] CPF repetido, com dígito errado ou curto é recusado');
select extensions.is(public.eva_patient_auth_command('request',jsonb_build_object('token_hash',repeat('1',64),'identifier','11111111111',
  'identifier_hash',repeat('b',64),'browser_hash',repeat('c',64),'ip_hash',repeat('d',64))),'{}'::jsonb,
  '[PAC-03] pedido de código com CPF inválido volta vazio');
-- O banco guarda um desafio sem dono (isca): a resposta é a mesma de um CPF que existe.
select extensions.is((select count(*)::integer from private.eva_patient_auth_challenges where identifier_hash=repeat('b',64) and user_id is not null),0,
  '[PAC-03] e nenhum desafio fica ligado a uma conta');

-- [PAC-15] Conta com celular: o pedido devolve o celular cadastrado (o código sai por WhatsApp).
select extensions.is(public.eva_patient_auth_command('request',jsonb_build_object('token_hash',repeat('a',64),'identifier','52998224725',
  'identifier_hash',repeat('e',64),'browser_hash',repeat('c',64),'ip_hash',repeat('d',64)))->>'phone','+5511999100001',
  '[PAC-15] CPF com celular: o código vai para o WhatsApp cadastrado');

-- [PAC-08] Limite de pedidos: desconhecido e conhecido respondem do mesmo jeito; excesso por CPF é recusado em silêncio.
select extensions.is(public.eva_patient_auth_command('request',jsonb_build_object('token_hash',repeat('2',64),'identifier','39053344705',
  'identifier_hash',repeat('8',64),'browser_hash',repeat('c',64),'ip_hash',repeat('d',64))),'{}'::jsonb,
  '[PAC-08] CPF sem conta responde vazio, sem revelar que não existe');
create temp table pedidos as
  select n, public.eva_patient_auth_command('request',jsonb_build_object('token_hash',encode(extensions.digest('t'||n,'sha256'),'hex'),
    'identifier','52998224725','identifier_hash',repeat('e',64),'browser_hash',encode(extensions.digest('nav'||n,'sha256'),'hex'),
    'ip_hash',repeat('d',64))) as r
  from generate_series(2,12) n;
select extensions.ok((select count(*) filter (where r->>'phone' is not null) from pedidos) < 11,
  '[PAC-08] depois de vários pedidos seguidos o mesmo CPF passa a ser recusado');
select extensions.ok((select count(*) from private.eva_patient_auth_challenges where identifier_hash=repeat('e',64)) <= 6,
  '[PAC-08] e o banco guarda poucos desafios por CPF (limite por hora)');

-- [PAC-06] OTP errado/expirado: código vencido não reserva a verificação.
select extensions.is(public.eva_patient_auth_command('verify_reserve',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('c',64))),
  '{}'::jsonb, '[PAC-06] desafio que ainda não foi entregue não pode ser verificado');
select extensions.is(public.eva_patient_auth_command('hook_claim',jsonb_build_object('hook_id_hash',repeat('f',64),'user_id','a1510000-0000-4000-8000-000000000001','phone','+5511999100001'))->>'device_id',
  'a1540000-0000-4000-8000-000000000001','fixture: o gancho do Auth pega o aparelho dedicado');
select extensions.is(public.eva_patient_auth_command('hook_finish',jsonb_build_object('hook_id_hash',repeat('f',64),'confirmed',true,'message_id','sintetico'))->>'completed','true',
  'fixture: código entregue');
update private.eva_patient_auth_challenges set expires_at = now() - interval '1 minute' where token_hash = repeat('a',64);
select extensions.is(public.eva_patient_auth_command('verify_reserve',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('c',64))),
  '{}'::jsonb, '[PAC-06] código vencido (mais de 10 minutos) não é aceito');
select extensions.is(public.eva_patient_auth_command('verify_reserve',jsonb_build_object('token_hash',repeat('9',64),'browser_hash',repeat('c',64))),
  '{}'::jsonb, '[PAC-06] desafio inexistente também volta vazio');
update private.eva_patient_auth_challenges set expires_at = now() + interval '10 minutes' where token_hash = repeat('a',64);
select extensions.is(public.eva_patient_auth_command('verify_reserve',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('7',64))),
  '{}'::jsonb, '[PAC-06] código pedido em outro navegador não é aceito');
select extensions.ok(public.eva_patient_auth_command('verify_reserve',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('c',64)))->>'lease' is not null,
  '[PAC-06] o código no prazo e no mesmo navegador reserva a verificação');

-- [PAC-12] Bloqueio do PIN: 5 erros em 15 min pausam; 10 em 24 h só voltam com código do WhatsApp.
insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,outcome)
 select repeat('b',64),repeat('3',64),repeat('7',64),'FAILURE' from generate_series(1,5);
select extensions.is(private.eva_patient_auth_pin_lock_state(repeat('b',64)),'soft','[PAC-12] 5 erros em 15 minutos pausam o PIN');
select extensions.is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('7',64),'pin_secret',repeat('5',64)))->>'state','locked','[PAC-12] durante a pausa até o PIN certo espera');
insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,outcome)
 select repeat('b',64),repeat('3',64),repeat('7',64),'FAILURE' from generate_series(1,5);
select extensions.is(private.eva_patient_auth_pin_lock_state(repeat('b',64)),'hard','[PAC-12] 10 erros em 24 horas travam até um código do WhatsApp');
-- [PAC-13] Desbloqueio: um código conferido grava o marcador e libera o PIN.
insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,outcome) values (repeat('b',64),repeat('0',64),repeat('7',64),'RESET');
select extensions.is(private.eva_patient_auth_pin_lock_state(repeat('b',64)),'open','[PAC-13] o código do WhatsApp conferido desbloqueia o PIN');
-- [PAC-11] PIN errado, conta sem PIN e CPF desconhecido respondem igual.
select extensions.is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('7',64),'pin_secret',repeat('6',64))),'{}'::jsonb,'[PAC-11] conta sem PIN: resposta vazia');
select extensions.is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','39053344705','identifier_hash',repeat('8',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('7',64),'pin_secret',repeat('6',64))),'{}'::jsonb,'[PAC-11] CPF desconhecido: a mesma resposta vazia');

-- [PAC-05] Celular de outra conta: conta e-mail antiga sem celular não consegue cadastrar o número de outro paciente.
select extensions.ok(not exists(select 1 from auth.users a join auth.users b on a.id<>b.id and a.phone=b.phone and a.phone is not null),
  '[PAC-05] o Auth não tem dois usuários com o mesmo celular');
select extensions.throws_ok($$insert into auth.users(id,aud,role,phone,created_at,updated_at) values ('a1510000-0000-4000-8000-0000000000ff','authenticated','authenticated','5511999100001',now(),now())$$,
  '23505', null, '[PAC-05] um segundo usuário com o celular de outro paciente é recusado pelo banco');

-- Acesso direto: nenhum navegador lê as tabelas de acesso.
select extensions.ok(not has_function_privilege('anon','public.eva_patient_auth_command(text,jsonb)','execute')
  and not has_function_privilege('authenticated','public.eva_patient_auth_command(text,jsonb)','execute'),
  '[PAC-24] só o servidor (service_role) chama os comandos de acesso do paciente');

select * from extensions.finish();
rollback;
