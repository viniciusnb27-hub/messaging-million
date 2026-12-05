-- Synthetic database contract only: no patient, provider, or production data.
-- Trem 47 F14 (forward-fix): alertas do C-level vão para TODOS os C-level da empresa com telefone
-- confirmado (mais extras), e o chip é escolhido na hora do envio com troca automática.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users (id, instance_id, aud, role, email, phone, phone_confirmed_at, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
  ('f1b00000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'f14a-a@example.test', '5541900010001', now(), 'x', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('f1b00000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'f14a-b@example.test', '5541900010002', now(), 'x', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('f1b00000-0000-4000-8000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'f14a-c@example.test', '5541900010003', null, 'x', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('f1b00000-0000-4000-8000-000000000004', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'f14a-d@example.test', '5541900010004', now(), 'x', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('f1b00000-0000-4000-8000-000000000001', 'C-level A', 'f14a-a@example.test', true),
  ('f1b00000-0000-4000-8000-000000000002', 'C-level B', 'f14a-b@example.test', true),
  ('f1b00000-0000-4000-8000-000000000003', 'C-level C sem telefone', 'f14a-c@example.test', true),
  ('f1b00000-0000-4000-8000-000000000004', 'Admin D', 'f14a-d@example.test', true)
on conflict (id) do update set active = true;
insert into public.user_roles (user_id, role) values
  ('f1b00000-0000-4000-8000-000000000001', 'c_level'),
  ('f1b00000-0000-4000-8000-000000000002', 'c_level'),
  ('f1b00000-0000-4000-8000-000000000003', 'c_level'),
  ('f1b00000-0000-4000-8000-000000000004', 'admin')
on conflict do nothing;
insert into public.crm_empresas (id, name, slug, active) values
  ('f1c00000-0000-4000-8000-000000000001', 'F14 alertas auto', 'f14-alertas-auto', true);
insert into public.crm_empresa_members (empresa_id, user_id, role, active)
select 'f1c00000-0000-4000-8000-000000000001', u, 'c_level', true
  from unnest(array['f1b00000-0000-4000-8000-000000000001', 'f1b00000-0000-4000-8000-000000000002',
    'f1b00000-0000-4000-8000-000000000003', 'f1b00000-0000-4000-8000-000000000004']::uuid[]) u
on conflict do nothing;
insert into public.devices (id, user_id, name, instance_name, status) values
  ('f1d00000-0000-4000-8000-000000000001', 'f1b00000-0000-4000-8000-000000000001', 'Chip 1', 'f14a-chip1', 'connected'),
  ('f1d00000-0000-4000-8000-000000000002', 'f1b00000-0000-4000-8000-000000000001', 'Chip 2', 'f14a-chip2', 'connected'),
  ('f1d00000-0000-4000-8000-000000000003', 'f1b00000-0000-4000-8000-000000000001', 'Chip 3 caído', 'f14a-chip3', 'disconnected');
insert into public.device_empresa_assignments (device_id, empresa_id) values
  ('f1d00000-0000-4000-8000-000000000001', 'f1c00000-0000-4000-8000-000000000001'),
  ('f1d00000-0000-4000-8000-000000000002', 'f1c00000-0000-4000-8000-000000000001'),
  ('f1d00000-0000-4000-8000-000000000003', 'f1c00000-0000-4000-8000-000000000001');
-- Chip preferido caído; janela o dia todo; alertas ligados só dentro da transação.
insert into private.eva_clevel_alert_settings (singleton, device_id, empresa_id, window_start, window_end, cooldown_minutes)
values (true, 'f1d00000-0000-4000-8000-000000000003', 'f1c00000-0000-4000-8000-000000000001', '00:00', '23:59', 5)
on conflict (singleton) do update set device_id = excluded.device_id, empresa_id = excluded.empresa_id,
  window_start = excluded.window_start, window_end = excluded.window_end, cooldown_minutes = excluded.cooldown_minutes;
insert into private.eva_clevel_alert_recipients (label, phone, empresa_id)
values ('Extra', '5511999990000', 'f1c00000-0000-4000-8000-000000000001');
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.alertas_clevel_whatsapp';

create function pg_temp.as_service() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);
end; $$;
select pg_temp.as_service();

-- Destinatários: C-level com telefone confirmado + extra; sem o sem-telefone e sem o admin.
select is((select array_agg(phone order by phone) from private.eva_clevel_alert_recipient_phones('f1c00000-0000-4000-8000-000000000001')),
  array['5511999990000', '5541900010001', '5541900010002'],
  'destinatários = C-level com telefone confirmado + extras (sem telefone não confirmado, sem admin)');
select is((select count(*)::int from private.eva_clevel_alert_recipient_phones('f1c00000-0000-4000-8000-000000000001') where source = 'auto'), 2, 'dois automáticos');

-- O mesmo número como extra e como C-level aparece uma vez.
insert into private.eva_clevel_alert_recipients (label, phone, empresa_id)
values ('Duplicado', '5541900010001', 'f1c00000-0000-4000-8000-000000000001');
select is((select count(*)::int from private.eva_clevel_alert_recipient_phones('f1c00000-0000-4000-8000-000000000001')), 3, 'número repetido conta uma vez');
delete from private.eva_clevel_alert_recipients where label = 'Duplicado';

-- Trem 49: extra de outra empresa não recebe alerta desta; extra sem empresa também não.
insert into public.crm_empresas (id, name, slug, active) values
  ('f1c00000-0000-4000-8000-000000000002', 'F14 outra empresa', 'f14-outra-empresa', true);
insert into private.eva_clevel_alert_recipients (label, phone, empresa_id) values
  ('Extra outra', '5511999990001', 'f1c00000-0000-4000-8000-000000000002'),
  ('Extra sem empresa', '5511999990002', null);
select ok(not exists (select 1 from private.eva_clevel_alert_recipient_phones('f1c00000-0000-4000-8000-000000000001')
                       where phone in ('5511999990001', '5511999990002')),
  'extra de outra empresa (ou sem empresa) fica fora dos alertas desta empresa');
select is((select array_agg(phone) from private.eva_clevel_alert_recipient_phones('f1c00000-0000-4000-8000-000000000002')),
  array['5511999990001'], 'o extra recebe os alertas da própria empresa');
delete from private.eva_clevel_alert_recipients where empresa_id = 'f1c00000-0000-4000-8000-000000000002' or empresa_id is null;

-- Trem 49: quem pediu para sair (blacklist da empresa ou supressão) não recebe, nem extra nem C-level.
insert into private.eva_clevel_alert_recipients (label, phone, empresa_id) values
  ('Extra SAIR', '5511999990003', 'f1c00000-0000-4000-8000-000000000001'),
  ('Extra supressão', '5511999990004', 'f1c00000-0000-4000-8000-000000000001'),
  ('Extra exterior', '1415555012345', 'f1c00000-0000-4000-8000-000000000001');
insert into public.blacklist (user_id, phone, label) values
  ('f1b00000-0000-4000-8000-000000000001', '5511999990003', 'SAIR'),
  ('f1b00000-0000-4000-8000-000000000001', '5541900010002', 'SAIR');
insert into public.crm_contact_suppressions (empresa_id, channel, reason, active, destination_hash)
values ('f1c00000-0000-4000-8000-000000000001', 'whatsapp', 'opt_out', true,
  private.eva_whatsapp_destination_hash('5511999990004'));
select is((select array_agg(phone order by phone) from private.eva_clevel_alert_recipient_phones('f1c00000-0000-4000-8000-000000000001')),
  array['1415555012345', '5511999990000', '5541900010001'],
  'blacklist/SAIR e supressão ficam fora (extra e C-level); número do exterior não quebra o filtro');
-- A blacklist de outra empresa não vale aqui.
delete from public.blacklist where phone = '5541900010002';
insert into public.crm_empresa_members (empresa_id, user_id, role, active)
values ('f1c00000-0000-4000-8000-000000000002', 'f1b00000-0000-4000-8000-000000000004', 'admin', true)
on conflict do nothing;
delete from public.crm_empresa_members where empresa_id = 'f1c00000-0000-4000-8000-000000000001'
   and user_id = 'f1b00000-0000-4000-8000-000000000004';
insert into public.blacklist (user_id, phone, label) values ('f1b00000-0000-4000-8000-000000000004', '5541900010002', 'outra');
select ok(exists (select 1 from private.eva_clevel_alert_recipient_phones('f1c00000-0000-4000-8000-000000000001')
                   where phone = '5541900010002'), 'blacklist de outra empresa não tira o C-level desta');
delete from public.blacklist where user_id in ('f1b00000-0000-4000-8000-000000000001', 'f1b00000-0000-4000-8000-000000000004');
delete from public.crm_contact_suppressions where empresa_id = 'f1c00000-0000-4000-8000-000000000001';
delete from private.eva_clevel_alert_recipients where label in ('Extra SAIR', 'Extra supressão', 'Extra exterior');

-- Ciclo: um alerta vira uma mensagem por destinatário, sem chip fixo.
select public.eva_clevel_alert_raise('billing:teste_auto_1', 'Cobrança travada de teste 1');
select is((public.eva_clevel_alert_cycle('2026-11-01 15:00:00+00') ->> 'canSend')::boolean, true, 'pode enviar sem chip fixo (chip é escolhido na hora)');
select is((select count(*)::int from private.eva_sistema_alertas_whatsapp where texto like '%teste 1%'), 3, 'uma mensagem por destinatário');
select is((select count(distinct texto)::int from private.eva_sistema_alertas_whatsapp), 1, 'todos recebem a mesma mensagem');
select ok((select bool_and(device_id is null) from private.eva_sistema_alertas_whatsapp), 'a fila não fixa o chip');

-- pegar: o chip preferido está caído, então sai um chip conectado da empresa.
select ok((select bool_and(device_id in ('f1d00000-0000-4000-8000-000000000001', 'f1d00000-0000-4000-8000-000000000002'))
             from public.eva_sistema_alertas_whatsapp_pegar(10)),
  'preferido caído: o aviso sai por outro chip conectado');

-- Troca automática: o chip em uso cai e o próximo aviso sai pelo outro.
update public.devices set status = 'disconnected' where id = 'f1d00000-0000-4000-8000-000000000001';
select public.eva_clevel_alert_raise('billing:teste_auto_2', 'Cobrança travada de teste 2');
select public.eva_clevel_alert_cycle('2026-11-01 16:00:00+00');
select is((select array_agg(distinct device_id) from public.eva_sistema_alertas_whatsapp_pegar(10)),
  array['f1d00000-0000-4000-8000-000000000002']::uuid[], 'chip 1 caiu: o aviso sai pelo chip 2');

-- Sem nenhum chip conectado, o aviso sai sem chip (o worker recusa com device_unavailable).
update public.devices set status = 'disconnected' where id = 'f1d00000-0000-4000-8000-000000000002';
select public.eva_clevel_alert_raise('billing:teste_auto_3', 'Cobrança travada de teste 3');
select public.eva_clevel_alert_cycle('2026-11-01 17:00:00+00');
select is((select count(*)::int from public.eva_sistema_alertas_whatsapp_pegar(10) where device_id is null), 3, 'sem chip conectado: device_id vem vazio');

-- Pausada a flag, nada entra na fila.
update private.eva_feature_flag_defaults set enabled = false where flag_key = 'eva.alertas_clevel_whatsapp';
select public.eva_clevel_alert_raise('billing:teste_auto_4', 'Cobrança travada de teste 4');
select public.eva_clevel_alert_cycle('2026-11-01 18:00:00+00');
select is((select count(*)::int from private.eva_sistema_alertas_whatsapp where texto like '%teste 4%'), 0, 'flag desligada: não enfileira');

select * from finish();
rollback;
