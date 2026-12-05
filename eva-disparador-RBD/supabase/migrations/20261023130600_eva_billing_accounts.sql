-- eva_billing_accounts_20261021: conta de cobrança (Asaas) por CNPJ, carteiras isoladas.
--
-- Unificação, fase 4 (desenho: docs/eva-unification/cobranca-bi-unificados-desenho.md).
-- A Yatta cobra os clientes dela pela conta da EVA (owner_kind 'platform'); a Luto e a
-- Celomar cobram os clientes delas pela conta Asaas do CNPJ delas (owner_kind 'customer').
-- Regra única garantida aqui: uma conta pertence a exatamente uma empresa, e nenhum
-- registro de dinheiro de uma empresa aponta para a conta de outra.
--
-- * private.eva_billing_accounts guarda só o NOME do segredo no Vault, nunca a chave.
-- * eva_finance_contracts.billing_account_id (opcional). Nulo = conta legada da EVA, que é
--   o que a MobiMedical usa hoje; nada do fluxo atual muda. Empresa com conta própria
--   ('customer') ativa não pode criar contrato sem conta (não cai na conta da EVA).
-- * Tabelas que já guardam account_ref (inbox Asaas, correlações, assinaturas, cobranças e
--   cancelamentos de contrato) recusam account_ref registrado em outra empresa, e
--   recusam account_ref diferente da conta do contrato quando o contrato tem conta.
-- * eva_product_tenants.billing_account_id: a conta do CNPJ do cliente da instância (o
--   registro central não guarda mais o nome do segredo; a conta é a fonte única).
--
-- Por que SECURITY DEFINER: authenticated não tem USAGE em private. Cada RPC pública
-- confere o dono (C-Level único) ou o acesso financeiro da empresa antes de ler/gravar,
-- usa search_path vazio e nomes qualificados. A chave só sai pela RPC de serviço.
--
-- Não cria conta no Asaas, não grava segredo, não liga worker nem webhook, não toca dados
-- existentes (todas as colunas novas nascem nulas).

begin;

-- Provedor de cobrança plugável: cada conta diz o provedor. Hoje só o Asaas está
-- cadastrado; outro provedor entra com uma linha aqui, a referência da credencial dele no
-- Vault e o normalizador de eventos dele (fonte própria em eva_event_inbox).
create table if not exists private.eva_billing_providers (
  code text primary key check (code ~ '^[a-z][a-z0-9_]{1,30}$'),
  name text not null check (char_length(btrim(name)) between 2 and 80),
  enabled boolean not null default false,
  created_at timestamptz not null default now()
);
alter table private.eva_billing_providers enable row level security;
revoke all on table private.eva_billing_providers from public, anon, authenticated;
insert into private.eva_billing_providers(code, name, enabled) values ('asaas', 'Asaas', true)
on conflict (code) do nothing;

create table if not exists private.eva_billing_accounts (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  owner_kind text not null check (owner_kind in ('platform', 'customer')),
  legal_document text not null check (legal_document ~ '^[0-9]{14}$'),
  legal_name text not null check (char_length(btrim(legal_name)) between 2 and 200),
  gateway text not null default 'asaas' references private.eva_billing_providers(code) on delete restrict,
  environment text not null check (environment in ('sandbox', 'production')),
  -- Referência da conta no provedor. No Asaas, o mesmo accountRef de
  -- EVA_ASAAS_WEBHOOK_CONNECTIONS e dos account_ref já gravados.
  account_ref text not null check (account_ref ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  -- Só o NOME da credencial do provedor no Vault; valor com cara de chave Asaas é recusado.
  api_key_vault_name text not null unique check (
    api_key_vault_name ~ '^[a-z0-9][a-z0-9_./-]{2,119}$'
    and api_key_vault_name !~* 'aact_'
  ),
  webhook_token_sha256 text check (webhook_token_sha256 ~ '^[0-9a-f]{64}$'),
  status text not null default 'draft' check (status in ('draft', 'active', 'suspended', 'closed')),
  version integer not null default 1,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (gateway, account_ref)
);

-- Por provedor: uma conta da plataforma ativa por ambiente; uma conta ativa por empresa e ambiente.
create unique index if not exists eva_billing_accounts_platform_active_uidx
  on private.eva_billing_accounts(gateway, environment)
  where owner_kind = 'platform' and status = 'active';
create unique index if not exists eva_billing_accounts_empresa_active_uidx
  on private.eva_billing_accounts(empresa_id, gateway, environment)
  where status = 'active';
create index if not exists eva_billing_accounts_empresa_idx
  on private.eva_billing_accounts(empresa_id, status);

create table if not exists private.eva_billing_account_events (
  id uuid primary key default gen_random_uuid(),
  billing_account_id uuid not null references private.eva_billing_accounts(id) on delete restrict,
  event_type text not null check (event_type ~ '^[a-z][a-z0-9_.]{2,80}$'),
  reason text not null check (char_length(btrim(reason)) between 3 and 500),
  before_state jsonb,
  after_state jsonb,
  actor_user_id uuid references auth.users(id) on delete set null,
  actor_role text not null default 'authenticated',
  occurred_at timestamptz not null default clock_timestamp()
);
create index if not exists eva_billing_account_events_account_idx
  on private.eva_billing_account_events(billing_account_id, occurred_at desc);

alter table private.eva_billing_accounts enable row level security;
alter table private.eva_billing_account_events enable row level security;
revoke all on table private.eva_billing_accounts, private.eva_billing_account_events
  from public, anon, authenticated;

create or replace function private.eva_billing_account_events_append_only()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'eva_billing_account_events_append_only' using errcode = '55000';
end;
$$;

drop trigger if exists eva_billing_account_events_append_only on private.eva_billing_account_events;
create trigger eva_billing_account_events_append_only
  before update or delete on private.eva_billing_account_events
  for each row execute function private.eva_billing_account_events_append_only();

-- Identidade da conta não muda; fora do rascunho, conta Asaas e segredo também não.
create or replace function private.eva_billing_accounts_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'eva_billing_account_delete_forbidden' using errcode = '55000';
  end if;

  if tg_op = 'UPDATE' then
    if new.empresa_id <> old.empresa_id or new.owner_kind <> old.owner_kind
       or new.gateway <> old.gateway or new.environment <> old.environment then
      raise exception 'eva_billing_account_identity_immutable' using errcode = '55000';
    end if;
    if old.status <> 'draft' and (new.account_ref <> old.account_ref
       or new.api_key_vault_name <> old.api_key_vault_name
       or new.legal_document <> old.legal_document) then
      raise exception 'eva_billing_account_identity_immutable' using errcode = '55000';
    end if;
    if old.status = 'closed' and new.status <> 'closed' then
      raise exception 'eva_billing_account_closed' using errcode = '55000';
    end if;
    new.version := old.version + 1;
    new.updated_at := now();
  end if;

  -- A mesma empresa não tem conta da plataforma e conta de cliente ao mesmo tempo.
  if exists (
    select 1 from private.eva_billing_accounts other
    where other.empresa_id = new.empresa_id
      and other.id <> new.id
      and other.owner_kind <> new.owner_kind
      and other.status <> 'closed'
  ) then
    raise exception 'eva_billing_account_owner_kind_conflict' using errcode = '23514';
  end if;

  if new.status = 'active' and not exists (
    select 1 from private.eva_billing_providers provider where provider.code = new.gateway and provider.enabled
  ) then
    raise exception 'eva_billing_account_provider_disabled' using errcode = '55000';
  end if;

  -- Ativa só com o CNPJ igual à identidade legal da empresa dona.
  if new.status = 'active' and not exists (
    select 1 from public.eva_finance_tenant_legal_identities legal
    where legal.empresa_id = new.empresa_id
      and legal.cnpj = new.legal_document
  ) then
    raise exception 'eva_billing_account_legal_identity_mismatch' using errcode = '23514';
  end if;
  return new;
end;
$$;

drop trigger if exists eva_billing_accounts_guard on private.eva_billing_accounts;
create trigger eva_billing_accounts_guard
  before insert or update or delete on private.eva_billing_accounts
  for each row execute function private.eva_billing_accounts_guard();

-- ---------------------------------------------------------------------------
-- Carteiras não se misturam.
-- ---------------------------------------------------------------------------
alter table public.eva_finance_contracts
  add column if not exists billing_account_id uuid
    references private.eva_billing_accounts(id) on delete restrict;
create index if not exists eva_finance_contracts_billing_account_idx
  on public.eva_finance_contracts(billing_account_id)
  where billing_account_id is not null;

create or replace function private.eva_finance_contracts_billing_account_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account private.eva_billing_accounts;
begin
  if tg_op = 'UPDATE' and old.billing_account_id is not null
     and new.billing_account_id is distinct from old.billing_account_id then
    raise exception 'EVA_BILLING_ACCOUNT_IMMUTABLE' using errcode = '55000';
  end if;

  if new.billing_account_id is null then
    -- Empresa que cobra pela própria conta nunca cai na conta legada da EVA.
    if exists (
      select 1 from private.eva_billing_accounts account
      where account.empresa_id = new.empresa_id
        and account.owner_kind = 'customer'
        and account.status = 'active'
    ) then
      raise exception 'EVA_BILLING_ACCOUNT_REQUIRED' using errcode = '23514';
    end if;
    return new;
  end if;

  select * into v_account from private.eva_billing_accounts where id = new.billing_account_id;
  if v_account.empresa_id is distinct from new.empresa_id then
    raise exception 'EVA_BILLING_ACCOUNT_TENANT_MISMATCH' using errcode = '42501';
  end if;
  if (tg_op = 'INSERT' or old.billing_account_id is null) and v_account.status <> 'active' then
    raise exception 'EVA_BILLING_ACCOUNT_NOT_ACTIVE' using errcode = '55000';
  end if;
  return new;
end;
$$;

drop trigger if exists eva_finance_contracts_billing_account_guard on public.eva_finance_contracts;
create trigger eva_finance_contracts_billing_account_guard
  before insert or update of billing_account_id, empresa_id on public.eva_finance_contracts
  for each row execute function private.eva_finance_contracts_billing_account_guard();

-- Para tabelas com (empresa_id, account_ref) e, opcionalmente, contract_id,
-- source_contract_id ou installment_id. account_ref não registrado (legado) passa.
create or replace function private.eva_billing_account_ref_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row jsonb := to_jsonb(new);
  v_account_ref text := v_row->>'account_ref';
  v_empresa_id uuid := (v_row->>'empresa_id')::uuid;
  v_contract_id uuid := coalesce(v_row->>'contract_id', v_row->>'source_contract_id')::uuid;
  v_installment_id uuid := (v_row->>'installment_id')::uuid;
  v_registered private.eva_billing_accounts;
  v_contract_account private.eva_billing_accounts;
begin
  if v_account_ref is null then
    return new;
  end if;

  -- As tabelas protegidas aqui são do Asaas.
  select * into v_registered from private.eva_billing_accounts
  where gateway = 'asaas' and account_ref = v_account_ref;
  if v_registered.id is not null and v_registered.empresa_id is distinct from v_empresa_id then
    raise exception 'EVA_BILLING_ACCOUNT_TENANT_MISMATCH' using errcode = '42501';
  end if;

  if v_contract_id is null and v_installment_id is not null then
    select installment.contract_id into v_contract_id
    from public.eva_finance_installments installment where installment.id = v_installment_id;
  end if;
  if v_contract_id is not null then
    select account.* into v_contract_account
    from public.eva_finance_contracts contract
    join private.eva_billing_accounts account on account.id = contract.billing_account_id
    where contract.id = v_contract_id;
    if v_contract_account.id is not null and v_contract_account.account_ref <> v_account_ref then
      raise exception 'EVA_BILLING_ACCOUNT_CONTRACT_MISMATCH' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

do $guards$
declare
  v_table text;
begin
  foreach v_table in array array[
    'eva_finance_asaas_event_inbox',
    'eva_finance_asaas_payment_correlations',
    'eva_patient_plan_subscriptions',
    'eva_finance_contract_provider_charges',
    'eva_finance_contract_provider_cancels'
  ] loop
    execute format('drop trigger if exists eva_billing_account_ref_guard on private.%I', v_table);
    execute format(
      'create trigger eva_billing_account_ref_guard before insert or update of account_ref, empresa_id '
      'on private.%I for each row execute function private.eva_billing_account_ref_guard()', v_table);
  end loop;
end;
$guards$;

-- Instância do registro central: conta do CNPJ do cliente (para cobrar os clientes dele).
alter table private.eva_product_tenants
  add column if not exists billing_account_id uuid
    references private.eva_billing_accounts(id) on delete restrict;

create or replace function private.eva_product_tenants_billing_account_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account private.eva_billing_accounts;
begin
  if new.billing_account_id is null then
    return new;
  end if;
  select * into v_account from private.eva_billing_accounts where id = new.billing_account_id;
  if v_account.empresa_id is distinct from new.client_empresa_id or v_account.owner_kind <> 'customer' then
    raise exception 'EVA_BILLING_ACCOUNT_TENANT_MISMATCH' using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists eva_product_tenants_billing_account_guard on private.eva_product_tenants;
create trigger eva_product_tenants_billing_account_guard
  before insert or update of billing_account_id, client_empresa_id
  on private.eva_product_tenants
  for each row execute function private.eva_product_tenants_billing_account_guard();

-- ---------------------------------------------------------------------------
-- Leitura e escrita.
-- ---------------------------------------------------------------------------
create or replace function private.eva_billing_account_json(
  p_account private.eva_billing_accounts,
  p_include_admin boolean
)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'id', p_account.id,
    'empresaId', p_account.empresa_id,
    'ownerKind', p_account.owner_kind,
    'legalName', p_account.legal_name,
    'gateway', p_account.gateway,
    'environment', p_account.environment,
    'status', p_account.status,
    'version', p_account.version,
    'updatedAt', p_account.updated_at
  ) || case when p_include_admin then jsonb_build_object(
    'legalDocument', p_account.legal_document,
    'accountRef', p_account.account_ref,
    'apiKeyVaultName', p_account.api_key_vault_name,
    'webhookTokenConfigured', p_account.webhook_token_sha256 is not null,
    'createdAt', p_account.created_at
  ) else '{}'::jsonb end;
$$;

create or replace function private.eva_billing_account_audit(
  p_account_id uuid,
  p_event_type text,
  p_reason text,
  p_before jsonb,
  p_after jsonb
)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into private.eva_billing_account_events(billing_account_id, event_type, reason,
    before_state, after_state, actor_user_id, actor_role)
  values (p_account_id, p_event_type, btrim(p_reason), p_before, p_after,
    auth.uid(), coalesce(auth.role(), 'unknown'));
$$;

-- Só o dono (C-Level único) cadastra ou altera conta de cobrança.
create or replace function private.eva_billing_account_assert_owner()
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or not private.eva_is_active_single_owner(v_user) then
    raise exception 'eva_billing_account_owner_required' using errcode = '42501';
  end if;
  return v_user;
end;
$$;

create or replace function public.eva_billing_account_upsert(
  p_empresa_id uuid,
  p_account_id uuid,
  p_payload jsonb,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := private.eva_billing_account_assert_owner();
  v_before private.eva_billing_accounts;
  v_after private.eva_billing_accounts;
  v_token_hash text := nullif(p_payload->>'webhookTokenSha256', '');
begin
  if p_payload is null or jsonb_typeof(p_payload) <> 'object'
     or char_length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'eva_billing_account_invalid_payload' using errcode = '22023';
  end if;
  if p_payload ? 'apiKey' or p_payload ? 'webhookToken' then
    -- A chave e o token em claro nunca passam por aqui; vão direto para o Vault/env.
    raise exception 'eva_billing_account_secret_forbidden' using errcode = '22023';
  end if;

  if p_account_id is null then
    insert into private.eva_billing_accounts(empresa_id, owner_kind, legal_document, legal_name, gateway,
      environment, account_ref, api_key_vault_name, webhook_token_sha256, created_by)
    values (p_empresa_id, p_payload->>'ownerKind', regexp_replace(coalesce(p_payload->>'legalDocument', ''), '\D', '', 'g'),
      p_payload->>'legalName', coalesce(nullif(p_payload->>'gateway', ''), 'asaas'),
      p_payload->>'environment', p_payload->>'accountRef',
      p_payload->>'apiKeyVaultName', v_token_hash, v_user)
    returning * into v_after;
    perform private.eva_billing_account_audit(v_after.id, 'billing_account.created', p_reason, null,
      private.eva_billing_account_json(v_after, true));
  else
    select * into v_before from private.eva_billing_accounts
    where id = p_account_id and empresa_id = p_empresa_id
    for update;
    if v_before.id is null then
      raise exception 'eva_billing_account_not_found' using errcode = 'P0002';
    end if;
    update private.eva_billing_accounts set
      legal_document = coalesce(regexp_replace(nullif(p_payload->>'legalDocument', ''), '\D', '', 'g'), legal_document),
      legal_name = coalesce(nullif(p_payload->>'legalName', ''), legal_name),
      account_ref = coalesce(nullif(p_payload->>'accountRef', ''), account_ref),
      api_key_vault_name = coalesce(nullif(p_payload->>'apiKeyVaultName', ''), api_key_vault_name),
      webhook_token_sha256 = coalesce(v_token_hash, webhook_token_sha256)
    where id = p_account_id
    returning * into v_after;
    perform private.eva_billing_account_audit(v_after.id, 'billing_account.updated', p_reason,
      private.eva_billing_account_json(v_before, true), private.eva_billing_account_json(v_after, true));
  end if;
  return private.eva_billing_account_json(v_after, true);
end;
$$;

create or replace function public.eva_billing_account_set_status(
  p_account_id uuid,
  p_status text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_before private.eva_billing_accounts;
  v_after private.eva_billing_accounts;
begin
  perform private.eva_billing_account_assert_owner();
  if p_status not in ('active', 'suspended', 'closed') or char_length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'eva_billing_account_invalid_status' using errcode = '22023';
  end if;
  select * into v_before from private.eva_billing_accounts where id = p_account_id for update;
  if v_before.id is null then
    raise exception 'eva_billing_account_not_found' using errcode = 'P0002';
  end if;
  update private.eva_billing_accounts set status = p_status where id = p_account_id
  returning * into v_after;
  perform private.eva_billing_account_audit(v_after.id, 'billing_account.status', p_reason,
    private.eva_billing_account_json(v_before, true), private.eva_billing_account_json(v_after, true));
  return private.eva_billing_account_json(v_after, true);
end;
$$;

-- Dono vê tudo (ou uma empresa); membro com acesso financeiro vê as contas da própria
-- empresa sem accountRef nem nome do segredo.
create or replace function public.eva_billing_accounts_list(p_empresa_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_owner boolean := v_user is not null and private.eva_is_active_single_owner(v_user);
begin
  if not v_owner and (p_empresa_id is null or not private.eva_finance_can_access(p_empresa_id, false)) then
    raise exception 'eva_billing_account_access_denied' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(private.eva_billing_account_json(account, v_owner)
      order by account.empresa_id, account.environment, account.created_at)
    from private.eva_billing_accounts account
    where p_empresa_id is null or account.empresa_id = p_empresa_id
  ), '[]'::jsonb);
end;
$$;

create or replace function public.eva_billing_account_history(p_account_id uuid, p_limit integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.eva_billing_account_assert_owner();
  return coalesce((
    select jsonb_agg(jsonb_build_object('eventType', e.event_type, 'reason', e.reason,
      'before', e.before_state, 'after', e.after_state, 'actorUserId', e.actor_user_id,
      'occurredAt', e.occurred_at) order by e.occurred_at desc)
    from (
      select * from private.eva_billing_account_events
      where billing_account_id = p_account_id
      order by occurred_at desc
      limit least(greatest(coalesce(p_limit, 50), 1), 200)
    ) e
  ), '[]'::jsonb);
end;
$$;

-- Registro central: liga (ou desliga, com nulo) a conta do CNPJ do cliente à instância.
-- Quem gerencia o produto na operadora decide; o gatilho garante que a conta é a conta
-- 'customer' da empresa cliente. Fica no histórico da instância.
create or replace function public.eva_product_tenant_set_billing_account(
  p_tenant_id uuid,
  p_billing_account_id uuid,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_before private.eva_product_tenants;
  v_after private.eva_product_tenants;
begin
  if char_length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'eva_product_tenant_reason_required' using errcode = '22023';
  end if;
  if not private.eva_product_tenant_can(p_tenant_id, 'manage', auth.uid()) then
    raise exception 'eva_product_registry_access_denied' using errcode = '42501';
  end if;
  select * into v_before from private.eva_product_tenants where id = p_tenant_id for update;
  update private.eva_product_tenants set billing_account_id = p_billing_account_id
  where id = p_tenant_id
  returning * into v_after;
  perform private.eva_product_tenant_audit(p_tenant_id, v_after.product_id, 'tenant.billing_account_set', p_reason,
    jsonb_build_object('billingAccountId', v_before.billing_account_id),
    jsonb_build_object('billingAccountId', v_after.billing_account_id));
  return jsonb_build_object('tenantId', v_after.id, 'billingAccountId', v_after.billing_account_id,
    'version', v_after.version);
end;
$$;

-- Serviço (webhook/worker): quem é a conta deste accountRef.
create or replace function public.eva_billing_account_resolve(p_account_ref text, p_gateway text default 'asaas')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_account private.eva_billing_accounts;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_account from private.eva_billing_accounts
  where gateway = p_gateway and account_ref = p_account_ref;
  if v_account.id is null then
    return jsonb_build_object('registered', false);
  end if;
  return jsonb_build_object('registered', true, 'id', v_account.id, 'empresaId', v_account.empresa_id,
    'gateway', v_account.gateway, 'ownerKind', v_account.owner_kind, 'environment', v_account.environment,
    'status', v_account.status);
end;
$$;

-- Serviço: chave da conta, só se ativa e do ambiente pedido. A conta legada da EVA
-- continua em eva_finance_asaas_runtime_secret (inalterada).
create or replace function public.eva_billing_account_runtime_secret(
  p_billing_account_id uuid,
  p_environment text
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_account private.eva_billing_accounts;
  v_secret text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_account from private.eva_billing_accounts where id = p_billing_account_id;
  if v_account.id is null then
    raise exception 'eva_billing_account_not_found' using errcode = 'P0002';
  end if;
  if v_account.status <> 'active' then
    raise exception 'eva_billing_account_not_active' using errcode = '55000';
  end if;
  if v_account.environment is distinct from p_environment then
    raise exception 'eva_billing_account_environment_mismatch' using errcode = '42501';
  end if;
  if to_regclass('vault.decrypted_secrets') is null then
    raise exception 'eva_billing_account_secret_missing' using errcode = '55000';
  end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1'
    into v_secret using v_account.api_key_vault_name;
  if v_secret is null or v_secret = '' then
    raise exception 'eva_billing_account_secret_missing' using errcode = '55000';
  end if;
  return jsonb_build_object('billingAccountId', v_account.id, 'empresaId', v_account.empresa_id,
    'gateway', v_account.gateway, 'accountRef', v_account.account_ref, 'environment', v_account.environment,
    'apiKey', v_secret);
end;
$$;

-- ---------------------------------------------------------------------------
-- Permissões.
-- ---------------------------------------------------------------------------
revoke all on function private.eva_billing_account_events_append_only() from public, anon, authenticated;
revoke all on function private.eva_billing_accounts_guard() from public, anon, authenticated;
revoke all on function private.eva_finance_contracts_billing_account_guard() from public, anon, authenticated;
revoke all on function private.eva_billing_account_ref_guard() from public, anon, authenticated;
revoke all on function private.eva_product_tenants_billing_account_guard() from public, anon, authenticated;
revoke all on function private.eva_billing_account_json(private.eva_billing_accounts, boolean) from public, anon, authenticated;
revoke all on function private.eva_billing_account_audit(uuid, text, text, jsonb, jsonb) from public, anon, authenticated;
revoke all on function private.eva_billing_account_assert_owner() from public, anon, authenticated;

revoke all on function public.eva_billing_account_upsert(uuid, uuid, jsonb, text) from public, anon;
revoke all on function public.eva_billing_account_set_status(uuid, text, text) from public, anon;
revoke all on function public.eva_billing_accounts_list(uuid) from public, anon;
revoke all on function public.eva_billing_account_history(uuid, integer) from public, anon;
revoke all on function public.eva_billing_account_resolve(text, text) from public, anon, authenticated;
revoke all on function public.eva_product_tenant_set_billing_account(uuid, uuid, text) from public, anon;
revoke all on function public.eva_billing_account_runtime_secret(uuid, text) from public, anon, authenticated;

grant execute on function public.eva_billing_account_upsert(uuid, uuid, jsonb, text) to authenticated;
grant execute on function public.eva_billing_account_set_status(uuid, text, text) to authenticated;
grant execute on function public.eva_billing_accounts_list(uuid) to authenticated;
grant execute on function public.eva_billing_account_history(uuid, integer) to authenticated;
grant execute on function public.eva_billing_account_resolve(text, text) to service_role;
grant execute on function public.eva_product_tenant_set_billing_account(uuid, uuid, text) to authenticated;
grant execute on function public.eva_billing_account_runtime_secret(uuid, text) to service_role;

commit;
