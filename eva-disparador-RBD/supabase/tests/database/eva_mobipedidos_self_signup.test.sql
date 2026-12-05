-- Autocadastro do lojista MobiPedidos (20261115000000). Dados sintéticos; tudo é desfeito no fim.
-- CNPJs com dígito válido, gerados para teste. Nunca rodar em projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
select plan(34);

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

create or replace function pg_temp.input(p_cnpj text, p_email text, p_extra jsonb default '{}'::jsonb) returns jsonb
language sql as $$
  select jsonb_build_object('channel', 'SITE', 'cnpj', p_cnpj, 'storeName', 'Loja Teste',
    'email', p_email, 'phone', '5511999990000', 'consent', jsonb_build_object('type', 'PRIVACY_NOTICE')) || p_extra;
$$;

create or replace function pg_temp.reserve(p_cnpj text, p_email text, p_extra jsonb default '{}'::jsonb) returns jsonb
language sql as $$ select public.eva_mobipedidos_signup_reserve(pg_temp.input(p_cnpj, p_email, p_extra)); $$;

create or replace function pg_temp.got(p_key text) returns jsonb
language sql as $$ select current_setting('a5.' || p_key)::jsonb; $$;

insert into public.crm_empresas (id, name, slug)
values ('a5100000-0000-4000-8000-000000000001', 'A5 Empresa', 'a5-empresa');

-- 1-8: só service_role chama as funções.
select ok(not has_function_privilege('anon', 'public.eva_mobipedidos_signup_reserve(jsonb)', 'execute'), 'anon não reserva');
select ok(not has_function_privilege('anon', 'public.eva_mobipedidos_signup_provision(uuid,uuid)', 'execute'), 'anon não cria loja');
select ok(not has_function_privilege('anon', 'public.eva_mobipedidos_signup_fail(uuid,text)', 'execute'), 'anon não marca falha');
select ok(not has_function_privilege('anon', 'public.eva_mobipedidos_signup_whatsapp_enabled(uuid)', 'execute'), 'anon não lê a flag');
select ok(not has_function_privilege('anon', 'public.eva_mobipedidos_signup_stale_user(text)', 'execute'), 'anon não procura conta');
select ok(not has_function_privilege('authenticated', 'public.eva_mobipedidos_signup_reserve(jsonb)', 'execute'), 'authenticated não reserva');
select ok(not has_function_privilege('authenticated', 'public.eva_mobipedidos_signup_provision(uuid,uuid)', 'execute'), 'authenticated não cria loja');
select ok(has_function_privilege('service_role', 'public.eva_mobipedidos_signup_reserve(jsonb)', 'execute'), 'service_role reserva');

-- 9-10: flag desligada fecha tudo.
select pg_temp.as_service();
select is(pg_temp.reserve('11222333000181', 'a5-1@example.invalid') ->> 'status', 'DISABLED', 'flag desligada: DISABLED');
select is(public.eva_mobipedidos_signup_whatsapp_enabled('a5100000-0000-4000-8000-000000000001'), false,
  'WhatsApp desligado por padrão');
select pg_temp.logout();

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.mobipedidos_self_signup';
-- 20261115100000: o site também exige a flag do código de WhatsApp.
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.mobipedidos_self_signup_phone_code';

-- 11: só a flag global ligada não abre o WhatsApp.
select pg_temp.as_service();
select is(public.eva_mobipedidos_signup_whatsapp_enabled('a5100000-0000-4000-8000-000000000001'), false,
  'WhatsApp precisa da flag da empresa');

-- 12-16: reserva, repetição, CNPJ inválido e chave extra.
select set_config('a5.reserve', pg_temp.reserve('11.222.333/0001-81', 'A5-1@Example.invalid')::text, true);
select is(pg_temp.got('reserve') ->> 'status', 'RESERVED', 'flag ligada: RESERVED');
select is(pg_temp.reserve('11222333000181', 'a5-2@example.invalid') ->> 'status', 'DUPLICATE',
  'mesmo CNPJ com outro e-mail: DUPLICATE');
select is(pg_temp.reserve('11222333000181', 'a5-1@example.invalid') ->> 'status', 'PENDING',
  'mesmo CNPJ e e-mail sem confirmar: PENDING (reenvia o e-mail)');
select throws_ok($$ select pg_temp.reserve('11222333000182', 'a5-3@example.invalid') $$,
  '22023', 'mobipedidos_signup_invalid_input', 'CNPJ com dígito errado é recusado');
select throws_ok($$ select pg_temp.reserve('12345678000195', 'a5-3@example.invalid', '{"isAdmin": true}'::jsonb) $$,
  '22023', 'mobipedidos_signup_invalid_input', 'chave extra no corpo é recusada');

-- 17: teto global conta os vivos.
select is(pg_temp.reserve('12345678000195', 'a5-3@example.invalid', '{"hourlyLimit": "1"}'::jsonb) ->> 'status',
  'RATE_LIMITED', 'teto global: RATE_LIMITED');
select pg_temp.logout();

-- O número de WhatsApp já validado (o código é coberto em eva_mobipedidos_signup_whatsapp_code).
update private.eva_mobipedidos_signups set phone_verified_at = now()
where id = (pg_temp.got('reserve') ->> 'signupId')::uuid;

-- 18-21: só o usuário marcado, com o mesmo e-mail e o e-mail confirmado, vira dono.
insert into auth.users (id, email, raw_app_meta_data, email_confirmed_at) values
  ('a5100000-0000-4000-8000-000000000010', 'a5-1@example.invalid', '{}'::jsonb, now()),
  ('a5100000-0000-4000-8000-000000000011', 'a5-outro@example.invalid',
    jsonb_build_object('eva_mobipedidos_signup', pg_temp.got('reserve') ->> 'signupId'), now())
on conflict (id) do nothing;
select pg_temp.as_service();
select throws_ok(format($$ select public.eva_mobipedidos_signup_provision(%L, %L) $$,
    pg_temp.got('reserve') ->> 'signupId', 'a5100000-0000-4000-8000-000000000010'),
  '22023', 'mobipedidos_signup_invalid_input', 'usuário sem a marca não vira dono');
select throws_ok(format($$ select public.eva_mobipedidos_signup_provision(%L, %L) $$,
    pg_temp.got('reserve') ->> 'signupId', 'a5100000-0000-4000-8000-000000000011'),
  '22023', 'mobipedidos_signup_invalid_input', 'e-mail diferente do cadastro não vira dono');
select pg_temp.logout();
update auth.users set raw_app_meta_data = jsonb_build_object('eva_mobipedidos_signup', pg_temp.got('reserve') ->> 'signupId'),
  email_confirmed_at = null
where id = 'a5100000-0000-4000-8000-000000000010';
select pg_temp.as_service();
select throws_ok(format($$ select public.eva_mobipedidos_signup_provision(%L, %L) $$,
    pg_temp.got('reserve') ->> 'signupId', 'a5100000-0000-4000-8000-000000000010'),
  '22023', 'mobipedidos_signup_invalid_input', 'e-mail não confirmado não cria loja');
select pg_temp.logout();
update auth.users set email_confirmed_at = now() where id = 'a5100000-0000-4000-8000-000000000010';
select pg_temp.as_service();
select set_config('a5.provision', public.eva_mobipedidos_signup_provision(
    (pg_temp.got('reserve') ->> 'signupId')::uuid, 'a5100000-0000-4000-8000-000000000010')::text, true);
select is(pg_temp.got('provision') ->> 'status', 'PROVISIONED', 'e-mail confirmado: loja criada');
select pg_temp.logout();

-- 22-23: dono com acesso ativo, e repetir não cria outra loja.
select ok(exists (select 1 from pedidos.memberships m
  where m.user_id = 'a5100000-0000-4000-8000-000000000010'
    and m.restaurant_id = (pg_temp.got('provision') ->> 'restaurantId')::uuid
    and m.role = 'merchant_owner' and m.status = 'active'), 'dono com acesso ativo à loja');
select pg_temp.as_service();
select is(public.eva_mobipedidos_signup_provision((pg_temp.got('reserve') ->> 'signupId')::uuid,
    'a5100000-0000-4000-8000-000000000010') ->> 'restaurantId',
  pg_temp.got('provision') ->> 'restaurantId', 'repetir não cria outra loja');
select pg_temp.logout();

-- 24: CNPJ de loja instalada não abre cadastro, mesmo sem cadastro vivo.
update private.eva_mobipedidos_signups set status = 'FAILED', error_code = 'contested'
where id = (pg_temp.got('reserve') ->> 'signupId')::uuid;
select pg_temp.as_service();
select is(pg_temp.reserve('11222333000181', 'a5-9@example.invalid') ->> 'status', 'DUPLICATE',
  'CNPJ de loja instalada: DUPLICATE');
select pg_temp.logout();

-- 25: CNPJ de assinatura viva não abre cadastro.
insert into private.eva_product_subscriptions (id, empresa_id, product_id, product_code, plan_id, plan_code,
  restaurant_id, actor_user_id, idempotency_key, external_reference, amount_cents, first_due_date,
  customer_legal_name, customer_document, customer_phone, status)
select 'a5100000-0000-4000-8000-0000000000a1', 'a5100000-0000-4000-8000-000000000001', p.id, 'MOBIPEDIDOS', pl.id, 'COMPLETO',
  (pg_temp.got('provision') ->> 'restaurantId')::uuid, 'a5100000-0000-4000-8000-000000000010', gen_random_uuid(),
  'EVA-MP-a51000000000400080000000000000a1', 9900, current_date, 'Cliente A5', '22334455000186', '11999990000', 'CREATED'
from public.eva_products p join public.eva_product_plans pl on pl.product_id = p.id and pl.code = 'COMPLETO'
where p.code = 'MOBIPEDIDOS' limit 1;
select pg_temp.as_service();
select is(pg_temp.reserve('22334455000186', 'a5-10@example.invalid') ->> 'status', 'DUPLICATE',
  'CNPJ de assinatura viva: DUPLICATE');
select pg_temp.logout();

-- 26: CNPJ na configuração de uma loja não abre cadastro.
update pedidos.store_settings set config = config || jsonb_build_object('cnpj', '33.445.566/0001-86')
where restaurant_id = (pg_temp.got('provision') ->> 'restaurantId')::uuid;
select pg_temp.as_service();
select is(pg_temp.reserve('33445566000186', 'a5-11@example.invalid') ->> 'status', 'DUPLICATE',
  'CNPJ na configuração da loja: DUPLICATE');

-- 27-29: cadastro que falha libera o CNPJ e não conta no teto.
select set_config('a5.second', pg_temp.reserve('11444777000161', 'a5-4@example.invalid')::text, true);
select is(public.eva_mobipedidos_signup_fail((pg_temp.got('second') ->> 'signupId')::uuid, 'email_in_use') ->> 'status',
  'FAILED', 'e-mail com conta: FAILED');
select is(pg_temp.reserve('11444777000161', 'a5-5@example.invalid') ->> 'status', 'RESERVED', 'CNPJ volta a ficar livre');
select pg_temp.logout();
update private.eva_mobipedidos_signups set status = 'FAILED' where status = 'RESERVED';
select pg_temp.as_service();
select is(pg_temp.reserve('44556677000186', 'a5-6@example.invalid', '{"hourlyLimit": "1"}'::jsonb) ->> 'status',
  'RESERVED', 'falhas não contam no teto global');
select pg_temp.logout();

-- 30: cadastro sem confirmação há mais de 48 h expira e libera o CNPJ.
update private.eva_mobipedidos_signups set created_at = now() - interval '49 hours'
where cnpj = '44556677000186';
select pg_temp.as_service();
select is(pg_temp.reserve('44556677000186', 'a5-7@example.invalid') ->> 'status', 'RESERVED', 'expirado libera o CNPJ');
select pg_temp.logout();

-- 31-32: conta morta (nunca confirmada) de cadastro falho pode sair; conta confirmada nunca.
insert into auth.users (id, email, raw_app_meta_data) values
  ('a5100000-0000-4000-8000-000000000012', 'a5-4@example.invalid',
    jsonb_build_object('eva_mobipedidos_signup', pg_temp.got('second') ->> 'signupId'))
on conflict (id) do nothing;
select pg_temp.as_service();
select is(public.eva_mobipedidos_signup_stale_user('a5-4@example.invalid'), 'a5100000-0000-4000-8000-000000000012'::uuid,
  'conta morta de cadastro falho');
select is(public.eva_mobipedidos_signup_stale_user('a5-1@example.invalid'), null::uuid, 'conta confirmada nunca sai');
select pg_temp.logout();

-- 33-34: usuário logado não chega nas funções.
select pg_temp.as_user('a5100000-0000-4000-8000-000000000010');
select throws_ok($$ select public.eva_mobipedidos_signup_fail('a5100000-0000-4000-8000-000000000099', 'x') $$,
  '42501', null, 'authenticated não marca falha');
select throws_ok($$ select public.eva_mobipedidos_signup_stale_user('a5-4@example.invalid') $$,
  '42501', null, 'authenticated não procura conta');
select pg_temp.logout();

select * from finish();
rollback;
