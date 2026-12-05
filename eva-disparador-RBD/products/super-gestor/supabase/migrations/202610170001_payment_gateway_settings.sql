-- EVA Flow: escolha do gateway de pagamento por parceiro (Asaas ou Paglog).
-- Contrato: docs/28_FLOW_CELOMAR_CONTRATOS.md, seção 1.
--
-- Regras de segurança:
-- * A chave da API e o token do webhook do Asaas ficam somente no Supabase Vault,
--   com os nomes flow_asaas_api_key:<organization_id> e
--   flow_asaas_webhook_token:<organization_id>.
-- * Nenhuma tabela, view, resposta de comando ou auditoria guarda segredo.
-- * Só app.asaas_credentials_for (e o wrapper public de mesmo nome) devolve a
--   chave, e só para service_role.
-- * Organização sem linha nesta tabela continua em PAGLOG (compatibilidade).
begin;

create extension if not exists supabase_vault;

-- O Asaas passa a ser um provedor de integração válido.
do $$
declare
  constraint_record record;
begin
  for constraint_record in
    select c.conname
    from pg_constraint c
    where c.conrelid = 'public.integration_connections'::regclass
      and c.contype = 'c'
      and pg_get_constraintdef(c.oid) ilike '%provider%'
  loop
    execute format(
      'alter table public.integration_connections drop constraint %I',
      constraint_record.conname
    );
  end loop;
end;
$$;

alter table public.integration_connections
  add constraint integration_connections_provider_check
  check (provider in ('EVA', 'PAGLOG', 'ASAAS', 'MOBIMEDICAL', 'SIGNATURE'));

create table public.organization_payment_settings (
  organization_id uuid primary key references public.organizations(id),
  gateway text not null default 'ASAAS'
    check (gateway in ('ASAAS', 'PAGLOG')),
  asaas_environment text not null default 'SANDBOX'
    check (asaas_environment in ('SANDBOX', 'PRODUCTION')),
  asaas_key_configured boolean not null default false,
  asaas_webhook_configured boolean not null default false,
  updated_at timestamptz not null default timezone('utc', now()),
  updated_by uuid
);

comment on table public.organization_payment_settings is
  'Gateway de cobrança escolhido por parceiro. Sem segredos: chaves do Asaas ficam no Vault.';

create trigger organization_payment_settings_touch_updated_at
before update on public.organization_payment_settings
for each row execute function app.touch_updated_at();

create trigger organization_payment_settings_audit
after insert or update or delete on public.organization_payment_settings
for each row execute function app.audit_row_change();

alter table public.organization_payment_settings enable row level security;

create policy organization_payment_settings_member_read
on public.organization_payment_settings for select
to authenticated
using (app.is_active_member(organization_id));

-- Escrita somente pelos comandos abaixo (security definer).
revoke all on table public.organization_payment_settings from public, anon, authenticated;
grant select on table public.organization_payment_settings to authenticated;
grant all on table public.organization_payment_settings to service_role;

-- Backfill: toda organização existente mantém o comportamento atual (Paglog).
insert into public.organization_payment_settings (organization_id, gateway)
select id, 'PAGLOG'
from public.organizations
on conflict (organization_id) do nothing;

-- View da tela de Integrações. Nunca expõe segredo. Organização sem linha
-- aparece com os valores efetivos de compatibilidade (PAGLOG, SANDBOX).
create or replace view public.app_payment_settings
with (security_invoker = true)
as
select
  o.id as organization_id,
  coalesce(s.gateway, 'PAGLOG') as gateway,
  coalesce(s.asaas_environment, 'SANDBOX') as asaas_environment,
  coalesce(s.asaas_key_configured, false) as asaas_key_configured,
  coalesce(s.asaas_webhook_configured, false) as asaas_webhook_configured,
  s.updated_at
from public.organizations o
left join public.organization_payment_settings s on s.organization_id = o.id;

revoke all on public.app_payment_settings from public, anon;
grant select on public.app_payment_settings to authenticated, service_role;

-- Helpers internos ---------------------------------------------------------

create or replace function app.payment_settings_organization(input jsonb)
returns uuid
language plpgsql
stable
security definer
set search_path = public, app
as $$
declare
  target_org_id uuid;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'input must be a json object' using errcode = '22023';
  end if;
  begin
    target_org_id := nullif(input->>'organizationId', '')::uuid;
  exception
    when invalid_text_representation then
      raise exception 'organizationId must be a uuid' using errcode = '22023';
  end;
  if target_org_id is null then
    raise exception 'organizationId is required' using errcode = '22023';
  end if;
  return target_org_id;
end;
$$;

-- Só administrador do parceiro (integrations.write ou admin.full) ou backend.
create or replace function app.can_manage_payment_settings(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, app, auth
as $$
  select coalesce(auth.role(), '') = 'service_role'
    or app.has_permission(target_organization_id, 'integrations.write')
    or app.has_permission(target_organization_id, 'admin.full');
$$;

create or replace function app.assert_can_manage_payment_settings(target_organization_id uuid)
returns void
language plpgsql
stable
security definer
set search_path = public, app, auth
as $$
begin
  if not app.can_manage_payment_settings(target_organization_id) then
    raise exception 'Payment settings permission required' using errcode = '42501';
  end if;
  if not exists (select 1 from public.organizations where id = target_organization_id) then
    raise exception 'organization not found' using errcode = 'P0002';
  end if;
end;
$$;

create or replace function app.store_vault_secret(
  target_name text,
  target_secret text,
  target_description text
)
returns text
language plpgsql
security definer
set search_path = public, app
as $$
declare
  v_secret_id uuid;
  v_current text;
begin
  select ds.id, ds.decrypted_secret
  into v_secret_id, v_current
  from vault.decrypted_secrets ds
  where ds.name = target_name;

  if v_secret_id is null then
    perform vault.create_secret(target_secret, target_name, target_description);
    return 'CREATED';
  end if;

  if v_current is not distinct from target_secret then
    return 'UNCHANGED';
  end if;

  perform vault.update_secret(v_secret_id, target_secret);
  return 'ROTATED';
end;
$$;

-- Comandos da tela ---------------------------------------------------------

-- input: {organizationId, gateway, asaasEnvironment?, idempotencyKey?}
create or replace function public.command_set_payment_gateway(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, app, auth
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := app.payment_settings_organization(input);
  v_gateway text := nullif(input->>'gateway', '');
  v_environment text := nullif(input->>'asaasEnvironment', '');
  v_idempotency_key text := nullif(input->>'idempotencyKey', '');
  v_scope text;
  v_cached jsonb;
  v_previous public.organization_payment_settings%rowtype;
  v_row public.organization_payment_settings%rowtype;
  v_changed boolean;
  v_response jsonb;
begin
  perform app.assert_can_manage_payment_settings(target_org_id);

  if v_gateway is null or v_gateway not in ('ASAAS', 'PAGLOG') then
    raise exception 'gateway must be ASAAS or PAGLOG' using errcode = '22023';
  end if;
  if v_environment is not null and v_environment not in ('SANDBOX', 'PRODUCTION') then
    raise exception 'asaasEnvironment must be SANDBOX or PRODUCTION' using errcode = '22023';
  end if;
  if v_idempotency_key is not null and length(v_idempotency_key) < 8 then
    raise exception 'idempotencyKey must have at least 8 characters' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('payment_settings:' || target_org_id::text, 0));

  if v_idempotency_key is not null then
    v_scope := 'payments:set_gateway:' || target_org_id::text;
    v_cached := app.get_idempotent_response(v_scope, v_idempotency_key, input);
    if v_cached is not null then
      return v_cached;
    end if;
  end if;

  select * into v_previous
  from public.organization_payment_settings
  where organization_id = target_org_id
  for update;

  v_environment := coalesce(v_environment, v_previous.asaas_environment, 'SANDBOX');
  v_changed := v_previous.organization_id is null
    or v_previous.gateway is distinct from v_gateway
    or v_previous.asaas_environment is distinct from v_environment;

  if v_changed then
    insert into public.organization_payment_settings (
      organization_id,
      gateway,
      asaas_environment,
      updated_by
    )
    values (target_org_id, v_gateway, v_environment, auth.uid())
    on conflict (organization_id) do update
    set gateway = excluded.gateway,
        asaas_environment = excluded.asaas_environment,
        updated_by = excluded.updated_by;
  end if;

  select * into v_row
  from public.organization_payment_settings
  where organization_id = target_org_id;

  v_response := jsonb_build_object(
    'organizationId', target_org_id,
    'gateway', v_row.gateway,
    'asaasEnvironment', v_row.asaas_environment,
    'asaasKeyConfigured', v_row.asaas_key_configured,
    'asaasWebhookConfigured', v_row.asaas_webhook_configured,
    'previousGateway', coalesce(v_previous.gateway, 'PAGLOG'),
    'changed', v_changed
  );

  if v_idempotency_key is not null then
    perform app.save_idempotent_response(target_org_id, v_scope, v_idempotency_key, input, v_response);
  end if;

  return v_response;
end;
$$;

-- input: {organizationId, apiKey, webhookToken?}
-- Grava no Vault e nunca devolve, registra ou audita o valor dos segredos.
-- Idempotente pelo próprio estado: repetir a mesma chave não altera nada.
-- O token do webhook é guardado, mas asaas_webhook_configured só é marcado pelo
-- webhook (app.mark_asaas_webhook_configured) ao receber o primeiro evento válido.
create or replace function public.command_store_asaas_credentials(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, app, auth
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := app.payment_settings_organization(input);
  v_api_key text := btrim(input->>'apiKey');
  v_webhook_token text := nullif(btrim(input->>'webhookToken'), '');
  v_api_key_status text;
  v_webhook_token_status text := 'UNCHANGED';
  v_row public.organization_payment_settings%rowtype;
begin
  perform app.assert_can_manage_payment_settings(target_org_id);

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

  v_api_key_status := app.store_vault_secret(
    'flow_asaas_api_key:' || target_org_id::text,
    v_api_key,
    'EVA Flow: chave da API do Asaas do parceiro'
  );

  if v_webhook_token is not null then
    v_webhook_token_status := app.store_vault_secret(
      'flow_asaas_webhook_token:' || target_org_id::text,
      v_webhook_token,
      'EVA Flow: token do webhook do Asaas do parceiro'
    );
  end if;

  insert into public.organization_payment_settings (
    organization_id,
    gateway,
    asaas_key_configured,
    updated_by
  )
  values (target_org_id, 'PAGLOG', true, auth.uid())
  on conflict (organization_id) do update
  set asaas_key_configured = true,
      updated_by = excluded.updated_by
  where not public.organization_payment_settings.asaas_key_configured
     or v_api_key_status <> 'UNCHANGED'
     or v_webhook_token_status <> 'UNCHANGED';

  if v_api_key_status <> 'UNCHANGED' or v_webhook_token_status <> 'UNCHANGED' then
    insert into public.audit_logs (
      organization_id,
      actor_profile_id,
      source,
      table_name,
      record_id,
      operation,
      metadata
    )
    values (
      target_org_id,
      auth.uid(),
      'COMMAND',
      'organization_payment_settings',
      target_org_id::text,
      'STATE_TRANSITION',
      jsonb_build_object(
        'action', 'ASAAS_CREDENTIALS_STORED',
        'apiKey', v_api_key_status,
        'webhookToken', v_webhook_token_status
      )
    );
  end if;

  select * into v_row
  from public.organization_payment_settings
  where organization_id = target_org_id;

  return jsonb_build_object(
    'organizationId', target_org_id,
    'gateway', v_row.gateway,
    'asaasEnvironment', v_row.asaas_environment,
    'asaasKeyConfigured', v_row.asaas_key_configured,
    'asaasWebhookConfigured', v_row.asaas_webhook_configured,
    'apiKeyStatus', v_api_key_status,
    'webhookTokenStatus', v_webhook_token_status
  );
end;
$$;

-- Funções de backend (somente service_role) ------------------------------

create or replace function app.payment_gateway_for(target_organization_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = public, app
as $$
  select jsonb_build_object(
    'gateway', coalesce(s.gateway, 'PAGLOG'),
    'asaasEnvironment', coalesce(s.asaas_environment, 'SANDBOX'),
    'asaasKeyConfigured', coalesce(s.asaas_key_configured, false)
  )
  from (select target_organization_id as organization_id) target
  left join public.organization_payment_settings s
    on s.organization_id = target.organization_id;
$$;

-- Devolve null quando o parceiro não tem chave no Vault (o chamador usa o
-- fallback de ambiente das Edge Functions).
create or replace function app.asaas_credentials_for(target_organization_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, app
as $$
declare
  v_api_key text;
  v_webhook_token text;
  v_environment text;
begin
  if target_organization_id is null then
    return null;
  end if;

  select ds.decrypted_secret into v_api_key
  from vault.decrypted_secrets ds
  where ds.name = 'flow_asaas_api_key:' || target_organization_id::text;

  if v_api_key is null then
    return null;
  end if;

  select ds.decrypted_secret into v_webhook_token
  from vault.decrypted_secrets ds
  where ds.name = 'flow_asaas_webhook_token:' || target_organization_id::text;

  select s.asaas_environment into v_environment
  from public.organization_payment_settings s
  where s.organization_id = target_organization_id;

  return jsonb_build_object(
    'apiKey', v_api_key,
    'webhookToken', v_webhook_token,
    'environment', coalesce(v_environment, 'SANDBOX')
  );
end;
$$;

-- Chamada pelo webhook do Asaas ao receber o primeiro evento válido.
create or replace function app.mark_asaas_webhook_configured(target_organization_id uuid)
returns void
language plpgsql
security definer
set search_path = public, app
as $$
begin
  if not exists (select 1 from public.organizations where id = target_organization_id) then
    raise exception 'organization not found' using errcode = 'P0002';
  end if;

  insert into public.organization_payment_settings (
    organization_id,
    gateway,
    asaas_webhook_configured
  )
  values (target_organization_id, 'PAGLOG', true)
  on conflict (organization_id) do update
  set asaas_webhook_configured = true
  where not public.organization_payment_settings.asaas_webhook_configured;
end;
$$;

-- Wrappers em public para RPC das Edge Functions --------------------------
-- A API só expõe public e graphql_public. Mesmo nome e assinatura das app.*,
-- executáveis apenas por service_role.

create or replace function public.payment_gateway_for(target_organization_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = public, app
as $$
  select app.payment_gateway_for(target_organization_id);
$$;

create or replace function public.asaas_credentials_for(target_organization_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = public, app
as $$
  select app.asaas_credentials_for(target_organization_id);
$$;

create or replace function public.mark_asaas_webhook_configured(target_organization_id uuid)
returns void
language sql
security definer
set search_path = public, app
as $$
  select app.mark_asaas_webhook_configured(target_organization_id);
$$;

-- Privilégios ---------------------------------------------------------------

revoke all on function app.payment_settings_organization(jsonb) from public, anon, authenticated;
revoke all on function app.can_manage_payment_settings(uuid) from public, anon, authenticated;
revoke all on function app.assert_can_manage_payment_settings(uuid) from public, anon, authenticated;
revoke all on function app.store_vault_secret(text, text, text) from public, anon, authenticated, service_role;
revoke all on function public.command_set_payment_gateway(jsonb) from public, anon;
revoke all on function public.command_store_asaas_credentials(jsonb) from public, anon;
revoke all on function app.payment_gateway_for(uuid) from public, anon, authenticated;
revoke all on function app.asaas_credentials_for(uuid) from public, anon, authenticated;
revoke all on function app.mark_asaas_webhook_configured(uuid) from public, anon, authenticated;
revoke all on function public.payment_gateway_for(uuid) from public, anon, authenticated;
revoke all on function public.asaas_credentials_for(uuid) from public, anon, authenticated;
revoke all on function public.mark_asaas_webhook_configured(uuid) from public, anon, authenticated;

grant execute on function public.command_set_payment_gateway(jsonb) to authenticated, service_role;
grant execute on function public.command_store_asaas_credentials(jsonb) to authenticated, service_role;
grant execute on function app.payment_gateway_for(uuid) to service_role;
grant execute on function app.asaas_credentials_for(uuid) to service_role;
grant execute on function app.mark_asaas_webhook_configured(uuid) to service_role;
grant execute on function public.payment_gateway_for(uuid) to service_role;
grant execute on function public.asaas_credentials_for(uuid) to service_role;
grant execute on function public.mark_asaas_webhook_configured(uuid) to service_role;

commit;
