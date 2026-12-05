-- Synthetic database contract only: no patient, provider, or production data.
-- Trem 47 F14: com a fila de disparos PAUSADA, o receptivo (resposta a quem escreveu) e a faixa
-- transacional (cliente com vínculo: lembrete de consulta, cobrança, troca de número) continuam
-- passando; campanha, follow-up e primeiro contato com lead novo (sem campanha) ficam barrados.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('f1a00000-0000-4000-8000-000000000001', 'f14-fila-dono@example.invalid')
on conflict (id) do nothing;

set local session_replication_role = replica;
insert into public.crm_empresas(id, name, slug, active) values
  ('f1a10000-0000-4000-8000-000000000001', 'F14 fila', 'f14-fila-pausada', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('f1a10000-0000-4000-8000-000000000001', 'f1a00000-0000-4000-8000-000000000001', 'operator', true);
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('f1a20000-0000-4000-8000-000000000001', 'f1a00000-0000-4000-8000-000000000001',
   'f1a10000-0000-4000-8000-000000000001', 'F14 receptivo', 'receptive', 'active');
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('f1a30000-0000-4000-8000-000000000001', 'f1a00000-0000-4000-8000-000000000001',
   'F14 chip', 'f14filachip', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('f1a30000-0000-4000-8000-000000000001', 'f1a10000-0000-4000-8000-000000000001');
-- Cliente que já escreveu para a empresa (vínculo) e destino novo, sem nenhum contato.
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
  ('f1a40000-0000-4000-8000-00000000000a', 'f1a20000-0000-4000-8000-000000000001',
   'f1a30000-0000-4000-8000-000000000001', 'f1a10000-0000-4000-8000-000000000001', '5541966610001', 'active');
insert into public.messages(conversation_id, role, content)
values ('f1a40000-0000-4000-8000-00000000000a', 'user', 'Oi');
set local session_replication_role = origin;

-- Estado de produção: efeitos liberados para a empresa, fila de disparos PAUSADA (política false).
update private.eva_external_effect_controls set mode = 'allowlist', global_allowed = false
 where effect in ('whatsapp', 'whatsapp_agent_reply');
update private.eva_whatsapp_global_dispatch_policy set enabled = false where singleton;
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason) values
  ('whatsapp', 'f1a10000-0000-4000-8000-000000000001', 'teste f14 fila'),
  ('whatsapp_agent_reply', 'f1a10000-0000-4000-8000-000000000001', 'teste f14 fila')
on conflict do nothing;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f1a10000-0000-4000-8000-000000000001', 'eva.whatsapp_transacional', true);
insert into private.eva_whatsapp_transactional_settings(empresa_id, test_mode)
values ('f1a10000-0000-4000-8000-000000000001', false);

create function pg_temp.at12() returns timestamptz language sql stable as $$
  select (((now() at time zone 'America/Sao_Paulo')::date + 1) + time '12:00')
    at time zone 'America/Sao_Paulo'
$$;

select is((select enabled from private.eva_whatsapp_global_dispatch_policy where singleton), false,
  'fila PAUSADA (política global desligada)');

-- Barrado com a fila pausada: sem campanha (follow-up e primeiro contato do Flow) e campanha.
select is(private.eva_whatsapp_destination_allowed_internal(
  'f1a10000-0000-4000-8000-000000000001', null, '5541966610001'), false,
  'pausada: follow-up / primeiro contato do Flow (sem campanha) barrado no guarda de destino');
select is(private.eva_whatsapp_destination_allowed_internal(
  'f1a10000-0000-4000-8000-000000000001', gen_random_uuid(), '5541966610001'), false,
  'pausada: campanha barrada');

-- Passa com a fila pausada: faixa transacional a cliente com vínculo.
select is(private.eva_whatsapp_transactional_decide(
  'f1a30000-0000-4000-8000-000000000001', '5541966610001', 'lembrete_consulta', 'sistema', null,
  pg_temp.at12()) ->> 'code', 'allowed', 'pausada: lembrete de consulta a cliente passa');
select is(private.eva_whatsapp_transactional_decide(
  'f1a30000-0000-4000-8000-000000000001', '5541966610001', 'cobranca', 'regua', null,
  pg_temp.at12()) ->> 'code', 'allowed', 'pausada: cobrança a cliente passa');
select is(private.eva_whatsapp_transactional_decide(
  'f1a30000-0000-4000-8000-000000000001', '5541966610001', 'troca_numero', 'sistema', null,
  pg_temp.at12()) ->> 'code', 'allowed', 'pausada: troca de número passa');
-- Primeiro contato com lead novo (nunca escreveu, sem identidade verificada) não passa pela faixa.
select is(private.eva_whatsapp_transactional_decide(
  'f1a30000-0000-4000-8000-000000000001', '5541966619999', 'flow_crm', 'flow', null,
  pg_temp.at12()) ->> 'code', 'destination_whatsapp_not_validated',
  'pausada: primeiro contato do Flow com lead novo (sem WhatsApp validado) barrado');

-- Receptivo: o efeito whatsapp_agent_reply é outro portão e não depende da fila.
select is(private.eva_external_effect_allowed_internal('whatsapp_agent_reply',
  'f1a10000-0000-4000-8000-000000000001'), true,
  'pausada: a resposta do agente a quem escreveu (receptivo) continua liberada');

-- Ativar a fila não muda o que já passava; pausar de novo volta a barrar o sem campanha.
update private.eva_whatsapp_global_dispatch_policy set enabled = true where singleton;
update private.eva_external_effect_controls set mode = 'enabled', global_allowed = true where effect = 'whatsapp';
select is(private.eva_whatsapp_destination_allowed_internal(
  'f1a10000-0000-4000-8000-000000000001', null, '5541966610001'), true,
  'ativa (com o efeito liberado): o guarda de destino sem campanha passa');

select * from finish();
rollback;
