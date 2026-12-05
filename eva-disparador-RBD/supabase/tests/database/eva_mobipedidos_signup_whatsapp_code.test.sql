-- Autocadastro MobiPedidos, 2ª leva (20261115100000): código de WhatsApp e loja só com o número
-- validado. Desde 20261116000000 o código sai e é conferido pelo caminho novo (_otp_issue e
-- _otp_verify); o antigo perdeu o GRANT. Dados sintéticos; tudo é desfeito no fim. Nunca rodar em
-- projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
select plan(36);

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

create or replace function pg_temp.input(p_channel text, p_cnpj text, p_email text, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql as $$
  select jsonb_build_object('channel', p_channel, 'cnpj', p_cnpj, 'storeName', 'Loja Código',
    'email', p_email, 'phone', '5511988887777', 'consent', jsonb_build_object('type', 'PRIVACY_NOTICE')) || p_extra;
$$;

create or replace function pg_temp.got(p_key text) returns jsonb
language sql as $$ select current_setting('b6.' || p_key)::jsonb; $$;

create or replace function pg_temp.h(p_char text) returns text
language sql as $$ select repeat(p_char, 64); $$;

-- Caminho novo do código (20261116000000), com um token de senha fixo.
create or replace function pg_temp.verify(p_signup uuid, p_hash text) returns jsonb
language sql as $$ select public.eva_mobipedidos_signup_otp_verify(p_signup, p_hash, repeat('9', 64)); $$;

insert into public.crm_empresas (id, name, slug)
values ('b6100000-0000-4000-8000-000000000001', 'B6 Empresa', 'b6-empresa');

-- Rota de chip de OTP de teste, só nesta transação (o rollback devolve a original).
create or replace function private.eva_patient_self_registration_active_route()
returns table(empresa_id uuid, agent_id uuid, device_id uuid, provider text, api_url text, instance_name text)
language sql stable set search_path = '' as $$
  select 'b6100000-0000-4000-8000-000000000001'::uuid, null::uuid,
    'b6100000-0000-4000-8000-0000000000d1'::uuid, 'uazapi', 'https://uazapi.example.invalid', 'otp-teste'
  where current_setting('b6.route', true) = 'on';
$$;

-- 1-6: só service_role chama as funções novas.
select ok(not has_function_privilege('anon', 'public.eva_mobipedidos_signup_phone_code_issue(uuid,text)', 'execute'), 'anon não emite código');
select ok(not has_function_privilege('anon', 'public.eva_mobipedidos_signup_phone_code_verify(uuid,text)', 'execute'), 'anon não confere código');
select ok(not has_function_privilege('authenticated', 'public.eva_mobipedidos_signup_phone_code_issue(uuid,text)', 'execute'), 'authenticated não emite código');
select ok(not has_function_privilege('authenticated', 'public.eva_mobipedidos_signup_phone_code_verify(uuid,text)', 'execute'), 'authenticated não confere código');
select ok(not has_function_privilege('service_role', 'public.eva_mobipedidos_signup_phone_code_verify(uuid,text)', 'execute'), 'caminho antigo: nem service_role confere código');
select ok(not has_function_privilege('anon', 'public.eva_franquia_supervisor_convite_preparar(uuid,uuid,text,uuid)', 'execute'), 'anon não prepara convite');

-- 7-8: só a flag global ligada não abre o site (o número é obrigatório e precisa do código).
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.mobipedidos_self_signup';
select pg_temp.as_service();
select is(public.eva_mobipedidos_signup_reserve(pg_temp.input('SITE', '11222333000181', 'b6-1@example.invalid')) ->> 'status',
  'DISABLED', 'site sem a flag do código: DISABLED');
select is(public.eva_mobipedidos_signup_otp_issue('b6100000-0000-4000-8000-000000000099', pg_temp.h('a')) ->> 'status',
  'DISABLED', 'emitir código sem a flag: DISABLED');
select pg_temp.logout();
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.mobipedidos_self_signup_phone_code';

-- 9-11: número obrigatório; o site nasce sem número validado.
select pg_temp.as_service();
select throws_ok($$ select public.eva_mobipedidos_signup_reserve(pg_temp.input('SITE', '11222333000181', 'b6-1@example.invalid') - 'phone') $$,
  '22023', 'mobipedidos_signup_invalid_input', 'sem WhatsApp: recusa');
select set_config('b6.site', public.eva_mobipedidos_signup_reserve(pg_temp.input('SITE', '11222333000181', 'b6-1@example.invalid'))::text, true);
select is(pg_temp.got('site') ->> 'phoneVerified', 'false', 'site: número ainda não validado');
select is(public.eva_mobipedidos_signup_reserve(pg_temp.input('SITE', '11222333000181', 'b6-1@example.invalid',
    '{"phone": "5511977776666"}'::jsonb)) ->> 'status', 'DUPLICATE', 'mesmo CNPJ e e-mail com outro número: DUPLICATE');

-- 12-15: emissão: sem chip não manda; com chip devolve o chip e o número; 60 s entre envios.
select is(public.eva_mobipedidos_signup_otp_issue((pg_temp.got('site') ->> 'signupId')::uuid, pg_temp.h('a')) ->> 'status',
  'NO_ROUTE', 'sem chip de OTP: NO_ROUTE');
select set_config('b6.route', 'on', true);
select set_config('b6.issue', public.eva_mobipedidos_signup_otp_issue((pg_temp.got('site') ->> 'signupId')::uuid, pg_temp.h('a'))::text, true);
select is(pg_temp.got('issue') - 'deviceId' - 'apiUrl' - 'instanceName',
  jsonb_build_object('status', 'READY', 'phone', '5511988887777', 'generation', 1), 'com chip: READY para o número do cadastro');
select is(public.eva_mobipedidos_signup_otp_issue((pg_temp.got('site') ->> 'signupId')::uuid, pg_temp.h('b')) ->> 'status',
  'RATE_LIMITED', 'outro código antes de 60 s: RATE_LIMITED');
select throws_ok(format($$ select public.eva_mobipedidos_signup_otp_issue(%L, 'codigo-puro') $$, pg_temp.got('site') ->> 'signupId'),
  '22023', 'mobipedidos_signup_invalid_input', 'código puro (sem HMAC) é recusado');
select pg_temp.logout();

-- 16: o banco guarda só o HMAC.
select is((select phone_code_hash from private.eva_mobipedidos_signups where id = (pg_temp.got('site') ->> 'signupId')::uuid),
  pg_temp.h('a'), 'só o HMAC fica gravado');

-- 17-18: código errado e loja antes do número validado.
insert into auth.users (id, email, raw_app_meta_data, email_confirmed_at) values
  ('b6100000-0000-4000-8000-000000000010', 'b6-1@example.invalid',
    jsonb_build_object('eva_mobipedidos_signup', pg_temp.got('site') ->> 'signupId'), now())
on conflict (id) do nothing;
select pg_temp.as_service();
select is(pg_temp.verify((pg_temp.got('site') ->> 'signupId')::uuid, pg_temp.h('c')),
  jsonb_build_object('status', 'INVALID', 'remaining', 4), 'código errado: INVALID com 4 tentativas');
select throws_ok(format($$ select public.eva_mobipedidos_signup_provision(%L, %L) $$,
    pg_temp.got('site') ->> 'signupId', 'b6100000-0000-4000-8000-000000000010'),
  '22023', 'mobipedidos_signup_invalid_input', 'sem número validado a loja não nasce');

-- 19-21: código certo valida o número, e aí a loja nasce.
select is(pg_temp.verify((pg_temp.got('site') ->> 'signupId')::uuid, pg_temp.h('a')) ->> 'status',
  'VERIFIED', 'código certo: VERIFIED');
select is(pg_temp.verify((pg_temp.got('site') ->> 'signupId')::uuid, pg_temp.h('a')) ->> 'status',
  'INVALID', 'código já usado não confere de novo');
select is(public.eva_mobipedidos_signup_provision((pg_temp.got('site') ->> 'signupId')::uuid,
    'b6100000-0000-4000-8000-000000000010') ->> 'status', 'PROVISIONED', 'número validado e e-mail confirmado: loja');
select pg_temp.logout();

-- 22-24: 5 erros travam o cadastro e liberam o CNPJ.
select pg_temp.as_service();
select set_config('b6.lock', public.eva_mobipedidos_signup_reserve(pg_temp.input('SITE', '11444777000161', 'b6-2@example.invalid'))::text, true);
select pg_temp.logout();
select pg_temp.as_service();
select public.eva_mobipedidos_signup_otp_issue((pg_temp.got('lock') ->> 'signupId')::uuid, pg_temp.h('a'));
select pg_temp.verify((pg_temp.got('lock') ->> 'signupId')::uuid, pg_temp.h('e'))
from generate_series(1, 4);
select is(pg_temp.verify((pg_temp.got('lock') ->> 'signupId')::uuid, pg_temp.h('e')) ->> 'status',
  'LOCKED', '5ª tentativa errada: LOCKED');
select is(pg_temp.verify((pg_temp.got('lock') ->> 'signupId')::uuid, pg_temp.h('a')) ->> 'status',
  'INVALID', 'depois de travado, nem o código certo vale');
select is(public.eva_mobipedidos_signup_reserve(pg_temp.input('SITE', '11444777000161', 'b6-3@example.invalid')) ->> 'status',
  'RESERVED', 'cadastro travado libera o CNPJ');
select pg_temp.logout();

-- 25-26: código vencido e limite de 3 envios.
select pg_temp.as_service();
select set_config('b6.old', public.eva_mobipedidos_signup_reserve(pg_temp.input('SITE', '12345678000195', 'b6-4@example.invalid'))::text, true);
select public.eva_mobipedidos_signup_otp_issue((pg_temp.got('old') ->> 'signupId')::uuid, pg_temp.h('a'));
select pg_temp.logout();
update private.eva_mobipedidos_signups set phone_code_expires_at = now() - interval '1 minute'
where id = (pg_temp.got('old') ->> 'signupId')::uuid;
select pg_temp.as_service();
select is(pg_temp.verify((pg_temp.got('old') ->> 'signupId')::uuid, pg_temp.h('a')) ->> 'status',
  'EXPIRED', 'código vencido: EXPIRED');
select pg_temp.logout();
update private.eva_mobipedidos_signups set phone_code_sends = 3, phone_code_sent_at = now() - interval '1 hour'
where id = (pg_temp.got('old') ->> 'signupId')::uuid;
select pg_temp.as_service();
select is(public.eva_mobipedidos_signup_otp_issue((pg_temp.got('old') ->> 'signupId')::uuid, pg_temp.h('b')) ->> 'status',
  'RATE_LIMITED', 'mais de 3 envios: RATE_LIMITED');

-- 27-28: o reenvio NÃO zera as tentativas (no máximo 5 palpites por cadastro).
select set_config('b6.again', public.eva_mobipedidos_signup_reserve(pg_temp.input('SITE', '33445566000186', 'b6-6@example.invalid',
  '{"phone": "5511911112222"}'::jsonb))::text, true);
select public.eva_mobipedidos_signup_otp_issue((pg_temp.got('again') ->> 'signupId')::uuid, pg_temp.h('a'));
select pg_temp.verify((pg_temp.got('again') ->> 'signupId')::uuid, pg_temp.h('e'));
select pg_temp.logout();
update private.eva_mobipedidos_signups set phone_code_sent_at = now() - interval '2 minutes'
where id = (pg_temp.got('again') ->> 'signupId')::uuid;
select pg_temp.as_service();
select public.eva_mobipedidos_signup_otp_issue((pg_temp.got('again') ->> 'signupId')::uuid, pg_temp.h('b'));
-- A tabela é privada (sem GRANT nem para service_role): a leitura direta é do dono.
select pg_temp.logout();
select is((select phone_code_attempts from private.eva_mobipedidos_signups where id = (pg_temp.got('again') ->> 'signupId')::uuid),
  1, 'reenvio mantém a tentativa errada');
select pg_temp.as_service();
select is(pg_temp.verify((pg_temp.got('again') ->> 'signupId')::uuid, pg_temp.h('e')),
  jsonb_build_object('status', 'INVALID', 'remaining', 3), 'depois do reenvio restam 3, não 4');

-- 29-30: no máximo 6 códigos por número em 24 h, somando os cadastros (já foram 5 para este número).
select set_config('b6.day1', public.eva_mobipedidos_signup_reserve(pg_temp.input('SITE', '44556677000186', 'b6-7@example.invalid'))::text, true);
select set_config('b6.day2', public.eva_mobipedidos_signup_reserve(pg_temp.input('SITE', '55667788000186', 'b6-8@example.invalid'))::text, true);
select is(public.eva_mobipedidos_signup_otp_issue((pg_temp.got('day1') ->> 'signupId')::uuid, pg_temp.h('a')) ->> 'status',
  'READY', '6º código do dia para o número: READY');
select is(public.eva_mobipedidos_signup_otp_issue((pg_temp.got('day2') ->> 'signupId')::uuid, pg_temp.h('a')) ->> 'status',
  'RATE_LIMITED', '7º código do dia para o número, em outro cadastro: RATE_LIMITED');
select pg_temp.logout();

-- 31-32: sem o número validado em 30 minutos o cadastro vence e libera o CNPJ.
update private.eva_mobipedidos_signups set created_at = now() - interval '31 minutes'
where id = (pg_temp.got('old') ->> 'signupId')::uuid;
select pg_temp.as_service();
select is(public.eva_mobipedidos_signup_otp_issue((pg_temp.got('old') ->> 'signupId')::uuid, pg_temp.h('c')) ->> 'status',
  'INVALID', 'cadastro com mais de 30 min sem número validado não recebe código');
select is(public.eva_mobipedidos_signup_reserve(pg_temp.input('SITE', '12345678000195', 'b6-9@example.invalid',
    '{"phone": "5511933334444"}'::jsonb)) ->> 'status', 'RESERVED', '30 min sem número validado: o CNPJ fica livre');

-- 33-34: no WhatsApp a conversa prova o número; não há código para emitir.
select pg_temp.logout();
insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('b6100000-0000-4000-8000-000000000001', 'eva.mobipedidos_self_signup_whatsapp', true)
on conflict (empresa_id, flag_key) do update set enabled = true;
select pg_temp.as_service();
select set_config('b6.wa', public.eva_mobipedidos_signup_reserve(pg_temp.input('WHATSAPP', '22334455000186', 'b6-5@example.invalid',
  '{"empresaId": "b6100000-0000-4000-8000-000000000001"}'::jsonb))::text, true);
select is(pg_temp.got('wa') ->> 'phoneVerified', 'true', 'WhatsApp: número já validado pela conversa');
select is(public.eva_mobipedidos_signup_otp_issue((pg_temp.got('wa') ->> 'signupId')::uuid, pg_temp.h('a')) ->> 'status',
  'INVALID', 'WhatsApp não recebe código');

-- 35-36: usuário logado não chega nas funções.
select pg_temp.as_user('b6100000-0000-4000-8000-000000000010');
select throws_ok($$ select public.eva_mobipedidos_signup_phone_code_issue('b6100000-0000-4000-8000-000000000099', repeat('a', 64)) $$,
  '42501', null, 'authenticated não emite código');
select throws_ok($$ select public.eva_mobipedidos_signup_phone_code_verify('b6100000-0000-4000-8000-000000000099', repeat('a', 64)) $$,
  '42501', null, 'authenticated não confere código');
select pg_temp.logout();

select * from finish();
rollback;
