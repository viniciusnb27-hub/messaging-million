-- 20261106110000_eva_patient_mobile_account: exclusão de conta e push devices.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

select extensions.has_function('public', 'eva_patient_account_delete_request', array['text'], 'RPC de exclusão existe');
select extensions.hasnt_function('public', 'eva_patient_legal_current', array[]::text[], 'versão legal não é RPC: o BFF serve /legal/current');
select extensions.has_function('public', 'eva_patient_push_device_register',
  array['text', 'text', 'text', 'text', 'text'], 'RPC de registro de push existe');
select extensions.has_function('public', 'eva_patient_push_device_unregister', array['text'], 'RPC de desvinculo de push existe');
select ok(has_function_privilege('authenticated', 'public.eva_patient_push_device_unregister(text)', 'EXECUTE'), 'unregister: authenticated executa');
select ok(not has_function_privilege('anon', 'public.eva_patient_push_device_unregister(text)', 'EXECUTE'), 'unregister: anon não executa');
select ok(not has_function_privilege('service_role', 'public.eva_patient_push_device_unregister(text)', 'EXECUTE'), 'unregister: service_role não executa');
select ok((select p.prosecdef and p.proconfig @> array['search_path=""'] and position('eva_patient_privacy_actor' in pg_get_functiondef(p.oid)) > 0
  from pg_proc p where p.oid = 'public.eva_patient_push_device_unregister(text)'::regprocedure), 'unregister: DEFINER, search_path vazio e actor da sessão');

select ok(has_function_privilege('authenticated', 'public.eva_patient_account_delete_request(text)', 'EXECUTE'), 'exclusão: authenticated executa');
select ok(not has_function_privilege('anon', 'public.eva_patient_account_delete_request(text)', 'EXECUTE'), 'exclusão: anon não executa');
select ok(has_function_privilege('authenticated', 'public.eva_patient_push_device_register(text,text,text,text,text)', 'EXECUTE'), 'push: authenticated executa');
select ok(not has_function_privilege('anon', 'public.eva_patient_push_device_register(text,text,text,text,text)', 'EXECUTE'), 'push: anon não executa');

select ok(
  position('eva_patient_privacy_actor' in pg_get_functiondef('public.eva_patient_account_delete_request(text)'::regprocedure)) > 0
  and position('eva_patient_privacy_actor' in pg_get_functiondef('public.eva_patient_push_device_register(text,text,text,text,text)'::regprocedure)) > 0,
  'as 2 RPCs validam a prova do aparelho (x-eva-patient-proof) pelo mesmo ator das outras eva_patient_*');
select ok(
  position('submit_privacy_request' in pg_get_functiondef('public.eva_patient_account_delete_request(text)'::regprocedure)) > 0,
  'exclusão usa submit_privacy_request(erasure)');

select ok((select relrowsecurity from pg_class where oid = 'private.eva_patient_push_devices'::regclass), 'push devices: RLS ligada');
select ok(exists(select 1 from pg_policies where schemaname = 'private' and tablename = 'eva_patient_push_devices'), 'push devices: tem policy');
select ok(exists(select 1 from pg_constraint where conrelid = 'private.eva_patient_push_devices'::regclass and contype = 'u'
  and conkey = array[(select attnum from pg_attribute where attrelid = 'private.eva_patient_push_devices'::regclass and attname = 'device_hash')]),
  'push devices: unique por device_hash');
select ok(not has_table_privilege('anon', 'private.eva_patient_push_devices', 'SELECT'), 'push devices: anon sem acesso');
select ok(not has_table_privilege('authenticated', 'private.eva_patient_push_devices', 'SELECT'), 'push devices: authenticated sem acesso direto');
select ok(exists(select 1 from private.eva_feature_flag_defaults where flag_key = 'eva.patient_push_send' and enabled = false), 'flag eva.patient_push_send nasce OFF');

-- Sem sessão de paciente, as RPCs recusam.
set local role authenticated;
select throws_ok($$select public.eva_patient_account_delete_request(null)$$, '42501', null, 'exclusão sem sessão é recusada');
select throws_ok($$select public.eva_patient_push_device_register('hashhashhashhash01', 'ios', 'tokentokentokentoken', '1.0.0', 'mobimedical')$$, '42501', null, 'push sem sessão é recusado');
select throws_ok($$select public.eva_patient_push_device_unregister('hashhashhashhash01')$$, '42501', null, 'unregister sem sessão é recusado');
reset role;

-- 20261106120000_eva_patient_mobile_sessions: sessões do BFF do app.
select ok(not has_function_privilege('anon', 'public.eva_patient_mobile_session_command(text,jsonb)', 'EXECUTE'), 'sessão: anon não executa');
select ok(not has_function_privilege('authenticated', 'public.eva_patient_mobile_session_command(text,jsonb)', 'EXECUTE'), 'sessão: authenticated não executa');
select ok(has_function_privilege('service_role', 'public.eva_patient_mobile_session_command(text,jsonb)', 'EXECUTE'), 'sessão: service_role executa');
select ok((select p.prosecdef and p.proconfig @> array['search_path=""'] from pg_proc p
  where p.oid = 'public.eva_patient_mobile_session_command(text,jsonb)'::regprocedure),
  'sessão: DEFINER com search_path vazio');
select ok((select bool_and(c.relrowsecurity) from pg_class c where c.oid in (
  'private.eva_patient_mobile_sessions'::regclass,
  'private.eva_patient_mobile_refresh_used'::regclass,
  'private.eva_patient_mobile_rate_events'::regclass)), 'sessão: RLS ligada nas 3 tabelas');
select ok(not has_table_privilege('service_role', 'private.eva_patient_mobile_sessions', 'SELECT'), 'sessão: tabela sem acesso direto');

select throws_ok($$select public.eva_patient_mobile_session_command('rate', '{}'::jsonb)$$, '42501', null, 'sessão: sem papel service_role é recusado');

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select ok(public.eva_patient_mobile_session_command('create', jsonb_build_object(
  'device_hash', repeat('a', 64), 'state', 'active', 'jar', 'chave~selado',
  'access_hash', repeat('b', 64), 'access_ttl', 900,
  'refresh_hash', repeat('c', 64), 'refresh_ttl', 3600)) ? 'session_id', 'sessão: cria');
select is(public.eva_patient_mobile_session_command('authenticate', jsonb_build_object(
  'access_hash', repeat('b', 64), 'device_hash', repeat('f', 64)))->>'state', 'invalid',
  'sessão: token de acesso com outro aparelho é inválido');
select is(public.eva_patient_mobile_session_command('refresh', jsonb_build_object(
  'refresh_hash', repeat('c', 64), 'device_hash', repeat('f', 64), 'access_hash', repeat('d', 64),
  'access_ttl', 900, 'new_refresh_hash', repeat('e', 64), 'refresh_ttl', 3600))->>'state', 'invalid',
  'sessão: refresh com outro aparelho é inválido');
select is(public.eva_patient_mobile_session_command('refresh', jsonb_build_object(
  'refresh_hash', repeat('c', 64), 'device_hash', repeat('a', 64), 'access_hash', repeat('d', 64),
  'access_ttl', 900, 'new_refresh_hash', repeat('e', 64), 'refresh_ttl', 3600))->>'state', 'rotated',
  'sessão: refresh gira o par');
select is(public.eva_patient_mobile_session_command('refresh', jsonb_build_object(
  'refresh_hash', repeat('c', 64), 'device_hash', repeat('f', 64)))->>'device_hash', repeat('a', 64),
  'sessão: reuso devolve o aparelho da sessão, mesmo vindo de outro');
select is(public.eva_patient_mobile_session_command('authenticate', jsonb_build_object(
  'access_hash', repeat('d', 64), 'device_hash', repeat('a', 64)))->>'state', 'invalid',
  'sessão: reuso derruba o par novo');
select is((select s.revoked_reason from private.eva_patient_mobile_sessions s
  where s.device_hash = repeat('a', 64)), 'refresh_reuse', 'sessão: reuso revoga a sessão');

select is(public.eva_patient_mobile_session_command('rate', jsonb_build_object(
  'bucket_hash', repeat('9', 64), 'limit', 1, 'window', 600))->>'allowed', 'true', 'teto: primeira passa');
select is(public.eva_patient_mobile_session_command('rate', jsonb_build_object(
  'bucket_hash', repeat('9', 64), 'limit', 1, 'window', 600))->>'allowed', 'false', 'teto: segunda é recusada');

select ok(public.eva_patient_mobile_session_command('create', jsonb_build_object(
  'device_hash', repeat('1', 64), 'state', 'pending_verification', 'jar', 'chave~selado',
  'access_hash', repeat('2', 64), 'access_ttl', 900,
  'refresh_hash', repeat('3', 64), 'refresh_ttl', 3600)) ? 'session_id', 'pendente: cria');
select ok((public.eva_patient_mobile_session_command('revoke', jsonb_build_object(
  'session_id', (select s.id from private.eva_patient_mobile_sessions s where s.device_hash = repeat('1', 64)),
  'reason', 'account_deleted'))->>'revoked')::boolean, 'pendente: revoga');
select is((select s.jar from private.eva_patient_mobile_sessions s where s.device_hash = repeat('1', 64)),
  'revoked', 'pendente: revogar apaga o pote com CPF e PIN');

-- Revogação sem JWT desvincula o aparelho do push (e nunca bloqueia a revogação).
insert into auth.users(id, email) values ('00000000-0000-4000-8000-0000000000a1', 'push-unlink@example.invalid') on conflict (id) do nothing;
insert into private.eva_patient_push_devices(user_id, device_hash, platform, push_token, app_variant)
  values ('00000000-0000-4000-8000-0000000000a1', repeat('4', 64), 'ios', repeat('t', 32), 'mobimedical'),
         ('00000000-0000-4000-8000-0000000000a1', repeat('5', 64), 'ios', repeat('u', 32), 'mobimedical'),
         ('00000000-0000-4000-8000-0000000000a1', repeat('6', 64), 'ios', repeat('v', 32), 'mobimedical');
select public.eva_patient_mobile_session_command('create', jsonb_build_object(
  'device_hash', repeat('4', 64), 'state', 'active', 'user_id', '00000000-0000-4000-8000-0000000000a1',
  'jar', 'x', 'access_hash', repeat('a', 64), 'access_ttl', 900, 'refresh_hash', repeat('b', 64), 'refresh_ttl', 3600));
select public.eva_patient_mobile_session_command('create', jsonb_build_object(
  'device_hash', repeat('5', 64), 'state', 'active', 'user_id', '00000000-0000-4000-8000-0000000000a1',
  'jar', 'x', 'access_hash', repeat('c', 64), 'access_ttl', 900, 'refresh_hash', repeat('d', 64), 'refresh_ttl', 3600));
select public.eva_patient_mobile_session_command('revoke_user', jsonb_build_object(
  'user_id', '00000000-0000-4000-8000-0000000000a1', 'reason', 'pin_changed',
  'except_session_id', (select s.id from private.eva_patient_mobile_sessions s where s.device_hash = repeat('4', 64))));
select ok(exists(select 1 from private.eva_patient_push_devices where device_hash = repeat('4', 64)),
  'revoke_user: aparelho da sessão preservada continua no push');
select ok(not exists(select 1 from private.eva_patient_push_devices where device_hash = repeat('5', 64)),
  'revoke_user: aparelho revogado sai do push');
select ok(exists(select 1 from private.eva_patient_push_devices where device_hash = repeat('6', 64)),
  'revoke_user: aparelho sem sessão revogada não é tocado');
select public.eva_patient_mobile_session_command('refresh', jsonb_build_object(
  'refresh_hash', repeat('b', 64), 'device_hash', repeat('4', 64), 'access_hash', repeat('e', 64),
  'new_refresh_hash', repeat('f', 64), 'access_ttl', 900, 'refresh_ttl', 3600));
select public.eva_patient_mobile_session_command('refresh', jsonb_build_object(
  'refresh_hash', repeat('b', 64), 'device_hash', repeat('4', 64), 'access_hash', repeat('7', 64),
  'new_refresh_hash', repeat('8', 64), 'access_ttl', 900, 'refresh_ttl', 3600));
select ok(not exists(select 1 from private.eva_patient_push_devices where device_hash = repeat('4', 64)),
  'replay de refresh: aparelho sai do push');

select is((select s.jar from private.eva_patient_mobile_sessions s where s.device_hash = repeat('a', 64)),
  'revoked', 'reuso: a sessão fica sem o pote');
select is((select s.jar from private.eva_patient_mobile_sessions s where s.device_hash = repeat('5', 64)),
  'revoked', 'revoke_user: a sessão fica sem o pote');

-- Logout aceita token de acesso vencido do mesmo aparelho; as outras rotas não.
select public.eva_patient_mobile_session_command('create', jsonb_build_object(
  'device_hash', repeat('0a', 32), 'state', 'active', 'jar', 'x', 'access_hash', repeat('0b', 32),
  'access_ttl', 0, 'refresh_hash', repeat('0c', 32), 'refresh_ttl', 3600));
select is(public.eva_patient_mobile_session_command('authenticate', jsonb_build_object(
  'access_hash', repeat('0b', 32), 'device_hash', repeat('0a', 32)))->>'state', 'expired',
  'authenticate: token vencido continua vencido');
select is(public.eva_patient_mobile_session_command('authenticate', jsonb_build_object(
  'access_hash', repeat('0b', 32), 'device_hash', repeat('0a', 32), 'allow_expired', true))->>'state',
  'valid', 'authenticate: allow_expired acha a sessão para o logout');
select is(public.eva_patient_mobile_session_command('authenticate', jsonb_build_object(
  'access_hash', repeat('0b', 32), 'device_hash', repeat('0f', 32), 'allow_expired', true))->>'state',
  'invalid', 'authenticate: allow_expired não vale em outro aparelho');

-- Conta nova no aparelho apaga o push do dono anterior.
insert into auth.users(id, email) values ('00000000-0000-4000-8000-0000000000a2', 'push-claim@example.invalid') on conflict (id) do nothing;
insert into private.eva_patient_push_devices(user_id, device_hash, platform, push_token, app_variant)
  values ('00000000-0000-4000-8000-0000000000a1', repeat('0d', 32), 'ios', repeat('w', 32), 'mobimedical'),
         ('00000000-0000-4000-8000-0000000000a1', repeat('0e', 32), 'ios', repeat('x', 32), 'mobimedical');
select public.eva_patient_mobile_session_command('create', jsonb_build_object(
  'device_hash', repeat('0d', 32), 'state', 'active', 'user_id', '00000000-0000-4000-8000-0000000000a2',
  'jar', 'x', 'access_hash', repeat('1a', 32), 'access_ttl', 900, 'refresh_hash', repeat('1b', 32), 'refresh_ttl', 3600));
select ok(not exists(select 1 from private.eva_patient_push_devices where device_hash = repeat('0d', 32)),
  'create: push de outro dono sai do aparelho');

-- Só sessão ativa, no prazo e do mesmo dono segura o push.
select public.eva_patient_mobile_session_command('create', jsonb_build_object(
  'device_hash', repeat('0e', 32), 'state', 'active', 'user_id', '00000000-0000-4000-8000-0000000000a1',
  'jar', 'x', 'access_hash', repeat('1c', 32), 'access_ttl', 900, 'refresh_hash', repeat('1d', 32), 'refresh_ttl', 0));
select public.eva_patient_mobile_session_command('create', jsonb_build_object(
  'device_hash', repeat('0e', 32), 'state', 'active', 'user_id', '00000000-0000-4000-8000-0000000000a1',
  'jar', 'x', 'access_hash', repeat('1e', 32), 'access_ttl', 900, 'refresh_hash', repeat('1f', 32), 'refresh_ttl', 3600));
select public.eva_patient_mobile_session_command('revoke', jsonb_build_object(
  'session_id', (select s.id from private.eva_patient_mobile_sessions s where s.access_hash = repeat('1e', 32)),
  'reason', 'logout'));
select ok(not exists(select 1 from private.eva_patient_push_devices where device_hash = repeat('0e', 32)),
  'unlink: sessão vencida no mesmo aparelho não segura o push');

-- O PIN gasta o balde só quando erra: 'check' lê, 'record' gasta.
select is(public.eva_patient_mobile_session_command('rate', jsonb_build_object(
  'bucket_hash', repeat('8', 64), 'limit', 1, 'window', 600, 'mode', 'check'))->>'allowed', 'true', 'teto: check passa');
select is(public.eva_patient_mobile_session_command('rate', jsonb_build_object(
  'bucket_hash', repeat('8', 64), 'limit', 1, 'window', 600, 'mode', 'check'))->>'allowed', 'true', 'teto: check não gasta');
select public.eva_patient_mobile_session_command('rate', jsonb_build_object(
  'bucket_hash', repeat('8', 64), 'limit', 1, 'window', 600, 'mode', 'record'));
select is(public.eva_patient_mobile_session_command('rate', jsonb_build_object(
  'bucket_hash', repeat('8', 64), 'limit', 1, 'window', 600, 'mode', 'check'))->>'allowed', 'false', 'teto: record gasta');

-- Cadastro pendente: token inválido é recusado; sem reserva não há o que apagar.
select throws_ok($$select public.eva_patient_mobile_session_command('discard_registration', '{"token_hash":"x"}'::jsonb)$$,
  '22023', null, 'discard: token inválido é recusado');
select is(public.eva_patient_mobile_session_command('discard_registration', jsonb_build_object(
  'token_hash', repeat('2a', 32)))->>'discarded', 'true', 'discard: sem reserva não há nada a apagar');

-- Reserva real: usuário provisório, desafio e vínculo como eva-patient-self-registration-start deixa.
select set_config('request.jwt.claim.role', 'service_role', true);
create function pg_temp.reserva(p_tag text, p_phone text, p_confirmed boolean)
returns void language plpgsql as $f$
declare
  v_user uuid := ('00000000-0000-4000-8000-0000000000' || p_tag)::uuid;
  v_challenge uuid := ('00000000-0000-4000-8000-0000000001' || p_tag)::uuid;
begin
  insert into auth.users(id, phone, phone_confirmed_at, raw_app_meta_data)
    values (v_user, p_phone, case when p_confirmed then now() end,
      jsonb_build_object('eva_patient_native_registration', true));
  insert into private.eva_patient_self_registration_challenges(id, challenge_sha256, full_name, phone,
    phone_key_hash, request_ip_hash, consent_version, status, expires_at)
    values (v_challenge, repeat(p_tag, 32), 'Paciente Sintético', p_phone, repeat('3' || left(p_tag, 1), 32),
      repeat('a', 64), 'portal-patient-registration-v1', 'NATIVE_PENDING', now() + interval '10 minutes');
  insert into private.eva_patient_registration_native(challenge_id, token_hash, browser_hash, user_id, status)
    values (v_challenge, repeat('4' || left(p_tag, 1), 32), repeat('a', 64), v_user, 'PENDING');
end;
$f$;

select pg_temp.reserva('b1', '5541999930001', false);
select is(public.eva_patient_mobile_session_command('discard_registration', jsonb_build_object(
  'token_hash', repeat('4b', 32))), '{"discarded": true}'::jsonb, 'discard: apaga o cadastro provisório');
select ok(not exists(select 1 from auth.users where id = '00000000-0000-4000-8000-0000000000b1'),
  'discard: usuário provisório some');
select ok((select c.full_name is null and c.phone is null and c.status = 'EXPIRED'
  from private.eva_patient_self_registration_challenges c where c.id = '00000000-0000-4000-8000-0000000001b1'),
  'discard: reserva fica sem nome e celular');
select ok((select n.user_id is null and n.status = 'EXPIRED' from private.eva_patient_registration_native n
  where n.challenge_id = '00000000-0000-4000-8000-0000000001b1'), 'discard: vínculo solto');

select pg_temp.reserva('c1', '5541999930002', true);
select is(public.eva_patient_mobile_session_command('discard_registration', jsonb_build_object(
  'token_hash', repeat('4c', 32))), '{"discarded": false}'::jsonb, 'discard: celular confirmado não é provisório');
select ok(exists(select 1 from auth.users where id = '00000000-0000-4000-8000-0000000000c1'),
  'discard: conta real fica');

-- Um consentimento amarrado ao usuário segura a chave estrangeira: erro de banco, nada muda.
select pg_temp.reserva('d1', '5541999930003', false);
insert into private.eva_patient_self_registration_consents(challenge_id, user_id, consent_version, request_ip_hash)
  values ('00000000-0000-4000-8000-0000000001d1', '00000000-0000-4000-8000-0000000000d1',
    'portal-patient-registration-v1', repeat('a', 64));
select is(public.eva_patient_mobile_session_command('discard_registration', jsonb_build_object(
  'token_hash', repeat('4d', 32))), '{"failed": true, "discarded": false}'::jsonb, 'discard: erro de banco devolve failed');
select ok((select c.full_name is not null and c.status = 'NATIVE_PENDING'
  from private.eva_patient_self_registration_challenges c where c.id = '00000000-0000-4000-8000-0000000001d1'),
  'discard: erro desfaz a limpeza');

-- phone_required não traz o id da conta: o push do aparelho sai sem comparar dono.
insert into private.eva_patient_push_devices(user_id, device_hash, platform, push_token, app_variant)
  values ('00000000-0000-4000-8000-0000000000a1', repeat('2b', 32), 'ios', repeat('y', 32), 'mobimedical');
select is(public.eva_patient_mobile_session_command('release_push', jsonb_build_object(
  'device_hash', repeat('2b', 32)))->>'released', 'true', 'release_push: responde');
select ok(not exists(select 1 from private.eva_patient_push_devices where device_hash = repeat('2b', 32)),
  'release_push: aparelho sai do push');
select ok(exists(select 1 from pg_indexes where schemaname = 'private'
  and indexname = 'eva_patient_mobile_rate_events_created_idx'), 'teto: limpeza por data tem índice');

-- A conta apagada leva as sessões junto.
delete from auth.users where id = '00000000-0000-4000-8000-0000000000a2';
select ok(not exists(select 1 from private.eva_patient_mobile_sessions s where s.device_hash = repeat('0d', 32)),
  'FK: apagar o usuário apaga a sessão');

select * from extensions.finish();
rollback;
