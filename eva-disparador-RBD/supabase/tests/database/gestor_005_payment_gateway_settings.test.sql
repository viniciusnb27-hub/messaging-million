-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/005_payment_gateway_settings.test.sql
begin;
select plan(73);

-- Estrutura ----------------------------------------------------------------

select has_table('gestor', 'organization_payment_settings', 'payment settings table exists');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.organization_payment_settings'::regclass), 'RLS active on payment settings');
select policies_are(
  'gestor',
  'organization_payment_settings',
  array['organization_payment_settings_member_read'],
  'payment settings only expose a member read policy'
);
select has_view('gestor', 'app_payment_settings', 'payment settings view exists');
select is(
  (
    select array_agg(column_name::text order by ordinal_position)
    from information_schema.columns
    where table_schema = 'gestor'
      and table_name = 'app_payment_settings'
  ),
  array[
    'organization_id',
    'gateway',
    'asaas_environment',
    'asaas_key_configured',
    'asaas_webhook_configured',
    'updated_at'
  ],
  'payment settings view exposes only non-secret columns'
);
select has_function('gestor', 'command_set_payment_gateway', array['jsonb'], 'set gateway command exists');
select has_function('gestor', 'command_store_asaas_credentials', array['jsonb'], 'store credentials command exists');
select has_function('gestor_private', 'payment_gateway_for', array['uuid'], 'gateway lookup exists');
select has_function('gestor_private', 'asaas_credentials_for', array['uuid'], 'credentials lookup exists');
select has_function('gestor_private', 'mark_asaas_webhook_configured', array['uuid'], 'webhook marker exists');

-- Privilégios ----------------------------------------------------------------

select ok(
  not has_function_privilege('authenticated', 'gestor_private.asaas_credentials_for(uuid)', 'execute')
  and not has_function_privilege('anon', 'gestor_private.asaas_credentials_for(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.payment_gateway_for(uuid)', 'execute')
  and not has_function_privilege('anon', 'gestor_private.payment_gateway_for(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.mark_asaas_webhook_configured(uuid)', 'execute')
  and not has_function_privilege('anon', 'gestor_private.mark_asaas_webhook_configured(uuid)', 'execute'),
  'backend payment functions are not executable by anon or authenticated'
);
select ok(
  has_function_privilege('service_role', 'gestor_private.asaas_credentials_for(uuid)', 'execute')
  and has_function_privilege('service_role', 'gestor_private.payment_gateway_for(uuid)', 'execute')
  and has_function_privilege('service_role', 'gestor_private.mark_asaas_webhook_configured(uuid)', 'execute'),
  'service_role executes backend payment functions'
);
select has_function('gestor', 'payment_gateway_for', array['uuid'], 'public gateway lookup wrapper exists');
select has_function('gestor', 'asaas_credentials_for', array['uuid'], 'public credentials wrapper exists');
select has_function('gestor', 'mark_asaas_webhook_configured', array['uuid'], 'public webhook marker wrapper exists');
select ok(
  not has_function_privilege('authenticated', 'gestor.asaas_credentials_for(uuid)', 'execute')
  and not has_function_privilege('anon', 'gestor.asaas_credentials_for(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.payment_gateway_for(uuid)', 'execute')
  and not has_function_privilege('anon', 'gestor.payment_gateway_for(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.mark_asaas_webhook_configured(uuid)', 'execute')
  and not has_function_privilege('anon', 'gestor.mark_asaas_webhook_configured(uuid)', 'execute'),
  'public backend wrappers are not executable by anon or authenticated'
);
select ok(
  has_function_privilege('service_role', 'gestor.asaas_credentials_for(uuid)', 'execute')
  and has_function_privilege('service_role', 'gestor.payment_gateway_for(uuid)', 'execute')
  and has_function_privilege('service_role', 'gestor.mark_asaas_webhook_configured(uuid)', 'execute'),
  'service_role executes public backend wrappers'
);
select ok(
  not has_function_privilege('anon', 'gestor.command_set_payment_gateway(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_store_asaas_credentials(jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.command_store_asaas_credentials(jsonb)', 'execute'),
  'anon cannot execute payment commands; storing credentials is server-only'
);
select ok(
  not has_function_privilege('authenticated', 'gestor_private.store_vault_secret(text, text, text)', 'execute')
  and not has_function_privilege('service_role', 'gestor_private.store_vault_secret(text, text, text)', 'execute'),
  'vault write helper is internal'
);
select ok(
  not has_table_privilege('authenticated', 'gestor.organization_payment_settings', 'insert')
  and not has_table_privilege('authenticated', 'gestor.organization_payment_settings', 'update')
  and not has_table_privilege('authenticated', 'gestor.organization_payment_settings', 'delete')
  and not has_table_privilege('anon', 'gestor.organization_payment_settings', 'select'),
  'payment settings are written only through commands'
);

-- Fixtures -------------------------------------------------------------------

insert into auth.users (id, email, raw_user_meta_data) values
  ('7a000000-0000-4000-8000-000000000001', 'gateway-admin@pgtap.test', '{"full_name":"Gateway Admin"}'),
  ('7a000000-0000-4000-8000-000000000002', 'gateway-seller@pgtap.test', '{"full_name":"Gateway Seller"}'),
  ('7a000000-0000-4000-8000-000000000003', 'gateway-other@pgtap.test', '{"full_name":"Other Admin"}');

insert into gestor.profiles (id, full_name)
select id, raw_user_meta_data->>'full_name'
from auth.users
where id in (
  '7a000000-0000-4000-8000-000000000001',
  '7a000000-0000-4000-8000-000000000002',
  '7a000000-0000-4000-8000-000000000003'
)
on conflict (id) do nothing;

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('7b000000-0000-4000-8000-00000000000a', 'Parceiro Gateway A Ltda', 'Parceiro A', 'pgtap-gateway-a'),
  ('7b000000-0000-4000-8000-00000000000b', 'Parceiro Gateway B Ltda', 'Parceiro B', 'pgtap-gateway-b');

insert into gestor.roles (id, organization_id, code, name) values
  ('7c000000-0000-4000-8000-0000000000a1', '7b000000-0000-4000-8000-00000000000a', 'PGTAP_ADMIN', 'Admin'),
  ('7c000000-0000-4000-8000-0000000000a2', '7b000000-0000-4000-8000-00000000000a', 'PGTAP_SELLER', 'Seller'),
  ('7c000000-0000-4000-8000-0000000000b1', '7b000000-0000-4000-8000-00000000000b', 'PGTAP_ADMIN', 'Admin');

insert into gestor.permissions (code, description) values
  ('integrations.write', 'Administrar integrações'),
  ('customers.read', 'Consultar clientes e famílias')
on conflict (code) do nothing;

insert into gestor.role_permissions (role_id, permission_id)
select r.role_id, p.id
from (values
  ('7c000000-0000-4000-8000-0000000000a1'::uuid, 'integrations.write'),
  ('7c000000-0000-4000-8000-0000000000a2'::uuid, 'customers.read'),
  ('7c000000-0000-4000-8000-0000000000b1'::uuid, 'integrations.write')
) as r(role_id, code)
join gestor.permissions p on p.code = r.code;

insert into gestor.organization_memberships (id, organization_id, profile_id, status) values
  ('7d000000-0000-4000-8000-000000000001', '7b000000-0000-4000-8000-00000000000a', '7a000000-0000-4000-8000-000000000001', 'ACTIVE'),
  ('7d000000-0000-4000-8000-000000000002', '7b000000-0000-4000-8000-00000000000a', '7a000000-0000-4000-8000-000000000002', 'ACTIVE'),
  ('7d000000-0000-4000-8000-000000000003', '7b000000-0000-4000-8000-00000000000b', '7a000000-0000-4000-8000-000000000003', 'ACTIVE');

insert into gestor.membership_roles (membership_id, role_id) values
  ('7d000000-0000-4000-8000-000000000001', '7c000000-0000-4000-8000-0000000000a1'),
  ('7d000000-0000-4000-8000-000000000002', '7c000000-0000-4000-8000-0000000000a2'),
  ('7d000000-0000-4000-8000-000000000003', '7c000000-0000-4000-8000-0000000000b1');

-- Provedor de integração --------------------------------------------------------

select lives_ok(
  $$insert into gestor.integration_connections (organization_id, provider, mode)
    values ('7b000000-0000-4000-8000-00000000000a', 'ASAAS', 'SANDBOX')$$,
  'integration provider accepts ASAAS'
);
select throws_ok(
  $$insert into gestor.integration_connections (organization_id, provider, mode)
    values ('7b000000-0000-4000-8000-00000000000a', 'STRIPE', 'SANDBOX')$$,
  '23514',
  null,
  'integration provider still rejects unknown providers'
);

-- Administrador do parceiro A ---------------------------------------------------

set local role authenticated;
select set_config(
  'request.jwt.claims',
  '{"sub":"7a000000-0000-4000-8000-000000000001","role":"authenticated"}',
  true
);

select is(
  (select gateway from gestor.app_payment_settings where organization_id = '7b000000-0000-4000-8000-00000000000a'),
  'MANUAL',
  'organization without settings row reads as MANUAL'
);

select is(
  gestor.command_set_payment_gateway(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","gateway":"ASAAS","asaasEnvironment":"SANDBOX"}'
  ) - 'previousGateway',
  jsonb_build_object(
    'organizationId', '7b000000-0000-4000-8000-00000000000a',
    'gateway', 'ASAAS',
    'asaasEnvironment', 'SANDBOX',
    'asaasKeyConfigured', false,
    'asaasWebhookConfigured', false,
    'changed', true
  ),
  'administrator switches the gateway to ASAAS'
);
select is(
  (select gateway from gestor.app_payment_settings where organization_id = '7b000000-0000-4000-8000-00000000000a'),
  'ASAAS',
  'view reflects the chosen gateway'
);
select is(
  gestor.command_set_payment_gateway(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","gateway":"ASAAS","asaasEnvironment":"SANDBOX"}'
  )->>'changed',
  'false',
  'repeating the same gateway is a no-op'
);
select is(
  gestor.command_set_payment_gateway(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","gateway":"ASAAS","idempotencyKey":"pgtap-gateway-0001"}'
  ),
  gestor.command_set_payment_gateway(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","gateway":"ASAAS","idempotencyKey":"pgtap-gateway-0001"}'
  ),
  'idempotency key replays the same response'
);
select throws_ok(
  $$select gestor.command_set_payment_gateway(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","gateway":"MANUAL","idempotencyKey":"pgtap-gateway-0001"}'
  )$$,
  'P0001',
  'idempotency key reused with a different request',
  'idempotency key cannot be reused with another request'
);
select throws_ok(
  $$select gestor.command_set_payment_gateway(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","gateway":"STRIPE"}'
  )$$,
  '22023',
  'gateway must be ASAAS or MANUAL',
  'unknown gateway is rejected'
);
select throws_ok(
  $$select gestor.command_set_payment_gateway(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","gateway":"ASAAS","asaasEnvironment":"LIVE"}'
  )$$,
  '22023',
  'asaasEnvironment must be SANDBOX or PRODUCTION',
  'unknown Asaas environment is rejected'
);
select throws_ok(
  $$select gestor.command_set_payment_gateway('{"organizationId":"not-a-uuid","gateway":"ASAAS"}')$$,
  '22023',
  'organizationId must be a uuid',
  'invalid organization id is rejected'
);

-- O comando antigo é só do servidor (20261106151020); o navegador usa command_store_org_asaas_key.
reset role;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

select is(
  gestor.command_store_asaas_credentials(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","apiKey":"pgtap-fake-asaas-key-000000000000000001","webhookToken":"pgtap-fake-webhook-token-0001"}'
  ),
  jsonb_build_object(
    'organizationId', '7b000000-0000-4000-8000-00000000000a',
    'gateway', 'ASAAS',
    'asaasEnvironment', 'SANDBOX',
    'asaasKeyConfigured', true,
    'asaasWebhookConfigured', false,
    'apiKeyStatus', 'CREATED',
    'webhookTokenStatus', 'CREATED'
  ),
  'storing credentials never returns the secrets'
);
select is(
  gestor.command_store_asaas_credentials(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","apiKey":"pgtap-fake-asaas-key-000000000000000001"}'
  )->>'apiKeyStatus',
  'UNCHANGED',
  'storing the same key again is a no-op'
);
select throws_ok(
  $$select gestor.command_store_asaas_credentials(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","apiKey":"short-key"}'
  )$$,
  '22023',
  'apiKey is invalid',
  'invalid key is rejected without echoing it'
);
select throws_ok(
  $$select gestor.command_store_asaas_credentials(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","apiKey":"pgtap-fake-asaas-key-000000000000000001","webhookToken":"tiny"}'
  )$$,
  '22023',
  'webhookToken is invalid',
  'invalid webhook token is rejected without echoing it'
);
select throws_ok(
  $$select gestor.command_store_asaas_credentials('{"organizationId":"7b000000-0000-4000-8000-00000000000a"}')$$,
  '22023',
  'apiKey is required',
  'missing key is rejected'
);

reset role;
set local role authenticated;
select set_config(
  'request.jwt.claims',
  '{"sub":"7a000000-0000-4000-8000-000000000001","role":"authenticated"}',
  true
);

select results_eq(
  $$select asaas_key_configured, asaas_webhook_configured
    from gestor.app_payment_settings
    where organization_id = '7b000000-0000-4000-8000-00000000000a'$$,
  $$values (true, false)$$,
  'view shows key configured and webhook pending'
);
select ok(
  not exists (
    select 1
    from gestor.app_payment_settings v
    where to_jsonb(v)::text like '%pgtap-fake%'
  ),
  'view never returns the key or the token'
);
select ok(
  not exists (
    select 1
    from gestor.organization_payment_settings s
    where to_jsonb(s)::text like '%pgtap-fake%'
  ),
  'settings table never stores the key or the token'
);
select throws_ok(
  $$update gestor.organization_payment_settings set gateway = 'MANUAL'
    where organization_id = '7b000000-0000-4000-8000-00000000000a'$$,
  '42501',
  null,
  'administrator cannot update settings directly'
);
select throws_ok(
  $$insert into gestor.organization_payment_settings (organization_id, gateway)
    values ('7b000000-0000-4000-8000-00000000000b', 'ASAAS')$$,
  '42501',
  null,
  'administrator cannot insert settings directly'
);
select throws_ok(
  $$select gestor_private.asaas_credentials_for('7b000000-0000-4000-8000-00000000000a')$$,
  '42501',
  null,
  'administrator cannot read credentials'
);
select throws_ok(
  $$select gestor_private.payment_gateway_for('7b000000-0000-4000-8000-00000000000a')$$,
  '42501',
  null,
  'administrator cannot call the backend gateway lookup'
);
select throws_ok(
  $$select gestor_private.mark_asaas_webhook_configured('7b000000-0000-4000-8000-00000000000a')$$,
  '42501',
  null,
  'administrator cannot mark the webhook as configured'
);
select throws_ok(
  $$select decrypted_secret from vault.decrypted_secrets$$,
  '42501',
  null,
  'administrator cannot read the vault'
);
select throws_ok(
  $$select gestor.asaas_credentials_for('7b000000-0000-4000-8000-00000000000a')$$,
  '42501',
  null,
  'administrator cannot read credentials through the public wrapper'
);
select throws_ok(
  $$select gestor.payment_gateway_for('7b000000-0000-4000-8000-00000000000a')$$,
  '42501',
  null,
  'administrator cannot call the public gateway wrapper'
);
select throws_ok(
  $$select gestor.mark_asaas_webhook_configured('7b000000-0000-4000-8000-00000000000a')$$,
  '42501',
  null,
  'administrator cannot call the public webhook wrapper'
);

-- Membro sem permissão no parceiro A ---------------------------------------------

select set_config(
  'request.jwt.claims',
  '{"sub":"7a000000-0000-4000-8000-000000000002","role":"authenticated"}',
  true
);

select is(
  (select gateway from gestor.app_payment_settings where organization_id = '7b000000-0000-4000-8000-00000000000a'),
  'ASAAS',
  'member reads the gateway of the organization'
);
select throws_ok(
  $$select gestor.command_set_payment_gateway(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","gateway":"MANUAL"}'
  )$$,
  '42501',
  'Payment settings permission required',
  'member without integrations.write cannot switch gateway'
);
select throws_ok(
  $$select gestor.command_store_asaas_credentials(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","apiKey":"pgtap-fake-asaas-key-000000000000000009"}'
  )$$,
  '42501',
  null,
  'member without integrations.write cannot store credentials'
);

-- Administrador de outro parceiro (B) ------------------------------------------

select set_config(
  'request.jwt.claims',
  '{"sub":"7a000000-0000-4000-8000-000000000003","role":"authenticated"}',
  true
);

select is(
  (
    select count(*)::integer
    from gestor.app_payment_settings
    where organization_id = '7b000000-0000-4000-8000-00000000000a'
  ) + (
    select count(*)::integer
    from gestor.organization_payment_settings
    where organization_id = '7b000000-0000-4000-8000-00000000000a'
  ),
  0,
  'administrator of another organization cannot read settings'
);
select throws_ok(
  $$select gestor.command_set_payment_gateway(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","gateway":"MANUAL"}'
  )$$,
  '42501',
  'Payment settings permission required',
  'administrator of another organization cannot switch gateway'
);
select throws_ok(
  $$select gestor.command_store_asaas_credentials(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","apiKey":"pgtap-fake-asaas-key-000000000000000009"}'
  )$$,
  '42501',
  null,
  'administrator of another organization cannot store credentials'
);

-- Anônimo ------------------------------------------------------------------------

reset role;
set local role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);

select throws_ok(
  $$select gestor.command_set_payment_gateway(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","gateway":"MANUAL"}'
  )$$,
  '42501',
  null,
  'anon cannot call payment commands'
);
select throws_ok(
  $$select gestor.asaas_credentials_for('7b000000-0000-4000-8000-00000000000a')$$,
  '42501',
  null,
  'anon cannot read credentials through the public wrapper'
);
select throws_ok(
  $$select gestor.mark_asaas_webhook_configured('7b000000-0000-4000-8000-00000000000a')$$,
  '42501',
  null,
  'anon cannot call the public webhook wrapper'
);

-- Backend (service_role) ---------------------------------------------------------

reset role;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

select is(
  gestor_private.payment_gateway_for('7b000000-0000-4000-8000-00000000000a'),
  '{"gateway":"ASAAS","asaasEnvironment":"SANDBOX","asaasKeyConfigured":true}'::jsonb,
  'service_role reads the gateway of the organization'
);
select is(
  gestor_private.payment_gateway_for('7b000000-0000-4000-8000-00000000000b'),
  '{"gateway":"MANUAL","asaasEnvironment":"SANDBOX","asaasKeyConfigured":false}'::jsonb,
  'organization without settings falls back to MANUAL'
);
select is(
  gestor_private.asaas_credentials_for('7b000000-0000-4000-8000-00000000000a'),
  jsonb_build_object(
    'apiKey', 'pgtap-fake-asaas-key-000000000000000001',
    'webhookToken', 'pgtap-fake-webhook-token-0001',
    'environment', 'SANDBOX'
  ),
  'service_role reads credentials from the vault'
);
select is(
  gestor_private.asaas_credentials_for('7b000000-0000-4000-8000-00000000000b'),
  null::jsonb,
  'credentials are null when the organization has no key in the vault'
);
select is(
  gestor.command_store_asaas_credentials(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","apiKey":"pgtap-fake-asaas-key-000000000000000002"}'
  )->>'apiKeyStatus',
  'ROTATED',
  'service_role rotates the key'
);
select is(
  gestor_private.asaas_credentials_for('7b000000-0000-4000-8000-00000000000a')->>'apiKey',
  'pgtap-fake-asaas-key-000000000000000002',
  'rotated key is returned to the backend'
);
select is(
  gestor.asaas_credentials_for('7b000000-0000-4000-8000-00000000000a'),
  gestor_private.asaas_credentials_for('7b000000-0000-4000-8000-00000000000a'),
  'public credentials wrapper matches the app function for service_role'
);
select is(
  gestor.payment_gateway_for('7b000000-0000-4000-8000-00000000000a'),
  gestor_private.payment_gateway_for('7b000000-0000-4000-8000-00000000000a'),
  'public gateway wrapper matches the app function for service_role'
);
select lives_ok(
  $$select gestor.mark_asaas_webhook_configured('7b000000-0000-4000-8000-00000000000a')$$,
  'webhook marks itself as configured through the public wrapper'
);
select is(
  (
    select asaas_webhook_configured
    from gestor.organization_payment_settings
    where organization_id = '7b000000-0000-4000-8000-00000000000a'
  ),
  true,
  'webhook flag is set by the webhook marker'
);
select lives_ok(
  $$select gestor_private.mark_asaas_webhook_configured('7b000000-0000-4000-8000-00000000000a')$$,
  'webhook marker is idempotent'
);
select is(
  gestor.command_set_payment_gateway(
    '{"organizationId":"7b000000-0000-4000-8000-00000000000a","gateway":"ASAAS","asaasEnvironment":"PRODUCTION"}'
  )->>'asaasWebhookConfigured',
  'true',
  'webhook flag is kept when the environment changes'
);

-- Vault e auditoria (como dono) -------------------------------------------------

reset role;

select is(
  (
    select count(*)::integer
    from vault.secrets
    where name in (
      'gestor_asaas_api_key:7b000000-0000-4000-8000-00000000000a',
      'gestor_asaas_webhook_token:7b000000-0000-4000-8000-00000000000a'
    )
  ),
  2,
  'one vault secret per credential after rotation'
);
select ok(
  exists (
    select 1
    from gestor.audit_logs
    where organization_id = '7b000000-0000-4000-8000-00000000000a'
      and table_name = 'organization_payment_settings'
      and operation = 'STATE_TRANSITION'
      and metadata->>'action' = 'ASAAS_ORG_KEY_STORED'
  ),
  'credential storage is audited'
);
select ok(
  not exists (
    select 1
    from gestor.audit_logs
    where organization_id = '7b000000-0000-4000-8000-00000000000a'
      and concat_ws(' ', old_data::text, new_data::text, metadata::text) like '%pgtap-fake%'
  ),
  'audit never contains the key or the token'
);
select ok(
  not exists (
    select 1
    from gestor.idempotency_keys
    where response_body::text like '%pgtap-fake%'
  ),
  'idempotency store never contains the key or the token'
);

select * from finish();
rollback;
