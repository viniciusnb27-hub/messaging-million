-- Autocadastro MobiPedidos, 3ª leva (20261116000000): o OTP do WhatsApp é a prova, a senha nasce
-- no fluxo, o login é o número (e-mail sintético) e o esqueci a senha é por código no WhatsApp.
-- O e-mail digitado é só contato não confirmado. Dados sintéticos; tudo é desfeito no fim.
-- Nunca rodar em projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
select plan(62);

create or replace function pg_temp.as_service() returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  execute 'set local role service_role';
end;
$$;

create or replace function pg_temp.as_user(p_user uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
end;
$$;

create or replace function pg_temp.logout() returns void
language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end;
$$;

create or replace function pg_temp.input(p_cnpj text, p_email text, p_phone text default '5511988880001', p_extra jsonb default '{}'::jsonb)
returns jsonb language sql as $$
  select jsonb_build_object('channel', 'SITE', 'cnpj', p_cnpj, 'storeName', 'Loja OTP',
    'email', p_email, 'phone', p_phone, 'consent', jsonb_build_object('type', 'PRIVACY_NOTICE', 'captcha', 'OFF')) || p_extra;
$$;

create or replace function pg_temp.got(p_key text) returns jsonb
language sql as $$ select current_setting('c7.' || p_key)::jsonb; $$;

create or replace function pg_temp.sid(p_key text) returns uuid
language sql as $$ select (current_setting('c7.' || p_key)::jsonb ->> 'signupId')::uuid; $$;

create or replace function pg_temp.h(p_char text) returns text
language sql as $$ select repeat(p_char, 64); $$;

-- Dono do chip separado, uma conta de verdade (o e-mail que alguém vai digitar como contato) e um
-- perfil sem conta.
insert into auth.users (id, email, email_confirmed_at) values
  ('c7100000-0000-4000-8000-000000000001', 'c7-chip@example.invalid', now()),
  ('c7100000-0000-4000-8000-000000000002', 'c7-existe@example.invalid', now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active)
values ('c7100000-0000-4000-8000-000000000003', 'Só perfil', 'c7-perfil@example.invalid', true)
on conflict (id) do nothing;
insert into public.devices (id, user_id, name, instance_name, status, provider, phone_number) values
  ('c7100000-0000-4000-8000-0000000000d1', 'c7100000-0000-4000-8000-000000000001',
    'Chip cadastro', 'mp-signup', 'connected', 'uazapi', '5541999990077'),
  ('c7100000-0000-4000-8000-0000000000d2', 'c7100000-0000-4000-8000-000000000001',
    'Chip caído', 'mp-signup-off', 'disconnected', 'uazapi', '5541999990078');

-- Rota de OTP padrão da EVA desligada nesta transação: o chip vem só do parâmetro.
create or replace function private.eva_patient_self_registration_active_route()
returns table(empresa_id uuid, agent_id uuid, device_id uuid, provider text, api_url text, instance_name text)
language sql stable set search_path = '' as $$
  select null::uuid, null::uuid, null::uuid, null::text, null::text, null::text where false;
$$;

-- 1-12: só service_role chama as funções novas; o caminho antigo do código perde o GRANT.
select ok(not has_function_privilege('anon', 'public.eva_mobipedidos_signup_otp_issue(uuid,text,uuid,integer)', 'execute'), 'anon não emite código');
select ok(not has_function_privilege('anon', 'public.eva_mobipedidos_signup_otp_verify(uuid,text,text)', 'execute'), 'anon não confere código');
select ok(not has_function_privilege('anon', 'public.eva_mobipedidos_signup_password_claim(uuid,text)', 'execute'), 'anon não cria senha');
select ok(not has_function_privilege('anon', 'public.eva_mobipedidos_signup_provision_phone(uuid,uuid)', 'execute'), 'anon não cria loja');
select ok(not has_function_privilege('authenticated', 'public.eva_mobipedidos_signup_password_claim(uuid,text)', 'execute'), 'authenticated não cria senha');
select ok(not has_function_privilege('authenticated', 'public.eva_mobipedidos_signup_stale_login(text)', 'execute'), 'authenticated não procura conta');
select ok(not has_function_privilege('anon', 'public.eva_mobipedidos_signup_recovery_issue(uuid,text,text,uuid,integer)', 'execute'), 'anon não pede troca de senha');
select ok(not has_function_privilege('authenticated', 'public.eva_mobipedidos_signup_recovery_claim(uuid,text)', 'execute'), 'authenticated não troca senha');
select ok(not has_function_privilege('service_role', 'private.eva_mobipedidos_signup_login_email(text)', 'execute'), 'e-mail de login só dentro do banco');
select ok(has_function_privilege('service_role', 'public.eva_mobipedidos_signup_provision_phone(uuid,uuid)', 'execute'), 'service_role cria loja');
select ok(not has_function_privilege('service_role', 'public.eva_mobipedidos_signup_phone_code_issue(uuid,text)', 'execute'), 'caminho antigo: service_role não emite código');
select ok(not has_function_privilege('service_role', 'public.eva_mobipedidos_signup_phone_code_verify(uuid,text)', 'execute'), 'caminho antigo: service_role não confere código');

update private.eva_feature_flag_defaults set enabled = true
where flag_key in ('eva.mobipedidos_self_signup', 'eva.mobipedidos_self_signup_phone_code');

-- 13-14: e-mail de quem já tem conta ou perfil entra como contato, sem recusa (a resposta não
-- revela quem tem conta). Cadastro sem CAPTCHA: o banco não conhece CAPTCHA; o OTP basta.
select pg_temp.as_service();
select set_config('c7.site', public.eva_mobipedidos_signup_reserve(pg_temp.input('11222333000181', 'C7-Existe@Example.invalid'))::text, true);
select is(pg_temp.got('site') ->> 'status', 'RESERVED', 'e-mail com conta, sem CAPTCHA: RESERVED (não revela a conta)');
select is(public.eva_mobipedidos_signup_reserve(pg_temp.input('66112233000194', 'c7-perfil@example.invalid', '5511988880011')) ->> 'status',
  'RESERVED', 'e-mail com perfil: RESERVED');

-- 15-18: chip configurável: o informado e conectado; caído ou inexistente não cai em outro.
select is(public.eva_mobipedidos_signup_otp_issue(pg_temp.sid('site'), pg_temp.h('a'), null) ->> 'status',
  'NO_ROUTE', 'sem chip informado e sem rota da EVA: NO_ROUTE');
select is(public.eva_mobipedidos_signup_otp_issue(pg_temp.sid('site'), pg_temp.h('a'), 'c7100000-0000-4000-8000-0000000000d2') ->> 'status',
  'NO_ROUTE', 'chip informado desconectado: NO_ROUTE');
select set_config('c7.issue', public.eva_mobipedidos_signup_otp_issue(pg_temp.sid('site'), pg_temp.h('a'),
  'c7100000-0000-4000-8000-0000000000d1')::text, true);
select is(pg_temp.got('issue') - 'apiUrl',
  jsonb_build_object('status', 'READY', 'deviceId', 'c7100000-0000-4000-8000-0000000000d1', 'instanceName', 'mp-signup',
    'phone', '5511988880001', 'generation', 1), 'chip informado e conectado: READY por ele');
select is(public.eva_mobipedidos_signup_otp_issue(pg_temp.sid('site'), pg_temp.h('b'), 'c7100000-0000-4000-8000-0000000000d1') ->> 'status',
  'RATE_LIMITED', 'outro código antes de 60 s: RATE_LIMITED');

-- 19-22: sem o código certo não há senha; código errado conta tentativa.
select is(public.eva_mobipedidos_signup_password_claim(pg_temp.sid('site'), pg_temp.h('5')) ->> 'status',
  'INVALID', 'senha antes do código: INVALID');
select is(public.eva_mobipedidos_signup_otp_verify(pg_temp.sid('site'), pg_temp.h('c'), pg_temp.h('5')),
  jsonb_build_object('status', 'INVALID', 'remaining', 4), 'código errado: INVALID com 4 tentativas');
select throws_ok(format($$ select public.eva_mobipedidos_signup_otp_verify(%L, %L, %L) $$,
    pg_temp.sid('site'), pg_temp.h('a'), pg_temp.h('a')),
  '22023', 'mobipedidos_signup_invalid_input', 'token igual ao código é recusado');
select is(public.eva_mobipedidos_signup_otp_verify(pg_temp.sid('site'), pg_temp.h('a'), pg_temp.h('5')) ->> 'status',
  'VERIFIED', 'código certo: VERIFIED');

-- 23-26: o token vale uma vez; devolve o login do número.
select is(public.eva_mobipedidos_signup_password_claim(pg_temp.sid('site'), pg_temp.h('6')) ->> 'status',
  'INVALID', 'token errado: INVALID');
select set_config('c7.claim', public.eva_mobipedidos_signup_password_claim(pg_temp.sid('site'), pg_temp.h('5'))::text, true);
select is(pg_temp.got('claim'),
  jsonb_build_object('status', 'READY', 'loginEmail', 'wa5511988880001@login.pedidos.yattatecnologia.com', 'name', 'Loja OTP'),
  'token certo: READY com o e-mail de login do número');
select is(public.eva_mobipedidos_signup_password_claim(pg_temp.sid('site'), pg_temp.h('5')) ->> 'status',
  'INVALID', 'token já usado: INVALID');
select is(public.eva_mobipedidos_signup_otp_issue(pg_temp.sid('site'), pg_temp.h('d'), 'c7100000-0000-4000-8000-0000000000d1') ->> 'status',
  'INVALID', 'senha criada: não sai outro código');
select pg_temp.logout();

-- 27-30: a loja só nasce para a conta de login do número, com a marca do cadastro. A conta que
-- já existia com o e-mail de contato nunca vira dona.
insert into auth.users (id, email, raw_app_meta_data, email_confirmed_at) values
  ('c7100000-0000-4000-8000-000000000011', 'wa5511988880001@login.pedidos.yattatecnologia.com',
    jsonb_build_object('eva_mobipedidos_signup', pg_temp.sid('site')), now())
on conflict (id) do nothing;
select pg_temp.as_service();
select throws_ok(format($$ select public.eva_mobipedidos_signup_provision_phone(%L, %L) $$,
    pg_temp.sid('site'), 'c7100000-0000-4000-8000-000000000002'),
  '22023', 'mobipedidos_signup_invalid_input', 'a conta que já tem o e-mail de contato não vira dona');
select throws_ok(format($$ select public.eva_mobipedidos_signup_provision(%L, %L) $$,
    pg_temp.sid('site'), 'c7100000-0000-4000-8000-000000000011'),
  '22023', 'mobipedidos_signup_invalid_input', 'o caminho do convite por e-mail não serve à conta do número');
select is(public.eva_mobipedidos_signup_provision_phone(pg_temp.sid('site'), 'c7100000-0000-4000-8000-000000000011') ->> 'status',
  'PROVISIONED', 'conta do número com a marca: a loja nasce');
select is(public.eva_mobipedidos_signup_provision_phone(pg_temp.sid('site'), 'c7100000-0000-4000-8000-000000000011') ->> 'status',
  'PROVISIONED', 'repetir é seguro');
select pg_temp.logout();

-- 31-34: o e-mail de contato não confirmado não vira login nem perfil (o convite da franquia acha
-- conta por auth.users.email ou profiles.email; nenhum dos dois ganha o contato), e a conta que já
-- tinha esse e-mail fica intocada.
select is((select email from public.profiles where id = 'c7100000-0000-4000-8000-000000000011'),
  'wa5511988880001@login.pedidos.yattatecnologia.com', 'perfil com o e-mail de login, não o contato');
select is((select count(*)::integer from public.profiles where lower(email) = 'c7-existe@example.invalid'),
  0, 'nenhum perfil com o e-mail de contato');
select ok(not (coalesce((select raw_app_meta_data from auth.users where id = 'c7100000-0000-4000-8000-000000000002'), '{}'::jsonb)
    ? 'eva_mobipedidos_signup'), 'a conta que já existia não ganhou marca de cadastro');
select is((select status from private.eva_mobipedidos_signups where id = pg_temp.sid('site')),
  'PROVISIONED', 'cadastro com loja');

-- 35-38: 5 erros travam; teto de 6 códigos por número no dia, somando cadastros.
select pg_temp.as_service();
select set_config('c7.lock', public.eva_mobipedidos_signup_reserve(pg_temp.input('11444777000161', 'c7-2@example.invalid', '5511988880002'))::text, true);
select public.eva_mobipedidos_signup_otp_issue(pg_temp.sid('lock'), pg_temp.h('a'), 'c7100000-0000-4000-8000-0000000000d1');
select public.eva_mobipedidos_signup_otp_verify(pg_temp.sid('lock'), pg_temp.h('e'), pg_temp.h('5')) from generate_series(1, 4);
select is(public.eva_mobipedidos_signup_otp_verify(pg_temp.sid('lock'), pg_temp.h('e'), pg_temp.h('5')) ->> 'status',
  'LOCKED', '5ª tentativa errada: LOCKED');
select is(public.eva_mobipedidos_signup_otp_verify(pg_temp.sid('lock'), pg_temp.h('a'), pg_temp.h('5')) ->> 'status',
  'INVALID', 'travado: nem o código certo vale');
select pg_temp.logout();
-- O cadastro travado gastou 3 códigos; mais 2 num cadastro novo do mesmo número somam 5.
update private.eva_mobipedidos_signups set phone_code_sends = 3, phone_code_sent_at = now() - interval '2 minutes'
where id = pg_temp.sid('lock');
select pg_temp.as_service();
select set_config('c7.day', public.eva_mobipedidos_signup_reserve(pg_temp.input('12345678000195', 'c7-3@example.invalid', '5511988880002'))::text, true);
select set_config('c7.day2', public.eva_mobipedidos_signup_reserve(pg_temp.input('55667788000186', 'c7-7@example.invalid', '5511988880002'))::text, true);
select public.eva_mobipedidos_signup_otp_issue(pg_temp.sid('day'), pg_temp.h('a'), 'c7100000-0000-4000-8000-0000000000d1');
select pg_temp.logout();
update private.eva_mobipedidos_signups set phone_code_sent_at = now() - interval '2 minutes' where id = pg_temp.sid('day');
select pg_temp.as_service();
select public.eva_mobipedidos_signup_otp_issue(pg_temp.sid('day'), pg_temp.h('b'), 'c7100000-0000-4000-8000-0000000000d1');
select is(public.eva_mobipedidos_signup_otp_issue(pg_temp.sid('day2'), pg_temp.h('a'), 'c7100000-0000-4000-8000-0000000000d1') ->> 'status',
  'READY', '6º código do dia para o número: READY');
select pg_temp.logout();
update private.eva_mobipedidos_signups set phone_code_sent_at = now() - interval '2 minutes' where id = pg_temp.sid('day2');
select pg_temp.as_service();
select is(public.eva_mobipedidos_signup_otp_issue(pg_temp.sid('day2'), pg_temp.h('b'), 'c7100000-0000-4000-8000-0000000000d1') ->> 'status',
  'RATE_LIMITED', '7º código do dia para o número, em outro cadastro: RATE_LIMITED');

-- 39-40: teto global de códigos por hora no chip. Já saíram 7 (site 1, travado 3, day 2, day2 1);
-- sem contar o cadastro travado seriam 4: com teto 5, só recusa porque LOCKED/FAILED também conta.
select set_config('c7.cap', public.eva_mobipedidos_signup_reserve(pg_temp.input('77112233000100', 'c7-8@example.invalid', '5511988880010'))::text, true);
select is(public.eva_mobipedidos_signup_otp_issue(pg_temp.sid('cap'), pg_temp.h('a'), 'c7100000-0000-4000-8000-0000000000d1', 5) ->> 'status',
  'RATE_LIMITED', 'teto global por hora conta o cadastro travado: RATE_LIMITED');
select is(public.eva_mobipedidos_signup_otp_issue(pg_temp.sid('cap'), pg_temp.h('a'), 'c7100000-0000-4000-8000-0000000000d1', 60) ->> 'status',
  'READY', 'abaixo do teto global: READY');
select pg_temp.logout();

-- 41-43: voltou depois do código e antes da senha: outro código zera a validação e o token.
select pg_temp.as_service();
select set_config('c7.back', public.eva_mobipedidos_signup_reserve(pg_temp.input('33445566000186', 'c7-4@example.invalid', '5511988880004'))::text, true);
select public.eva_mobipedidos_signup_otp_issue(pg_temp.sid('back'), pg_temp.h('a'), 'c7100000-0000-4000-8000-0000000000d1');
select public.eva_mobipedidos_signup_otp_verify(pg_temp.sid('back'), pg_temp.h('a'), pg_temp.h('7'));
select is(public.eva_mobipedidos_signup_reserve(pg_temp.input('33445566000186', 'c7-4@example.invalid', '5511988880004')),
  jsonb_build_object('status', 'PENDING', 'signupId', pg_temp.sid('back'), 'phoneVerified', true), 'mesma pessoa: PENDING');
select pg_temp.logout();
update private.eva_mobipedidos_signups set phone_code_sent_at = now() - interval '2 minutes' where id = pg_temp.sid('back');
select pg_temp.as_service();
select is(public.eva_mobipedidos_signup_otp_issue(pg_temp.sid('back'), pg_temp.h('b'), 'c7100000-0000-4000-8000-0000000000d1') ->> 'status',
  'READY', 'outro código para quem voltou');
select is(public.eva_mobipedidos_signup_password_claim(pg_temp.sid('back'), pg_temp.h('7')) ->> 'status',
  'INVALID', 'o token antigo caiu com o código novo');
select pg_temp.logout();

-- 44-45: cadastro do site sem conta em 60 minutos libera o CNPJ; o token vencido não vale.
update private.eva_mobipedidos_signups set password_setup_hash = pg_temp.h('8'),
  password_setup_expires_at = now() + interval '5 minutes', phone_verified_at = now(),
  created_at = now() - interval '61 minutes'
where id = pg_temp.sid('back');
select pg_temp.as_service();
select is(public.eva_mobipedidos_signup_password_claim(pg_temp.sid('back'), pg_temp.h('8')) ->> 'status',
  'INVALID', 'mais de 60 min: nem o token vale');
select is(public.eva_mobipedidos_signup_reserve(pg_temp.input('33445566000186', 'c7-5@example.invalid', '5511988880005')) ->> 'status',
  'RESERVED', '60 min sem conta: o CNPJ fica livre');
select pg_temp.logout();

-- 46: teto global de cadastros por hora continua.
select pg_temp.as_service();
select is(public.eva_mobipedidos_signup_reserve(pg_temp.input('44556677000186', 'c7-6@example.invalid', '5511988880006',
    '{"hourlyLimit": "1"}'::jsonb)) ->> 'status', 'RATE_LIMITED', 'teto global de cadastros por hora: RATE_LIMITED');
select pg_temp.logout();

-- 47-48: conta de login de cadastro que morreu sai; a conta com loja nunca.
select pg_temp.as_service();
select public.eva_mobipedidos_signup_fail(pg_temp.sid('day'), 'provision_failed');
select pg_temp.logout();
insert into auth.users (id, email, raw_app_meta_data, email_confirmed_at) values
  ('c7100000-0000-4000-8000-000000000012', 'wa5511988880002@login.pedidos.yattatecnologia.com',
    jsonb_build_object('eva_mobipedidos_signup', pg_temp.sid('day')), now())
on conflict (id) do nothing;
select pg_temp.as_service();
select is(public.eva_mobipedidos_signup_stale_login('wa5511988880002@login.pedidos.yattatecnologia.com'),
  'c7100000-0000-4000-8000-000000000012'::uuid, 'conta de login de cadastro morto');
select is(public.eva_mobipedidos_signup_stale_login('wa5511988880001@login.pedidos.yattatecnologia.com'),
  null::uuid, 'conta com loja nunca sai');

-- 49-56: esqueci a senha da conta do número.
select set_config('c7.rec', public.eva_mobipedidos_signup_recovery_issue('c7100000-0000-4000-8000-0000000000a1',
  '5511988880001', pg_temp.h('a'), 'c7100000-0000-4000-8000-0000000000d1')::text, true);
select is(pg_temp.got('rec') - 'apiUrl' - 'instanceName',
  jsonb_build_object('status', 'READY', 'deviceId', 'c7100000-0000-4000-8000-0000000000d1', 'phone', '5511988880001',
    'generation', 1), 'número com conta: READY pelo chip');
select is(public.eva_mobipedidos_signup_recovery_issue('c7100000-0000-4000-8000-0000000000a1',
    '5511988880001', pg_temp.h('b'), 'c7100000-0000-4000-8000-0000000000d1') ->> 'status',
  'RATE_LIMITED', 'outro código antes de 60 s: RATE_LIMITED');
select is(public.eva_mobipedidos_signup_recovery_issue('c7100000-0000-4000-8000-0000000000a1',
    '5511988880004', pg_temp.h('b'), 'c7100000-0000-4000-8000-0000000000d1') ->> 'status',
  'INVALID', 'o pedido não troca de número');
select is(public.eva_mobipedidos_signup_recovery_verify('c7100000-0000-4000-8000-0000000000a1', pg_temp.h('c'), pg_temp.h('5')),
  jsonb_build_object('status', 'INVALID', 'remaining', 4), 'código errado: INVALID com 4 tentativas');
select is(public.eva_mobipedidos_signup_recovery_claim('c7100000-0000-4000-8000-0000000000a1', pg_temp.h('5')) ->> 'status',
  'INVALID', 'senha nova antes do código: INVALID');
select is(public.eva_mobipedidos_signup_recovery_verify('c7100000-0000-4000-8000-0000000000a1', pg_temp.h('a'), pg_temp.h('5')) ->> 'status',
  'VERIFIED', 'código certo: VERIFIED');
select is(public.eva_mobipedidos_signup_recovery_claim('c7100000-0000-4000-8000-0000000000a1', pg_temp.h('5')),
  jsonb_build_object('status', 'READY', 'userId', 'c7100000-0000-4000-8000-000000000011',
    'loginEmail', 'wa5511988880001@login.pedidos.yattatecnologia.com'), 'token certo: a conta do número');
select is(public.eva_mobipedidos_signup_recovery_claim('c7100000-0000-4000-8000-0000000000a1', pg_temp.h('5')) ->> 'status',
  'INVALID', 'token da troca vale uma vez');

-- 57-60: número sem conta (ou só com conta de cadastro morto): a mesma resposta, nada sai, o código
-- nunca confere.
select is(public.eva_mobipedidos_signup_recovery_issue('c7100000-0000-4000-8000-0000000000a2',
    '5511988880099', pg_temp.h('a'), 'c7100000-0000-4000-8000-0000000000d1') ->> 'status',
  'SILENT', 'número sem conta: SILENT (a Edge responde igual)');
select is(public.eva_mobipedidos_signup_recovery_verify('c7100000-0000-4000-8000-0000000000a2', pg_temp.h('a'), pg_temp.h('5')) ->> 'status',
  'INVALID', 'número sem conta: nem o hash certo confere');
select is(public.eva_mobipedidos_signup_recovery_issue('c7100000-0000-4000-8000-0000000000a3',
    '5511988880002', pg_temp.h('a'), 'c7100000-0000-4000-8000-0000000000d1') ->> 'status',
  'RATE_LIMITED', 'o teto diário do número vale para a troca de senha também');
select is(public.eva_mobipedidos_signup_recovery_issue('c7100000-0000-4000-8000-0000000000a4',
    '5511988880011', pg_temp.h('a'), 'c7100000-0000-4000-8000-0000000000d1') ->> 'status',
  'SILENT', 'cadastro sem loja não tem troca de senha');
select pg_temp.logout();

-- 61-62: usuário logado não chega nas funções.
select pg_temp.as_user('c7100000-0000-4000-8000-000000000011');
select throws_ok($$ select public.eva_mobipedidos_signup_password_claim('c7100000-0000-4000-8000-000000000099', repeat('a', 64)) $$,
  '42501', null, 'authenticated não cria senha');
select throws_ok($$ select public.eva_mobipedidos_signup_recovery_claim('c7100000-0000-4000-8000-000000000099', repeat('a', 64)) $$,
  '42501', null, 'authenticated não troca senha');
select pg_temp.logout();

select * from finish();
rollback;
