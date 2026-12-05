-- Trem GestorFlow multi-cliente (eva_trem_gf_20261103), frente gf-cobranca, parte 2:
-- cada cliente cobra os devedores dele com a própria conta Asaas.
--
-- Já existia (20261023144200): chave e token do webhook no Vault por organização
-- (gestor_asaas_api_key:<org>, gestor_asaas_webhook_token:<org>), o webhook
-- gestor-asaas-webhook que confere o header asaas-access-token contra o token do
-- Vault da organização, e command_store_asaas_credentials (integrations.write).
-- Esta migration acrescenta:
--   * command_store_org_asaas_key: só o OWNER da organização ou o admin da plataforma
--     grava a chave; nada volta para o navegador;
--   * command_asaas_setup_check: a Edge Function gestor-asaas-org-setup confirma, com o
--     JWT do usuário, que ele pode testar a conexão e registrar o webhook;
--   * funções de serviço para registrar o resultado do teste (sandbox) e o webhook
--     criado no Asaas com token gerado no servidor (vai direto para o Vault);
--   * colunas de status (sem segredo) na configuração e na view da tela;
--   * command_store_asaas_credentials deixa de ser chamado pelo navegador (só service_role)
--     e passa pelo mesmo caminho: trocar a chave nunca deixa teste ou webhook antigos valendo.
-- As chamadas ao Asaas ficam atrás da flag eva.gestor_asaas_org_setup (nasce OFF).
-- dono: Ederson (Diretoria Yatta) liga e desliga eva.gestor_asaas_org_setup.
-- padrao-eva: nome-livre schema gestor segue o padrão do GestorFlow (gestor.command_*, gestor_private.*)
-- SECURITY DEFINER (justificativa): o Vault e organization_payment_settings não têm
-- escrita para authenticated; os comandos checam OWNER da organização ou
-- PLATFORM_OWNER/ADMIN antes; as funções que tocam no token só têm EXECUTE para
-- service_role e nunca devolvem o segredo.
set search_path = gestor, gestor_private, extensions;

begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.gestor_asaas_org_setup', false)
on conflict (flag_key) do nothing;

alter table gestor.organization_payment_settings
  add column if not exists asaas_connection_status text not null default 'UNTESTED',
  add column if not exists asaas_connection_tested_at timestamptz,
  add column if not exists asaas_connection_error_code text,
  add column if not exists asaas_webhook_id text,
  add column if not exists asaas_webhook_registered_at timestamptz;

alter table gestor.organization_payment_settings
  drop constraint if exists organization_payment_settings_connection_status_check;
alter table gestor.organization_payment_settings
  add constraint organization_payment_settings_connection_status_check
  check (asaas_connection_status in ('UNTESTED', 'OK', 'FAILED'));
alter table gestor.organization_payment_settings
  drop constraint if exists organization_payment_settings_connection_error_check;
alter table gestor.organization_payment_settings
  add constraint organization_payment_settings_connection_error_check
  check (asaas_connection_error_code is null or asaas_connection_error_code ~ '^[a-z0-9_]{1,80}$');
alter table gestor.organization_payment_settings
  drop constraint if exists organization_payment_settings_webhook_id_check;
alter table gestor.organization_payment_settings
  add constraint organization_payment_settings_webhook_id_check
  check (asaas_webhook_id is null or asaas_webhook_id ~ '^[A-Za-z0-9_-]{1,100}$');

-- View própria da configuração automática (app_payment_settings fica como está).
-- Sem segredo: nem o id do webhook sai, só se ele existe.
create or replace view gestor.app_org_asaas_setup
with (security_invoker = true)
as
select
  o.id as organization_id,
  coalesce(s.asaas_environment, 'SANDBOX') as asaas_environment,
  coalesce(s.asaas_key_configured, false) as asaas_key_configured,
  coalesce(s.asaas_connection_status, 'UNTESTED') as asaas_connection_status,
  s.asaas_connection_tested_at,
  s.asaas_connection_error_code,
  s.asaas_webhook_registered_at is not null as asaas_webhook_registered,
  s.asaas_webhook_registered_at,
  coalesce(s.asaas_webhook_configured, false) as asaas_webhook_configured
from gestor.organizations o
left join gestor.organization_payment_settings s on s.organization_id = o.id;

revoke all on gestor.app_org_asaas_setup from public, anon;
grant select on gestor.app_org_asaas_setup to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Quem pode: OWNER ativo da organização ou PLATFORM_OWNER/ADMIN (ou o servidor).
-- ---------------------------------------------------------------------------
create or replace function gestor_private.can_manage_org_asaas(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
  select coalesce(auth.role(), '') = 'service_role'
    or gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN'])
    or exists (
      select 1
      from gestor.organization_memberships m
      join gestor.membership_roles mr on mr.membership_id = m.id
      join gestor.roles r on r.id = mr.role_id
      where m.organization_id = target_organization_id
        and m.profile_id = auth.uid()
        and m.status = 'ACTIVE'
        and r.organization_id = target_organization_id
        and r.code = 'OWNER'
    ) and gestor_private.registry_tenant_open(target_organization_id);
$$;

create or replace function gestor_private.assert_can_manage_org_asaas(target_organization_id uuid)
returns void
language plpgsql
stable
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
begin
  if not gestor_private.can_manage_org_asaas(target_organization_id) then
    raise exception 'Organization owner or platform admin required' using errcode = '42501';
  end if;
  if not exists (select 1 from gestor.organizations where id = target_organization_id) then
    raise exception 'organization not found' using errcode = 'P0002';
  end if;
end;
$$;

-- input: {organizationId, apiKey, webhookToken?}. Grava no Vault; resposta e auditoria
-- sem o valor. webhookToken opcional mantém o cadastro manual do webhook (a tela antiga);
-- o caminho automático gera o token no servidor (asaas_record_webhook_registration).
-- Trocar a chave zera o teste de conexão e o webhook, e uma chave rotacionada volta o gateway
-- para MANUAL: ninguém emite por uma conta sem webhook até reconectar.
create or replace function gestor.command_store_org_asaas_key(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := gestor_private.payment_settings_organization(input);
  v_api_key text := btrim(input->>'apiKey');
  v_webhook_token text := nullif(btrim(input->>'webhookToken'), '');
  v_status text;
  v_token_status text := 'UNCHANGED';
  v_row gestor.organization_payment_settings%rowtype;
begin
  perform gestor_private.assert_can_manage_org_asaas(target_org_id);

  -- As mensagens de erro nunca incluem o valor recebido.
  if v_api_key is null or v_api_key = '' then
    raise exception 'apiKey is required' using errcode = '22023';
  end if;
  if length(v_api_key) < 20 or length(v_api_key) > 1024 or v_api_key ~ '\s' then
    raise exception 'apiKey is invalid' using errcode = '22023';
  end if;
  if v_webhook_token is not null
     and (length(v_webhook_token) < 16 or length(v_webhook_token) > 255 or v_webhook_token ~ '\s') then
    raise exception 'webhookToken is invalid' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('payment_settings:' || target_org_id::text, 0));

  v_status := gestor_private.store_vault_secret(
    'gestor_asaas_api_key:' || target_org_id::text,
    v_api_key,
    'GestorFlow: chave da API do Asaas do cliente'
  );
  if v_webhook_token is not null then
    v_token_status := gestor_private.store_vault_secret(
      'gestor_asaas_webhook_token:' || target_org_id::text,
      v_webhook_token,
      'GestorFlow: token do webhook do Asaas do cliente'
    );
  end if;

  insert into gestor.organization_payment_settings (
    organization_id, gateway, asaas_key_configured, updated_by
  )
  values (target_org_id, 'MANUAL', true, auth.uid())
  on conflict (organization_id) do update
  set asaas_key_configured = true,
      asaas_connection_status = case when v_status = 'UNCHANGED'
                                     then gestor.organization_payment_settings.asaas_connection_status
                                     else 'UNTESTED' end,
      asaas_connection_error_code = case when v_status = 'UNCHANGED'
                                         then gestor.organization_payment_settings.asaas_connection_error_code end,
      -- Chave nova pode ser outra conta Asaas: o webhook da conta antiga não vale mais.
      asaas_webhook_id = case when v_status = 'UNCHANGED'
                              then gestor.organization_payment_settings.asaas_webhook_id end,
      asaas_webhook_registered_at = case when v_status = 'UNCHANGED'
                                         then gestor.organization_payment_settings.asaas_webhook_registered_at end,
      asaas_webhook_configured = v_status = 'UNCHANGED'
                                 and gestor.organization_payment_settings.asaas_webhook_configured,
      gateway = case when v_status = 'ROTATED' then 'MANUAL'
                     else gestor.organization_payment_settings.gateway end,
      updated_by = excluded.updated_by
  where not gestor.organization_payment_settings.asaas_key_configured
     or v_status <> 'UNCHANGED';

  if v_status <> 'UNCHANGED' or v_token_status <> 'UNCHANGED' then
    insert into gestor.audit_logs (
      organization_id, actor_profile_id, source, table_name, record_id, operation, metadata
    )
    values (
      target_org_id, auth.uid(), 'COMMAND', 'organization_payment_settings',
      target_org_id::text, 'STATE_TRANSITION',
      jsonb_build_object('action', 'ASAAS_ORG_KEY_STORED', 'apiKey', v_status,
        'webhookToken', v_token_status)
    );
  end if;

  select * into v_row from gestor.organization_payment_settings where organization_id = target_org_id;

  return jsonb_build_object(
    'organizationId', target_org_id,
    'gateway', v_row.gateway,
    'asaasEnvironment', v_row.asaas_environment,
    'asaasKeyConfigured', v_row.asaas_key_configured,
    'asaasWebhookConfigured', v_row.asaas_webhook_configured,
    'asaasConnectionStatus', v_row.asaas_connection_status,
    'apiKeyStatus', v_status,
    'webhookTokenStatus', v_token_status
  );
end;
$$;

-- Comando antigo (integrations.write): sem EXECUTE para authenticated, só service_role, e
-- com as mesmas regras do comando novo.
create or replace function gestor.command_store_asaas_credentials(input jsonb)
returns jsonb
language sql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
  select gestor.command_store_org_asaas_key(input) - 'asaasConnectionStatus';
$$;

-- input: {organizationId}. Chamado pela Edge Function com o JWT do usuário.
create or replace function gestor.command_asaas_setup_check(input jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := gestor_private.payment_settings_organization(input);
  v_row gestor.organization_payment_settings%rowtype;
begin
  perform gestor_private.assert_can_manage_org_asaas(target_org_id);
  select * into v_row from gestor.organization_payment_settings where organization_id = target_org_id;
  return jsonb_build_object(
    'organizationId', target_org_id,
    'allowed', true,
    'instanceOpen', gestor_private.registry_tenant_open(target_org_id),
    'asaasEnvironment', coalesce(v_row.asaas_environment, 'SANDBOX'),
    'asaasKeyConfigured', coalesce(v_row.asaas_key_configured, false),
    'asaasConnectionStatus', coalesce(v_row.asaas_connection_status, 'UNTESTED'),
    'asaasWebhookId', v_row.asaas_webhook_id
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- Serviço (somente service_role)
-- ---------------------------------------------------------------------------
create or replace function gestor.asaas_org_setup_enabled()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.eva_flag_enabled_anywhere('eva.gestor_asaas_org_setup');
$$;

create or replace function gestor.asaas_record_connection_test(
  target_organization_id uuid,
  target_ok boolean,
  target_error_code text default null
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_code text := case when target_ok then null
                      when coalesce(target_error_code, '') ~ '^[a-z0-9_]{1,80}$' then target_error_code
                      else 'connection_failed' end;
begin
  if not exists (select 1 from gestor.organizations where id = target_organization_id) then
    raise exception 'organization not found' using errcode = 'P0002';
  end if;
  insert into gestor.organization_payment_settings (
    organization_id, gateway, asaas_connection_status, asaas_connection_tested_at, asaas_connection_error_code
  ) values (
    target_organization_id, 'MANUAL', case when target_ok then 'OK' else 'FAILED' end,
    timezone('utc', now()), v_code
  )
  on conflict (organization_id) do update
  set asaas_connection_status = excluded.asaas_connection_status,
      asaas_connection_tested_at = excluded.asaas_connection_tested_at,
      asaas_connection_error_code = excluded.asaas_connection_error_code;
  return jsonb_build_object('organizationId', target_organization_id,
    'asaasConnectionStatus', case when target_ok then 'OK' else 'FAILED' end, 'errorCode', v_code);
end;
$$;

-- Guarda o token gerado no servidor (Vault) e o id do webhook criado no Asaas.
-- A resposta nunca leva o token.
create or replace function gestor.asaas_record_webhook_registration(
  target_organization_id uuid,
  target_webhook_id text,
  target_webhook_token text
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_token_status text;
begin
  if not exists (select 1 from gestor.organizations where id = target_organization_id) then
    raise exception 'organization not found' using errcode = 'P0002';
  end if;
  if coalesce(target_webhook_id, '') !~ '^[A-Za-z0-9_-]{1,100}$' then
    raise exception 'webhook id is invalid' using errcode = '22023';
  end if;
  if target_webhook_token is null or length(target_webhook_token) < 32
     or length(target_webhook_token) > 255 or target_webhook_token ~ '\s' then
    raise exception 'webhook token is invalid' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('payment_settings:' || target_organization_id::text, 0));

  v_token_status := gestor_private.store_vault_secret(
    'gestor_asaas_webhook_token:' || target_organization_id::text,
    target_webhook_token,
    'GestorFlow: token do webhook do Asaas do cliente (gerado no servidor)'
  );

  insert into gestor.organization_payment_settings (
    organization_id, gateway, asaas_webhook_id, asaas_webhook_registered_at
  ) values (target_organization_id, 'MANUAL', target_webhook_id, timezone('utc', now()))
  on conflict (organization_id) do update
  set asaas_webhook_id = excluded.asaas_webhook_id,
      asaas_webhook_registered_at = excluded.asaas_webhook_registered_at;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, source, table_name, record_id, operation, metadata
  ) values (
    target_organization_id, null, 'COMMAND', 'organization_payment_settings',
    target_organization_id::text, 'STATE_TRANSITION',
    jsonb_build_object('action', 'ASAAS_ORG_WEBHOOK_REGISTERED', 'webhookToken', v_token_status)
  );

  return jsonb_build_object('organizationId', target_organization_id,
    'asaasWebhookRegistered', true, 'webhookTokenStatus', v_token_status);
end;
$$;

-- ---------------------------------------------------------------------------
-- Privilégios
-- ---------------------------------------------------------------------------
revoke all on function gestor_private.can_manage_org_asaas(uuid) from public, anon, authenticated;
revoke all on function gestor_private.assert_can_manage_org_asaas(uuid) from public, anon, authenticated;
revoke all on function gestor.command_store_org_asaas_key(jsonb) from public, anon;
revoke all on function gestor.command_store_asaas_credentials(jsonb) from public, anon, authenticated;
revoke all on function gestor.command_asaas_setup_check(jsonb) from public, anon;
revoke all on function gestor.asaas_org_setup_enabled() from public, anon, authenticated;
revoke all on function gestor.asaas_record_connection_test(uuid, boolean, text) from public, anon, authenticated;
revoke all on function gestor.asaas_record_webhook_registration(uuid, text, text) from public, anon, authenticated;

grant execute on function gestor_private.can_manage_org_asaas(uuid) to authenticated, service_role;
grant execute on function gestor_private.assert_can_manage_org_asaas(uuid) to authenticated, service_role;
grant execute on function gestor.command_store_org_asaas_key(jsonb) to authenticated, service_role;
grant execute on function gestor.command_store_asaas_credentials(jsonb) to service_role;
grant execute on function gestor.command_asaas_setup_check(jsonb) to authenticated, service_role;
grant execute on function gestor.asaas_org_setup_enabled() to service_role;
grant execute on function gestor.asaas_record_connection_test(uuid, boolean, text) to service_role;
grant execute on function gestor.asaas_record_webhook_registration(uuid, text, text) to service_role;

commit;

reset search_path;
