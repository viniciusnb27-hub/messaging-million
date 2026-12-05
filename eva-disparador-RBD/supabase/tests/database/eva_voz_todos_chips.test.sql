-- 20261115600000: eva.voz_todos_chips e eva_voice_test_device_resolve. Dados sintéticos, tudo volta no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

set local session_replication_role = replica;
insert into public.crm_empresas(id, name, slug, active) values
  ('e9200000-0000-4000-8000-00000000000a', 'VZ empresa A', 'vz-empresa-a', true),
  ('e9200000-0000-4000-8000-00000000000b', 'VZ empresa B', 'vz-empresa-b', true);
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('e9200000-0000-4000-8000-0000000000a1', 'e9200000-0000-4000-8000-0000000000f1', 'Chip a1', 'vz-chip-a1', 'uazapi', 'connected'),
  ('e9200000-0000-4000-8000-0000000000a2', 'e9200000-0000-4000-8000-0000000000f1', 'Chip a2', 'vz-chip-a2', 'uazapi', 'disconnected'),
  ('e9200000-0000-4000-8000-0000000000b1', 'e9200000-0000-4000-8000-0000000000f1', 'Chip b1', 'vz-chip-b1', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('e9200000-0000-4000-8000-0000000000a1', 'e9200000-0000-4000-8000-00000000000a'),
  ('e9200000-0000-4000-8000-0000000000a2', 'e9200000-0000-4000-8000-00000000000a'),
  ('e9200000-0000-4000-8000-0000000000b1', 'e9200000-0000-4000-8000-00000000000b');
set local session_replication_role = origin;

select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.voz_todos_chips'),
  false, 'flag eva.voz_todos_chips nasce desligada');
select ok(not has_function_privilege('authenticated',
  'public.eva_voice_test_device_resolve(uuid,text,uuid)', 'execute'), 'authenticated não executa');
select ok(has_function_privilege('service_role',
  'public.eva_voice_test_device_resolve(uuid,text,uuid)', 'execute'), 'service_role executa');

select set_config('request.jwt.claim.role', 'service_role', true);

select is(public.eva_voice_test_device_resolve('e9200000-0000-4000-8000-00000000000a')->>'reason',
  'flag_off', 'flag desligada recusa');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('e9200000-0000-4000-8000-00000000000a', 'eva.voz_todos_chips', true);

select is(public.eva_voice_test_device_resolve('e9200000-0000-4000-8000-00000000000a')->>'device_id',
  'e9200000-0000-4000-8000-0000000000a1', 'único chip conectado é escolhido');
select is(public.eva_voice_test_device_resolve('e9200000-0000-4000-8000-00000000000a', null,
  'e9200000-0000-4000-8000-0000000000a2')->>'reason',
  'device_not_eligible', 'chip desconectado é recusado');
select is(public.eva_voice_test_device_resolve('e9200000-0000-4000-8000-00000000000a', null,
  'e9200000-0000-4000-8000-0000000000b1')->>'reason',
  'device_not_eligible', 'chip de outra empresa é recusado');
select is(public.eva_voice_test_device_resolve('e9200000-0000-4000-8000-00000000000b')->>'reason',
  'flag_off', 'flag é por empresa: B continua desligada');
select throws_ok(
  'select public.eva_voice_test_device_resolve(''e9200000-0000-4000-8000-00000000000a'', ''zz'')',
  '22023', null, 'hash inválido é recusado');

set local session_replication_role = replica;
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status)
values ('e9200000-0000-4000-8000-0000000000c1', 'e9200000-0000-4000-8000-0000000000d1',
  'e9200000-0000-4000-8000-0000000000b1', 'e9200000-0000-4000-8000-00000000000b', '5541992345678', 'active');
set local session_replication_role = origin;
select is(public.eva_voice_test_device_resolve('e9200000-0000-4000-8000-00000000000a',
  encode(extensions.digest(private.eva_canonical_blast_contact_phone_strict('5541992345678'), 'sha256'), 'hex'))->>'reason',
  'conversation_not_found', 'hash de conversa de outra empresa não resolve chip');
select ok(not has_function_privilege('anon',
  'public.eva_voice_test_device_resolve(uuid,text,uuid)', 'execute'), 'anon não executa');
select set_config('request.jwt.claim.role', 'authenticated', true);
select throws_ok(
  'select public.eva_voice_test_device_resolve(''e9200000-0000-4000-8000-00000000000a'')',
  '42501', null, 'quem não é service_role recebe 42501');

select * from finish();
rollback;
