begin;

create extension if not exists pgtap with schema extensions;
select plan(7);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('c5000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'torre-owner@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('c5000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'torre-admin@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active) values
  ('c5000000-0000-0000-0000-000000000001', 'Torre owner', 'torre-owner@example.test', true),
  ('c5000000-0000-0000-0000-000000000002', 'Torre admin', 'torre-admin@example.test', true)
on conflict (id) do update set active = true;

insert into public.user_roles (user_id, role) values
  ('c5000000-0000-0000-0000-000000000001', 'c_level'),
  ('c5000000-0000-0000-0000-000000000002', 'admin')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'c5000000-0000-0000-0000-000000000001', true, 'c5000000-0000-0000-0000-000000000001', 'pgTAP torre owner fixture')
on conflict (singleton) do update
  set user_id = excluded.user_id,
      active = true,
      appointed_by = excluded.appointed_by,
      appointment_reason = excluded.appointment_reason;

select ok(
  has_function_privilege('authenticated', 'public.eva_torre_controle_status()', 'EXECUTE')
    and not has_function_privilege('anon', 'public.eva_torre_controle_status()', 'EXECUTE')
    and not has_function_privilege('service_role', 'public.eva_torre_controle_status()', 'EXECUTE'),
  'só authenticated executa a Torre de controle'
);
select ok(
  position('eva_is_c_level_owner' in pg_get_functiondef('public.eva_torre_controle_status()'::regprocedure)) > 0,
  'a Torre é restrita ao dono C-Level ativo'
);

select set_config('request.jwt.claims', '{"sub":"c5000000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  'select public.eva_torre_controle_status()',
  '42501',
  'eva_torre_controle_c_level_owner_required',
  'admin que não é o dono C-Level é recusado'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"c5000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select lives_ok('select public.eva_torre_controle_status()', 'o dono C-Level lê a Torre');
select is(
  jsonb_typeof(public.eva_torre_controle_status()),
  'object',
  'devolve jsonb objeto'
);
select ok(
  public.eva_torre_controle_status() ?& array['whatsapp_transacional','avisos','asaas_inbox','cobranca_regua','fechamento','chips','fluxos','supervisor','campanhas','disparos_flags'],
  'todos os elos presentes'
);
select is(
  public.eva_torre_controle_status() #>> '{whatsapp_transacional,test_mode}',
  'true',
  'sem linha configurada, o WhatsApp transacional nasce em modo teste'
);
reset role;

select * from finish();

rollback;
