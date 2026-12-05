-- 20261031241900: ligar/desligar agente pela Diretoria. A RPC confere a flag
-- eva.agentes_editor_natural no servidor e só aceita agente da própria empresa
-- (a.empresa_id = p_empresa). Tudo revertido no fim.
begin;

create extension if not exists pgtap with schema extensions;
select plan(5);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values ('f5190000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'f519-dono@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active)
values ('f5190000-0000-0000-0000-000000000001', 'Diretoria', 'f519-dono@example.test', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('f5190000-0000-0000-0000-000000000010', 'F519 A', 'f519-a', true),
  ('f5190000-0000-0000-0000-000000000020', 'F519 B', 'f519-b', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('f5190000-0000-0000-0000-000000000010', 'f5190000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('f5190000-0000-0000-0000-000000000020', 'f5190000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;
insert into public.user_roles (user_id, role) values ('f5190000-0000-0000-0000-000000000001', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f5190000-0000-0000-0000-000000000001', true, 'f5190000-0000-0000-0000-000000000001', 'f519 pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;
insert into public.agents (id, user_id, empresa_id, name, type, status) values
  ('f5190000-0000-0000-0000-000000000101', 'f5190000-0000-0000-0000-000000000001',
   'f5190000-0000-0000-0000-000000000010', 'Agente A', 'receptive', 'paused'),
  ('f5190000-0000-0000-0000-000000000102', 'f5190000-0000-0000-0000-000000000001',
   'f5190000-0000-0000-0000-000000000020', 'Agente B', 'receptive', 'paused');

select set_config('request.jwt.claims', '{"sub":"f5190000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;

-- Flag desligada: a RPC recusa no servidor, mesmo para a Diretoria.
select throws_ok($$select public.eva_agent_set_power('f5190000-0000-0000-0000-000000000010',
    'f5190000-0000-0000-0000-000000000101', true)$$,
  '42501', 'agent_power_disabled', 'flag desligada: não liga agente chamando a RPC direto');
reset role;
select is((select status::text from public.agents where id = 'f5190000-0000-0000-0000-000000000101'), 'paused',
  'com a flag desligada o agente não muda');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f5190000-0000-0000-0000-000000000010', 'eva.agentes_editor_natural', true);
set local role authenticated;
select is(public.eva_agent_set_power('f5190000-0000-0000-0000-000000000010',
    'f5190000-0000-0000-0000-000000000101', true)->>'status', 'active',
  'flag ligada: a Diretoria liga o agente da própria empresa');
select throws_ok($$select public.eva_agent_set_power('f5190000-0000-0000-0000-000000000010',
    'f5190000-0000-0000-0000-000000000102', true)$$,
  'P0002', 'agent_not_found', 'agente de outra empresa não entra');
reset role;
select is((select status::text from public.agents where id = 'f5190000-0000-0000-0000-000000000102'),
  'paused', 'o agente da outra empresa continua como estava');

select * from finish();
rollback;
