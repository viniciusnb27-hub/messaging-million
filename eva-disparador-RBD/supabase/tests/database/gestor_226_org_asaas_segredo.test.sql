-- Trem GestorFlow multi-cliente (gf-cobranca): Asaas do cliente — a chave e o token
-- do webhook ficam só no Vault, por organização; nenhuma resposta, view ou auditoria
-- devolve segredo; uma organização não vê o estado da outra.
begin;
select plan(16);

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('22600000-0000-4000-8000-0000000000a1', 'Cliente A 226 Ltda', 'Cliente A 226', 'pgtap-226-a'),
  ('22600000-0000-4000-8000-0000000000a2', 'Cliente B 226 Ltda', 'Cliente B 226', 'pgtap-226-b');
select gestor_private.apply_default_tenant_roles('22600000-0000-4000-8000-0000000000a1');
select gestor_private.apply_default_tenant_roles('22600000-0000-4000-8000-0000000000a2');
insert into auth.users (id, email) values
  ('22600000-0000-4000-8000-0000000000c3', 'dono.a.226@example.test'),
  ('22600000-0000-4000-8000-0000000000c4', 'dono.b.226@example.test');
insert into gestor.profiles (id, full_name)
select u.id, u.email from auth.users u where u.email like '%.226@example.test'
on conflict (id) do nothing;
insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('22600000-0000-4000-8000-0000000000e3', '22600000-0000-4000-8000-0000000000a1', '22600000-0000-4000-8000-0000000000c3'),
  ('22600000-0000-4000-8000-0000000000e4', '22600000-0000-4000-8000-0000000000a2', '22600000-0000-4000-8000-0000000000c4');
insert into gestor.membership_roles (membership_id, role_id)
select m.id, r.id
from (values
  ('22600000-0000-4000-8000-0000000000e3'::uuid, '22600000-0000-4000-8000-0000000000a1'::uuid),
  ('22600000-0000-4000-8000-0000000000e4'::uuid, '22600000-0000-4000-8000-0000000000a2'::uuid)
) as m(id, org)
join gestor.roles r on r.organization_id = m.org and r.code = 'OWNER';

create temporary table pgtap_226_out (step text, body jsonb) on commit drop;
grant all on pgtap_226_out to authenticated;

-- Dono de A grava a chave.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22600000-0000-4000-8000-0000000000c3","role":"authenticated"}', true);
insert into pgtap_226_out
select 'store', gestor.command_store_org_asaas_key(
  '{"organizationId":"22600000-0000-4000-8000-0000000000a1","apiKey":"pgtap-fake-asaas-key-226-000000000001"}');
insert into pgtap_226_out
select 'check', gestor.command_asaas_setup_check('{"organizationId":"22600000-0000-4000-8000-0000000000a1"}');

-- O servidor (Edge Function) registra o teste e o webhook.
reset role;
set local request.jwt.claims to '{"role":"service_role"}';
select is(gestor.asaas_org_setup_enabled(), false, 'configuração automática desligada por padrão');
select is(
  gestor.asaas_record_connection_test('22600000-0000-4000-8000-0000000000a1', true)->>'asaasConnectionStatus',
  'OK', 'teste de conexão registrado'
);
insert into pgtap_226_out
select 'webhook', gestor.asaas_record_webhook_registration(
  '22600000-0000-4000-8000-0000000000a1', 'wh_pgtap_226', 'pgtap-fake-webhook-token-226-' || repeat('0', 40));
select throws_ok(
  $$select gestor.asaas_record_webhook_registration('22600000-0000-4000-8000-0000000000a1', 'wh_pgtap_226', 'curto')$$,
  '22023', 'webhook token is invalid', 'token curto recusado sem ecoar o valor'
);
select is(
  gestor.asaas_credentials_for('22600000-0000-4000-8000-0000000000a1')->>'webhookToken',
  'pgtap-fake-webhook-token-226-' || repeat('0', 40),
  'token do webhook fica no Vault da organização (o webhook confere contra ele)'
);
select is(
  gestor.asaas_credentials_for('22600000-0000-4000-8000-0000000000a2'),
  null, 'outra organização sem chave não herda nada'
);
select is(
  (select count(*)::integer from vault.decrypted_secrets
   where name in ('gestor_asaas_api_key:22600000-0000-4000-8000-0000000000a1',
                  'gestor_asaas_webhook_token:22600000-0000-4000-8000-0000000000a1')),
  2, 'um segredo por credencial, com o nome da organização'
);

select ok(
  (select bool_and(position('pgtap-fake' in body::text) = 0) from pgtap_226_out),
  'nenhuma resposta devolve chave ou token'
);
select ok(
  not exists (
    select 1 from gestor.audit_logs
    where organization_id = '22600000-0000-4000-8000-0000000000a1'
      and concat_ws(' ', old_data::text, new_data::text, metadata::text) like '%pgtap-fake%'
  ),
  'auditoria sem chave nem token'
);
select ok(
  not exists (
    select 1 from gestor.organization_payment_settings s
    where s.organization_id = '22600000-0000-4000-8000-0000000000a1'
      and row_to_json(s)::text like '%pgtap-fake%'
  ),
  'tabela de configuração sem segredo'
);

-- Tela: dono de A vê o estado de A; dono de B não vê A.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22600000-0000-4000-8000-0000000000c3","role":"authenticated"}', true);
select is(
  (select asaas_connection_status || '/' || asaas_webhook_registered::text from gestor.app_org_asaas_setup
   where organization_id = '22600000-0000-4000-8000-0000000000a1'),
  'OK/true', 'dono de A vê conexão OK e webhook registrado'
);
select ok(
  (select position('pgtap-fake' in row_to_json(v)::text) = 0 and position('wh_pgtap' in row_to_json(v)::text) = 0
   from gestor.app_org_asaas_setup v where organization_id = '22600000-0000-4000-8000-0000000000a1'),
  'view da tela sem token nem id do webhook'
);
select set_config('request.jwt.claims', '{"sub":"22600000-0000-4000-8000-0000000000c4","role":"authenticated"}', true);
select is(
  (select count(*)::integer from gestor.app_org_asaas_setup
   where organization_id = '22600000-0000-4000-8000-0000000000a1'),
  0, 'dono de B não vê o estado do Asaas de A'
);

-- Trocar a chave zera o teste, o webhook e volta o gateway para MANUAL.
reset role;
update gestor.organization_payment_settings
set gateway = 'ASAAS', asaas_webhook_configured = true
where organization_id = '22600000-0000-4000-8000-0000000000a1';
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22600000-0000-4000-8000-0000000000c3","role":"authenticated"}', true);
select is(
  gestor.command_store_org_asaas_key(
    '{"organizationId":"22600000-0000-4000-8000-0000000000a1","apiKey":"pgtap-fake-asaas-key-226-000000000002"}')->>'asaasConnectionStatus',
  'UNTESTED', 'chave nova precisa de novo teste'
);
select is(
  (select asaas_webhook_configured from gestor.app_org_asaas_setup
   where organization_id = '22600000-0000-4000-8000-0000000000a1'),
  false, 'chave nova zera o webhook configurado'
);
select is(
  gestor.command_store_org_asaas_key(
    '{"organizationId":"22600000-0000-4000-8000-0000000000a1","apiKey":"pgtap-fake-asaas-key-226-000000000002"}')->>'gateway',
  'MANUAL', 'chave rotacionada volta para MANUAL até reconectar'
);
select is(
  gestor.command_store_org_asaas_key(
    '{"organizationId":"22600000-0000-4000-8000-0000000000a1","apiKey":"pgtap-fake-asaas-key-226-000000000002"}')->>'apiKeyStatus',
  'UNCHANGED', 'repetir a mesma chave é idempotente'
);

select * from finish();
rollback;
