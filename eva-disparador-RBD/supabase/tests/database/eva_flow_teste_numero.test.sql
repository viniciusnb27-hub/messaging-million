-- Synthetic database contract only: no patient, provider, or production data.
-- Flow: "Testar no meu WhatsApp" (20261031250030). As duas RPCs só leem a lista de destinos de teste:
-- número fora da lista ou vencido nunca passa, outra empresa não enxerga a lista, e nada de lead,
-- execução de Flow ou passo é criado ou alterado.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ── Contrato de segurança ─────────────────────────────────────────────────────────────────
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.flow_teste_numero'), false,
  'a flag eva.flow_teste_numero nasce desligada');
select ok(has_function_privilege('authenticated', 'public.eva_flow_test_targets(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.eva_flow_test_targets(uuid)', 'execute'),
  'a contagem de destinos é para usuário logado; anon não');
select ok(has_function_privilege('service_role', 'public.eva_flow_test_destination_ok(uuid,text)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_flow_test_destination_ok(uuid,text)', 'execute')
  and not has_function_privilege('anon', 'public.eva_flow_test_destination_ok(uuid,text)', 'execute'),
  'a conferência do número é só do service_role (a edge)');

-- ── Fixture ───────────────────────────────────────────────────────────────────────────────
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
  ('f6100000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'teste-dir@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('f6100000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'teste-fora@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('f6100000-0000-4000-8000-000000000001', 'Teste Diretoria', 'teste-dir@example.test', true),
  ('f6100000-0000-4000-8000-000000000002', 'Teste Fora', 'teste-fora@example.test', true)
on conflict (id) do update set active = true;
insert into public.user_roles (user_id, role) values
  ('f6100000-0000-4000-8000-000000000001', 'c_level'),
  ('f6100000-0000-4000-8000-000000000002', 'admin')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f6100000-0000-4000-8000-000000000001', true, 'f6100000-0000-4000-8000-000000000001', 'pgTAP teste numero owner')
on conflict (singleton) do update
  set user_id = excluded.user_id, active = true, appointed_by = excluded.appointed_by,
      appointment_reason = excluded.appointment_reason;
insert into public.crm_empresas(id, name, slug, active) values
  ('f6200000-0000-4000-8000-000000000001', 'Teste número A', 'teste-numero-a', true),
  ('f6200000-0000-4000-8000-000000000002', 'Teste número B', 'teste-numero-b', true);
insert into public.crm_empresa_members (empresa_id, user_id, role, active) values
  ('f6200000-0000-4000-8000-000000000001', 'f6100000-0000-4000-8000-000000000001', 'c_level', true),
  ('f6200000-0000-4000-8000-000000000001', 'f6100000-0000-4000-8000-000000000002', 'admin', true)
on conflict do nothing;

-- Destinos de teste: um válido e um vencido na empresa A; outro número só na empresa B.
select private.eva_whatsapp_transactional_test_destination_add(
  'f6200000-0000-4000-8000-000000000001', '5541999990001', interval '7 days', 'Meu número');
select private.eva_whatsapp_transactional_test_destination_add(
  'f6200000-0000-4000-8000-000000000001', '5541999990002', interval '7 days', 'Número vencido');
update private.eva_whatsapp_transactional_test_destinations
   set expires_at = now() - interval '1 hour'
 where empresa_id = 'f6200000-0000-4000-8000-000000000001' and label = 'Número vencido';
select private.eva_whatsapp_transactional_test_destination_add(
  'f6200000-0000-4000-8000-000000000002', '5541999990003', interval '7 days', 'Número da B');

create function pg_temp.as_user(p_user uuid) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.role', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', jsonb_build_object('role', 'authenticated', 'sub', p_user)::text, true);
end; $$;
create function pg_temp.as_service() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);
end; $$;

create temp table antes as
  select (select count(*) from public.crm_leads) leads,
         (select count(*) from public.eva_flow_runs) runs,
         (select count(*) from public.eva_flow_run_steps) steps,
         (select count(*) from public.message_delivery_outbox) outbox;

-- ── A conferência do número (service_role) ────────────────────────────────────────────────
select pg_temp.as_service();
select is(public.eva_flow_test_destination_ok('f6200000-0000-4000-8000-000000000001', '5541999990001'), true,
  'número cadastrado e dentro da validade passa');
select is(public.eva_flow_test_destination_ok('f6200000-0000-4000-8000-000000000001', '5541988880000'), false,
  'número fora da lista não passa');
select is(public.eva_flow_test_destination_ok('f6200000-0000-4000-8000-000000000001', '5541999990002'), false,
  'número vencido não passa');
select is(public.eva_flow_test_destination_ok('f6200000-0000-4000-8000-000000000001', '5541999990003'), false,
  'número da lista de OUTRA empresa não passa');
select is(public.eva_flow_test_destination_ok('f6200000-0000-4000-8000-000000000001', ''), false, 'vazio não passa');
select is(public.eva_flow_test_destination_ok('f6200000-0000-4000-8000-000000000001', '123'), false, 'curto demais não passa');

-- ── Botão: a Diretoria vê só a contagem e o rótulo ────────────────────────────────────────
select pg_temp.as_user('f6100000-0000-4000-8000-000000000001');
set local role authenticated;
select set_config('t.alvos', public.eva_flow_test_targets('f6200000-0000-4000-8000-000000000001')::text, false);
select is((current_setting('t.alvos')::jsonb)->>'destinos', '1', 'só 1 destino vale (o vencido não conta)');
select ok((current_setting('t.alvos')::jsonb)->'rotulos' ? 'Meu número', 'o rótulo aparece');
select ok(current_setting('t.alvos') !~ '5541999990001', 'o retorno nunca traz o número');
select is((current_setting('t.alvos')::jsonb)->>'externalEffects', 'false', 'leitura sem efeito externo');
select throws_ok($$select public.eva_flow_test_targets('f6200000-0000-4000-8000-000000000002')$$, '42501', 'flow_access_denied',
  'a Diretoria de uma empresa não vê a lista da outra');
select throws_ok($$select public.eva_flow_test_destination_ok('f6200000-0000-4000-8000-000000000001', '5541999990001')$$,
  '42501', null, 'usuário logado não consegue chamar a conferência do número');
reset role;

select pg_temp.as_user('f6100000-0000-4000-8000-000000000002');
set local role authenticated;
select throws_ok($$select public.eva_flow_test_targets('f6200000-0000-4000-8000-000000000001')$$, '42501', 'flow_access_denied',
  'quem não é Diretoria não vê a lista');
reset role;

-- ── Nada de lead, execução, passo ou envio foi criado ou alterado ─────────────────────────
select is((select count(*) from public.crm_leads), (select leads from antes), 'nenhum lead criado ou apagado');
select is((select count(*) from public.eva_flow_runs), (select runs from antes), 'nenhuma execução de Flow criada');
select is((select count(*) from public.eva_flow_run_steps), (select steps from antes), 'nenhum passo de execução criado');
select is((select count(*) from public.message_delivery_outbox), (select outbox from antes), 'nenhum envio registrado');

select * from finish();
rollback;
