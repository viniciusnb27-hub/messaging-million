-- 20261025240200: envio de WhatsApp sem campanha (follow-up, régua de cobrança) só passa com o
-- disparo global da empresa ligado pelo dono; com campanha, a regra anterior. Fixture sintética.
begin;
create extension if not exists pgtap with schema extensions;
select plan(7);

insert into public.crm_empresas(id, name, slug, active) values
  ('f6100000-0000-4000-8000-00000000000a', 'Empresa guarda', 'empresa-guarda-sem-campanha', true),
  ('f6100000-0000-4000-8000-00000000000b', 'Empresa inativa', 'empresa-guarda-inativa', false);

update private.eva_external_effect_controls set mode = 'disabled', global_allowed = false
 where effect = 'whatsapp';
update private.eva_whatsapp_global_dispatch_policy set enabled = false where singleton;

select is(private.eva_whatsapp_destination_allowed_internal(
  'f6100000-0000-4000-8000-00000000000a', null, '5541900000001'), false,
  'sem campanha e com o WhatsApp desligado, recusa');

update private.eva_external_effect_controls set mode = 'allowlist' where effect = 'whatsapp';
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason)
values ('whatsapp', 'f6100000-0000-4000-8000-00000000000a', 'teste');
select is(private.eva_whatsapp_destination_allowed_internal(
  'f6100000-0000-4000-8000-00000000000a', null, '5541900000001'), false,
  'sem campanha, a allowlist da empresa não basta');

update private.eva_external_effect_controls set mode = 'enabled', global_allowed = true
 where effect = 'whatsapp';
select is(private.eva_whatsapp_destination_allowed_internal(
  'f6100000-0000-4000-8000-00000000000a', null, '5541900000001'), false,
  'sem campanha e com a política global desligada, recusa');

update private.eva_whatsapp_global_dispatch_policy set enabled = true where singleton;
select is(private.eva_whatsapp_destination_allowed_internal(
  'f6100000-0000-4000-8000-00000000000a', null, '5541900000001'), true,
  'sem campanha e com o disparo global ligado, aceita (follow-up e régua enviam)');
select is(private.eva_whatsapp_destination_allowed_internal(
  'f6100000-0000-4000-8000-00000000000b', null, '5541900000001'), false,
  'empresa inativa continua recusada');
select is(private.eva_whatsapp_destination_allowed_internal(
  'f6100000-0000-4000-8000-00000000000a', null, ''), false,
  'destino vazio continua recusado');
select is(private.eva_whatsapp_destination_allowed_internal(
  'f6100000-0000-4000-8000-00000000000a', gen_random_uuid(), '5541900000001'), false,
  'campanha de outra empresa continua recusada');

select * from finish();
rollback;
