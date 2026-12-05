-- eva_product_registry_20261021: registro central de clientes × produtos × instâncias.
--
-- Unificação (fase 1): MobiMedical (EVA), GestorFlow (schema gestor), Cruzeiro Life e
-- MobiPedidos (schema pedidos) passam a usar o banco da EVA. Este é o registro único de
-- "qual cliente usa qual produto em qual instância", que os produtos e o C-Level leem.
--
-- * public.eva_products continua sendo o ÚNICO cadastro de produtos. Entra GESTORFLOW
--   (planned, external) e o apelido CARDAPIO_DIGITAL -> MOBIPEDIDOS (a linha legada fica,
--   porque o broker product-control-plane e eva_user_product_access apontam para ela).
--   eva_applications (apps de SSO) e eva_product_catalog (texto comercial) não mudam.
-- * private.eva_product_tenants: cliente (crm_empresas que usa; eva_finance_customers que
--   paga) × produto canônico × instância externa (organization do gestor, tenant/
--   restaurant do pedidos) + ficha do cliente (crm_leads, identidade única do #593) +
--   branding + status (pilot/active/suspended/closed). A conta Asaas própria do CNPJ do
--   cliente fica em private.eva_billing_accounts (subtarefa de cobrança), que acrescenta
--   billing_account_id aqui numa migration posterior.
--   Domínios e módulos em tabelas próprias; histórico append-only.
-- * Capacidades product.<code>.manage|open|support. manage/support valem na empresa
--   operadora (quem vende e atende); open vale na empresa cliente (login único).
--   "enabled" nasce false: nenhuma instância abre até o liga/desliga (PR seguinte).
--
-- Por que SECURITY DEFINER: o authenticated não tem USAGE no schema private (revogado em
-- 20260712150000/20260713235017/20260822090000) e o PostgREST de prod só expõe public.
-- Cada RPC pública confere a capacidade antes de ler/gravar, usa search_path vazio e nomes
-- qualificados; GRANT só authenticated (e service_role quando um produto chama).
--
-- Não lê nem grava dados de clientes, não toca segredos, Edge Functions nem provedores.

begin;

-- ---------------------------------------------------------------------------
-- Produtos: GESTORFLOW e apelidos de código.
-- ---------------------------------------------------------------------------
insert into public.eva_products(code, name, status, launch_mode, sales_enabled, billing_enabled,
  commission_enabled, academy_enabled, metadata)
values ('GESTORFLOW', 'GestorFlow', 'planned', 'external', false, false, false, false,
  '{"registry":"eva_product_registry_20261021","schema":"gestor"}'::jsonb)
on conflict (code) do nothing;

create table if not exists private.eva_product_code_aliases (
  alias text primary key check (alias ~ '^[A-Z][A-Z0-9_]{1,63}$'),
  product_id uuid not null references public.eva_products(id) on delete restrict,
  reason text not null,
  created_at timestamptz not null default now()
);

alter table private.eva_product_code_aliases enable row level security;
revoke all on table private.eva_product_code_aliases from public, anon, authenticated;
drop policy if exists eva_product_code_aliases_service on private.eva_product_code_aliases;
create policy eva_product_code_aliases_service on private.eva_product_code_aliases
  for select to service_role using (true);

insert into private.eva_product_code_aliases(alias, product_id, reason)
select 'CARDAPIO_DIGITAL', product.id, 'Nome legado do MobiPedidos (broker de 20260830).'
from public.eva_products product
where product.code = 'MOBIPEDIDOS'
on conflict (alias) do nothing;

-- Resolve um código (canônico ou apelido) para o produto canônico. Nunca devolve a linha
-- legada de um apelido.
create or replace function private.eva_product_canonical(p_code text)
returns public.eva_products
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_code text := upper(btrim(coalesce(p_code, '')));
  v_product public.eva_products;
begin
  select product.* into v_product
  from private.eva_product_code_aliases alias
  join public.eva_products product on product.id = alias.product_id
  where alias.alias = v_code;

  if v_product.id is null then
    select product.* into v_product
    from public.eva_products product
    where product.code = v_code
      and not exists (select 1 from private.eva_product_code_aliases a where a.alias = product.code);
  end if;

  if v_product.id is null then
    raise exception 'eva_product_unknown' using errcode = '22023';
  end if;
  return v_product;
end;
$$;

create or replace function private.eva_product_capability(p_product_id uuid, p_action text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select 'product.' || lower(product.code) || '.' || p_action
  from public.eva_products product
  where product.id = p_product_id
    and p_action in ('manage', 'open', 'support');
$$;

-- ---------------------------------------------------------------------------
-- Registro.
-- ---------------------------------------------------------------------------
create table if not exists private.eva_product_tenants (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.eva_products(id) on delete restrict,
  -- Empresa da EVA que vende, atende e cobra (Yatta, franquia...). manage/support valem aqui.
  operator_empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  -- Empresa cujos membros usam a instância (login único). open vale aqui.
  client_empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  -- Cliente B2B que paga, no financeiro da operadora (opcional enquanto piloto).
  finance_customer_id uuid references public.eva_finance_customers(id) on delete restrict,
  -- Ficha do cliente (identidade única por empresa), sempre da operadora.
  client_lead_id uuid references public.crm_leads(id) on delete restrict,
  slug text not null check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' and char_length(slug) <= 80),
  display_name text not null check (char_length(btrim(display_name)) between 2 and 160),
  status text not null default 'pilot' check (status in ('pilot', 'active', 'suspended', 'closed')),
  enabled boolean not null default false,
  -- Instância no produto: gestor.organizations, pedidos.tenants/restaurants...
  external_kind text check (external_kind ~ '^[a-z][a-z0-9_]{1,40}$'),
  external_ref text check (char_length(external_ref) between 1 and 200),
  branding jsonb not null default '{}'::jsonb check (jsonb_typeof(branding) = 'object'),
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  version integer not null default 1,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (product_id, slug),
  check ((external_kind is null) = (external_ref is null))
);

create unique index if not exists eva_product_tenants_external_uidx
  on private.eva_product_tenants(product_id, external_kind, external_ref)
  where external_ref is not null;
create index if not exists eva_product_tenants_operator_idx
  on private.eva_product_tenants(operator_empresa_id, product_id, status);
create index if not exists eva_product_tenants_client_idx
  on private.eva_product_tenants(client_empresa_id, product_id);

create table if not exists private.eva_product_tenant_domains (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references private.eva_product_tenants(id) on delete restrict,
  hostname text not null unique check (
    hostname = lower(hostname)
    and hostname ~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$'
  ),
  domain_type text not null check (domain_type in ('APP', 'PORTAL', 'ONBOARDING', 'API')),
  is_primary boolean not null default false,
  verification_status text not null default 'PENDING'
    check (verification_status in ('PENDING', 'VERIFIED', 'FAILED', 'DISABLED')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists eva_product_tenant_domains_primary_uidx
  on private.eva_product_tenant_domains(tenant_id, domain_type) where is_primary;

create table if not exists private.eva_product_tenant_modules (
  tenant_id uuid not null references private.eva_product_tenants(id) on delete restrict,
  module_code text not null check (module_code ~ '^[a-z][a-z0-9_.-]{1,63}$'),
  enabled boolean not null default false,
  source text not null default 'OVERRIDE' check (source in ('PLAN', 'TEMPLATE', 'OVERRIDE', 'TRIAL')),
  limits jsonb not null default '{}'::jsonb check (jsonb_typeof(limits) = 'object'),
  configuration jsonb not null default '{}'::jsonb check (jsonb_typeof(configuration) = 'object'),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, module_code)
);

-- Histórico append-only de tudo que muda no registro (e, nos próximos PRs, suporte e
-- liga/desliga). Base da linha do tempo da instância no C-Level.
create table if not exists private.eva_product_tenant_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid references private.eva_product_tenants(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  event_type text not null check (event_type ~ '^[a-z][a-z0-9_.]{2,80}$'),
  reason text not null check (char_length(btrim(reason)) between 3 and 500),
  before_state jsonb,
  after_state jsonb,
  actor_user_id uuid references auth.users(id) on delete set null,
  actor_role text not null default 'authenticated',
  occurred_at timestamptz not null default clock_timestamp()
);
create index if not exists eva_product_tenant_events_tenant_idx
  on private.eva_product_tenant_events(tenant_id, occurred_at desc);

create or replace function private.eva_product_tenant_events_append_only()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'eva_product_tenant_events_append_only' using errcode = '55000';
end;
$$;

drop trigger if exists eva_product_tenant_events_append_only on private.eva_product_tenant_events;
create trigger eva_product_tenant_events_append_only
  before update or delete on private.eva_product_tenant_events
  for each row execute function private.eva_product_tenant_events_append_only();

-- O cliente pagador precisa ser do financeiro da operadora.
create or replace function private.eva_product_tenants_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.finance_customer_id is not null and not exists (
    select 1 from public.eva_finance_customers customer
    where customer.id = new.finance_customer_id
      and customer.empresa_id = new.operator_empresa_id
  ) then
    raise exception 'eva_product_tenant_finance_customer_scope' using errcode = '42501';
  end if;
  if new.client_lead_id is not null and not exists (
    select 1 from public.crm_leads lead
    where lead.id = new.client_lead_id
      and lead.empresa_id = new.operator_empresa_id
  ) then
    raise exception 'eva_product_tenant_client_lead_scope' using errcode = '42501';
  end if;
  if exists (select 1 from private.eva_product_code_aliases a
             join public.eva_products p on p.code = a.alias where p.id = new.product_id) then
    raise exception 'eva_product_tenant_requires_canonical_product' using errcode = '22023';
  end if;
  if tg_op = 'UPDATE' then
    if old.status = 'closed' and new.status <> 'closed' then
      raise exception 'eva_product_tenant_closed' using errcode = '55000';
    end if;
    if new.product_id <> old.product_id or new.operator_empresa_id <> old.operator_empresa_id
       or new.client_empresa_id <> old.client_empresa_id then
      raise exception 'eva_product_tenant_identity_immutable' using errcode = '55000';
    end if;
    new.version := old.version + 1;
    new.updated_at := now();
  end if;
  return new;
end;
$$;

drop trigger if exists eva_product_tenants_guard on private.eva_product_tenants;
create trigger eva_product_tenants_guard
  before insert or update on private.eva_product_tenants
  for each row execute function private.eva_product_tenants_guard();

-- Liga/desliga geral do produto no registro. Sem linha = desligado. Só vale para abrir
-- instâncias do registro; não muda status/sales/billing de eva_products nem fluxos atuais
-- da MobiMedical. As RPCs de liga/desliga vêm no PR seguinte.
create table if not exists private.eva_product_switches (
  product_id uuid primary key references public.eva_products(id) on delete restrict,
  enabled boolean not null default false,
  reason text not null check (char_length(btrim(reason)) between 3 and 500),
  changed_by uuid references auth.users(id) on delete set null,
  changed_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- Autoridade.
-- ---------------------------------------------------------------------------
-- A instância abre (sem olhar o usuário): status pilot/active, ligada e produto ligado.
-- Produtos com RBAC próprio (ex.: gestor) usam esta e cuidam do usuário do lado deles.
create or replace function private.eva_product_tenant_is_open(p_tenant_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $fn$
  select coalesce((
    select tenant.status in ('pilot', 'active') and tenant.enabled
      and exists (select 1 from private.eva_product_switches s
                  where s.product_id = tenant.product_id and s.enabled)
    from private.eva_product_tenants tenant
    where tenant.id = p_tenant_id), false);
$fn$;

-- manage/support: capacidade product.<code>.<ação> na empresa operadora.
-- open: membro ativo da empresa cliente, instância pilot/active e ligada, e acesso ao
-- produto (capacidade product.<code>.open na empresa cliente ou eva_user_product_access
-- com can_open). Não usa o atalho de service_role de eva_has_capability: um serviço que
-- pergunta por um usuário recebe a resposta desse usuário.
create or replace function private.eva_product_tenant_can(
  p_tenant_id uuid,
  p_action text,
  p_user_id uuid default auth.uid()
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant private.eva_product_tenants;
  v_capability text;
  v_caps text[];
begin
  if p_user_id is null or p_action not in ('manage', 'open', 'support') then
    return false;
  end if;
  select * into v_tenant from private.eva_product_tenants where id = p_tenant_id;
  if v_tenant.id is null then
    return false;
  end if;
  v_capability := private.eva_product_capability(v_tenant.product_id, p_action);

  if p_action in ('manage', 'support') then
    if private.eva_is_active_single_owner(p_user_id)
       and exists (select 1 from public.crm_empresas e where e.id = v_tenant.operator_empresa_id and e.active) then
      return true;
    end if;
    if not private.eva_is_member(v_tenant.operator_empresa_id, p_user_id) then
      return false;
    end if;
    v_caps := private.eva_effective_capabilities(v_tenant.operator_empresa_id, p_user_id);
    return '*' = any(v_caps) or v_capability = any(v_caps)
      or (p_action = 'support' and ('product.' || split_part(v_capability, '.', 2) || '.manage') = any(v_caps));
  end if;

  -- open
  if not private.eva_product_tenant_is_open(v_tenant.id) then
    return false;
  end if;
  if not private.eva_is_member(v_tenant.client_empresa_id, p_user_id) then
    return false;
  end if;
  v_caps := private.eva_effective_capabilities(v_tenant.client_empresa_id, p_user_id);
  return v_capability = any(v_caps)
    or exists (
      select 1
      from public.eva_user_product_access access
      left join private.eva_product_code_aliases alias on alias.product_id = v_tenant.product_id
      left join public.eva_products legacy on legacy.code = alias.alias
      where access.user_id = p_user_id
        and access.empresa_id = v_tenant.client_empresa_id
        and access.product_id in (v_tenant.product_id, legacy.id)
        and access.access_status = 'enabled'
        and access.can_open
        and access.valid_from <= now()
        and (access.valid_until is null or access.valid_until > now())
    );
end;
$$;

-- Leitura segura de uma instância (sem segredo; o nome do segredo só para quem gerencia).
create or replace function private.eva_product_tenant_json(p_tenant_id uuid, p_include_admin boolean)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', tenant.id,
    'productId', tenant.product_id,
    'productCode', product.code,
    'productName', product.name,
    'operatorEmpresaId', tenant.operator_empresa_id,
    'clientEmpresaId', tenant.client_empresa_id,
    'clientEmpresaName', client.name,
    'slug', tenant.slug,
    'displayName', tenant.display_name,
    'status', tenant.status,
    'enabled', tenant.enabled,
    'externalKind', tenant.external_kind,
    'externalRef', tenant.external_ref,
    'branding', tenant.branding,
    'version', tenant.version,
    'updatedAt', tenant.updated_at,
    'domains', coalesce((
      select jsonb_agg(jsonb_build_object('hostname', d.hostname, 'type', d.domain_type,
        'primary', d.is_primary, 'verification', d.verification_status)
        order by d.domain_type, d.is_primary desc, d.hostname)
      from private.eva_product_tenant_domains d where d.tenant_id = tenant.id), '[]'::jsonb),
    'modules', coalesce((
      select jsonb_agg(jsonb_build_object('code', m.module_code, 'enabled', m.enabled,
        'source', m.source, 'limits', m.limits) order by m.module_code)
      from private.eva_product_tenant_modules m
      where m.tenant_id = tenant.id and (p_include_admin or m.enabled)), '[]'::jsonb)
  ) || case when p_include_admin then jsonb_build_object(
    'financeCustomerId', tenant.finance_customer_id,
    'clientLeadId', tenant.client_lead_id,
    'metadata', tenant.metadata,
    'createdAt', tenant.created_at
  ) else '{}'::jsonb end
  from private.eva_product_tenants tenant
  join public.eva_products product on product.id = tenant.product_id
  join public.crm_empresas client on client.id = tenant.client_empresa_id
  where tenant.id = p_tenant_id;
$$;

create or replace function private.eva_product_tenant_audit(
  p_tenant_id uuid,
  p_product_id uuid,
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
  insert into private.eva_product_tenant_events(tenant_id, product_id, event_type, reason,
    before_state, after_state, actor_user_id, actor_role)
  values (p_tenant_id, p_product_id, p_event_type, btrim(p_reason), p_before, p_after,
    auth.uid(), coalesce(auth.role(), 'unknown'));
$$;

-- ---------------------------------------------------------------------------
-- RPCs públicas.
-- ---------------------------------------------------------------------------

-- C-Level / gestor do produto: produtos canônicos e instâncias que a pessoa gerencia
-- na empresa operadora.
create or replace function public.eva_product_registry_list(p_operator_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or not private.eva_is_member(p_operator_empresa_id, v_user)
     and not private.eva_is_active_single_owner(v_user) then
    raise exception 'eva_product_registry_access_denied' using errcode = '42501';
  end if;

  return jsonb_build_object(
    'products', coalesce((
      select jsonb_agg(jsonb_build_object('id', p.id, 'code', p.code, 'name', p.name,
        'status', p.status, 'launchMode', p.launch_mode,
        'salesEnabled', p.sales_enabled, 'billingEnabled', p.billing_enabled,
        'registryEnabled', coalesce((select s.enabled from private.eva_product_switches s
          where s.product_id = p.id), false),
        'aliases', coalesce((select jsonb_agg(a.alias order by a.alias)
          from private.eva_product_code_aliases a where a.product_id = p.id), '[]'::jsonb))
        order by (p.status = 'active') desc, p.name)
      from public.eva_products p
      where not exists (select 1 from private.eva_product_code_aliases a where a.alias = p.code)), '[]'::jsonb),
    'tenants', coalesce((
      select jsonb_agg(private.eva_product_tenant_json(t.id, true) order by t.display_name, t.id)
      from private.eva_product_tenants t
      where t.operator_empresa_id = p_operator_empresa_id
        and private.eva_product_tenant_can(t.id, 'manage', v_user)), '[]'::jsonb)
  );
end;
$$;

-- Cria (p_tenant_id null) ou altera uma instância. "enabled" não muda aqui.
create or replace function public.eva_product_tenant_upsert(
  p_operator_empresa_id uuid,
  p_tenant_id uuid,
  p_payload jsonb,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_product public.eva_products;
  v_before jsonb;
  v_tenant private.eva_product_tenants;
  v_caps text[];
  v_payload jsonb := coalesce(p_payload, '{}'::jsonb);
begin
  if v_user is null then
    raise exception 'eva_product_registry_access_denied' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'eva_product_registry_reason_required' using errcode = '22023';
  end if;
  if jsonb_typeof(v_payload) <> 'object' then
    raise exception 'eva_product_registry_payload_invalid' using errcode = '22023';
  end if;

  if p_tenant_id is null then
    v_product := private.eva_product_canonical(v_payload->>'productCode');
    if not private.eva_is_active_single_owner(v_user) then
      if not private.eva_is_member(p_operator_empresa_id, v_user) then
        raise exception 'eva_product_registry_access_denied' using errcode = '42501';
      end if;
      v_caps := private.eva_effective_capabilities(p_operator_empresa_id, v_user);
      if not ('*' = any(v_caps) or private.eva_product_capability(v_product.id, 'manage') = any(v_caps)) then
        raise exception 'eva_product_registry_access_denied' using errcode = '42501';
      end if;
      -- Quem não é o dono só liga a instância a uma empresa cliente da qual também é membro
      -- (a própria operadora, ou um cliente onde a pessoa já tem cadastro).
      if not private.eva_is_member(nullif(v_payload->>'clientEmpresaId', '')::uuid, v_user) then
        raise exception 'eva_product_registry_client_scope' using errcode = '42501';
      end if;
    end if;

    insert into private.eva_product_tenants(product_id, operator_empresa_id, client_empresa_id,
      finance_customer_id, slug, display_name, status, external_kind, external_ref, branding,
      client_lead_id, metadata, created_by)
    values (v_product.id, p_operator_empresa_id, (v_payload->>'clientEmpresaId')::uuid,
      nullif(v_payload->>'financeCustomerId', '')::uuid, v_payload->>'slug',
      v_payload->>'displayName', coalesce(v_payload->>'status', 'pilot'),
      nullif(v_payload->>'externalKind', ''), nullif(v_payload->>'externalRef', ''),
      coalesce(v_payload->'branding', '{}'::jsonb),
      nullif(v_payload->>'clientLeadId', '')::uuid,
      coalesce(v_payload->'metadata', '{}'::jsonb), v_user)
    returning * into v_tenant;

    perform private.eva_product_tenant_audit(v_tenant.id, v_tenant.product_id, 'tenant.created',
      p_reason, null, private.eva_product_tenant_json(v_tenant.id, true));
  else
    select * into v_tenant from private.eva_product_tenants
    where id = p_tenant_id and operator_empresa_id = p_operator_empresa_id
    for update;
    if v_tenant.id is null or not private.eva_product_tenant_can(v_tenant.id, 'manage', v_user) then
      raise exception 'eva_product_registry_access_denied' using errcode = '42501';
    end if;
    if v_payload ? 'productCode' or v_payload ? 'clientEmpresaId' or v_payload ? 'enabled' then
      raise exception 'eva_product_tenant_field_not_editable' using errcode = '22023';
    end if;
    v_before := private.eva_product_tenant_json(v_tenant.id, true);

    update private.eva_product_tenants t set
      finance_customer_id = case when v_payload ? 'financeCustomerId'
        then nullif(v_payload->>'financeCustomerId', '')::uuid else t.finance_customer_id end,
      slug = coalesce(v_payload->>'slug', t.slug),
      display_name = coalesce(v_payload->>'displayName', t.display_name),
      status = coalesce(v_payload->>'status', t.status),
      external_kind = case when v_payload ? 'externalKind'
        then nullif(v_payload->>'externalKind', '') else t.external_kind end,
      external_ref = case when v_payload ? 'externalRef'
        then nullif(v_payload->>'externalRef', '') else t.external_ref end,
      branding = coalesce(v_payload->'branding', t.branding),
      client_lead_id = case when v_payload ? 'clientLeadId'
        then nullif(v_payload->>'clientLeadId', '')::uuid else t.client_lead_id end,
      metadata = coalesce(v_payload->'metadata', t.metadata)
    where t.id = v_tenant.id
    returning * into v_tenant;

    perform private.eva_product_tenant_audit(v_tenant.id, v_tenant.product_id,
      case when (v_before->>'status') is distinct from v_tenant.status
        then 'tenant.status_changed' else 'tenant.updated' end,
      p_reason, v_before, private.eva_product_tenant_json(v_tenant.id, true));
  end if;

  return private.eva_product_tenant_json(v_tenant.id, true);
end;
$$;

create or replace function public.eva_product_tenant_set_domain(
  p_tenant_id uuid,
  p_hostname text,
  p_domain_type text,
  p_is_primary boolean,
  p_remove boolean,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant private.eva_product_tenants;
  v_host text := lower(btrim(coalesce(p_hostname, '')));
  v_before jsonb;
begin
  select * into v_tenant from private.eva_product_tenants where id = p_tenant_id for update;
  if v_tenant.id is null or not private.eva_product_tenant_can(v_tenant.id, 'manage', auth.uid()) then
    raise exception 'eva_product_registry_access_denied' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'eva_product_registry_reason_required' using errcode = '22023';
  end if;
  v_before := private.eva_product_tenant_json(v_tenant.id, true);

  if coalesce(p_remove, false) then
    update private.eva_product_tenant_domains
    set verification_status = 'DISABLED', is_primary = false, updated_at = now()
    where tenant_id = v_tenant.id and hostname = v_host;
  else
    if exists (select 1 from private.eva_product_tenant_domains
               where hostname = v_host and tenant_id <> v_tenant.id) then
      raise exception 'eva_product_tenant_domain_taken' using errcode = '23505';
    end if;
    if coalesce(p_is_primary, false) then
      update private.eva_product_tenant_domains set is_primary = false, updated_at = now()
      where tenant_id = v_tenant.id and domain_type = p_domain_type and hostname <> v_host;
    end if;
    insert into private.eva_product_tenant_domains(tenant_id, hostname, domain_type, is_primary)
    values (v_tenant.id, v_host, p_domain_type, coalesce(p_is_primary, false))
    on conflict (hostname) do update set
      domain_type = excluded.domain_type,
      is_primary = excluded.is_primary,
      verification_status = case when private.eva_product_tenant_domains.verification_status = 'DISABLED'
        then 'PENDING' else private.eva_product_tenant_domains.verification_status end,
      updated_at = now();
  end if;

  perform private.eva_product_tenant_audit(v_tenant.id, v_tenant.product_id,
    case when coalesce(p_remove, false) then 'tenant.domain_disabled' else 'tenant.domain_set' end,
    p_reason, v_before, private.eva_product_tenant_json(v_tenant.id, true));
  return private.eva_product_tenant_json(v_tenant.id, true);
end;
$$;

create or replace function public.eva_product_tenant_set_module(
  p_tenant_id uuid,
  p_module_code text,
  p_enabled boolean,
  p_limits jsonb,
  p_configuration jsonb,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant private.eva_product_tenants;
  v_before jsonb;
begin
  select * into v_tenant from private.eva_product_tenants where id = p_tenant_id for update;
  if v_tenant.id is null or not private.eva_product_tenant_can(v_tenant.id, 'manage', auth.uid()) then
    raise exception 'eva_product_registry_access_denied' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'eva_product_registry_reason_required' using errcode = '22023';
  end if;
  v_before := private.eva_product_tenant_json(v_tenant.id, true);

  insert into private.eva_product_tenant_modules(tenant_id, module_code, enabled, source,
    limits, configuration, updated_by)
  values (v_tenant.id, lower(btrim(p_module_code)), coalesce(p_enabled, false), 'OVERRIDE',
    coalesce(p_limits, '{}'::jsonb), coalesce(p_configuration, '{}'::jsonb), auth.uid())
  on conflict (tenant_id, module_code) do update set
    enabled = excluded.enabled,
    source = 'OVERRIDE',
    limits = case when p_limits is null then private.eva_product_tenant_modules.limits else excluded.limits end,
    configuration = case when p_configuration is null
      then private.eva_product_tenant_modules.configuration else excluded.configuration end,
    updated_by = excluded.updated_by,
    updated_at = now();

  perform private.eva_product_tenant_audit(v_tenant.id, v_tenant.product_id,
    case when coalesce(p_enabled, false) then 'tenant.module_enabled' else 'tenant.module_disabled' end,
    p_reason, v_before, private.eva_product_tenant_json(v_tenant.id, true));
  return private.eva_product_tenant_json(v_tenant.id, true);
end;
$$;

create or replace function public.eva_product_tenant_history(p_tenant_id uuid, p_limit integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not private.eva_product_tenant_can(p_tenant_id, 'manage', auth.uid()) then
    raise exception 'eva_product_registry_access_denied' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', e.id, 'type', e.event_type, 'reason', e.reason,
      'actorUserId', e.actor_user_id, 'actorRole', e.actor_role, 'occurredAt', e.occurred_at,
      'before', e.before_state, 'after', e.after_state) order by e.occurred_at desc, e.id)
    from (
      select * from private.eva_product_tenant_events
      where tenant_id = p_tenant_id
      order by occurred_at desc, id
      limit least(greatest(coalesce(p_limit, 50), 1), 200)
    ) e), '[]'::jsonb);
end;
$$;

-- Login único: instâncias que a pessoa logada pode abrir (todas as empresas dela).
create or replace function public.eva_my_product_instances(p_product_code text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_product_id uuid;
begin
  if v_user is null then
    raise exception 'eva_product_registry_access_denied' using errcode = '42501';
  end if;
  if p_product_code is not null then
    v_product_id := (private.eva_product_canonical(p_product_code)).id;
  end if;
  return coalesce((
    select jsonb_agg(private.eva_product_tenant_json(t.id, false) order by t.display_name, t.id)
    from private.eva_product_tenants t
    join public.crm_empresa_members m on m.empresa_id = t.client_empresa_id and m.user_id = v_user and m.active
    where (v_product_id is null or t.product_id = v_product_id)
      and private.eva_product_tenant_can(t.id, 'open', v_user)), '[]'::jsonb);
end;
$$;

-- Serviço de um produto (Edge Function com service_role) confere se um usuário abre uma
-- instância pela referência externa (ex.: organization do gestor).
create or replace function public.eva_product_tenant_access_for_actor(
  p_actor_user_id uuid,
  p_product_code text,
  p_external_kind text,
  p_external_ref text
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_product public.eva_products;
  v_tenant_id uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'eva_product_registry_service_only' using errcode = '42501';
  end if;
  v_product := private.eva_product_canonical(p_product_code);
  select t.id into v_tenant_id from private.eva_product_tenants t
  where t.product_id = v_product.id and t.external_kind = p_external_kind and t.external_ref = p_external_ref;
  return jsonb_build_object(
    'productCode', v_product.code,
    'tenantId', v_tenant_id,
    'canOpen', coalesce(private.eva_product_tenant_can(v_tenant_id, 'open', p_actor_user_id), false),
    'tenant', case when private.eva_product_tenant_can(v_tenant_id, 'open', p_actor_user_id)
      then private.eva_product_tenant_json(v_tenant_id, false) end
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- RLS (defesa em profundidade: o authenticated nem tem USAGE em private).
-- ---------------------------------------------------------------------------
alter table private.eva_product_tenants enable row level security;
alter table private.eva_product_tenant_domains enable row level security;
alter table private.eva_product_tenant_modules enable row level security;
alter table private.eva_product_tenant_events enable row level security;
alter table private.eva_product_switches enable row level security;

revoke all on table private.eva_product_tenants, private.eva_product_tenant_domains,
  private.eva_product_tenant_modules, private.eva_product_tenant_events,
  private.eva_product_switches
  from public, anon, authenticated;

drop policy if exists eva_product_switches_owner_read on private.eva_product_switches;
create policy eva_product_switches_owner_read on private.eva_product_switches
  for select to authenticated
  using (private.eva_is_active_single_owner((select auth.uid())));

drop policy if exists eva_product_tenants_manage_read on private.eva_product_tenants;
create policy eva_product_tenants_manage_read on private.eva_product_tenants
  for select to authenticated
  using (private.eva_product_tenant_can(id, 'manage', (select auth.uid())));
drop policy if exists eva_product_tenant_domains_manage_read on private.eva_product_tenant_domains;
create policy eva_product_tenant_domains_manage_read on private.eva_product_tenant_domains
  for select to authenticated
  using (private.eva_product_tenant_can(tenant_id, 'manage', (select auth.uid())));
drop policy if exists eva_product_tenant_modules_manage_read on private.eva_product_tenant_modules;
create policy eva_product_tenant_modules_manage_read on private.eva_product_tenant_modules
  for select to authenticated
  using (private.eva_product_tenant_can(tenant_id, 'manage', (select auth.uid())));
drop policy if exists eva_product_tenant_events_manage_read on private.eva_product_tenant_events;
create policy eva_product_tenant_events_manage_read on private.eva_product_tenant_events
  for select to authenticated
  using (private.eva_product_tenant_can(tenant_id, 'manage', (select auth.uid())));

-- ---------------------------------------------------------------------------
-- GRANTs.
-- ---------------------------------------------------------------------------
revoke all on function private.eva_product_canonical(text) from public, anon, authenticated;
revoke all on function private.eva_product_capability(uuid, text) from public, anon, authenticated;
revoke all on function private.eva_product_tenant_can(uuid, text, uuid) from public, anon, authenticated;
revoke all on function private.eva_product_tenant_is_open(uuid) from public, anon, authenticated;
revoke all on function private.eva_product_tenant_json(uuid, boolean) from public, anon, authenticated;
revoke all on function private.eva_product_tenant_audit(uuid, uuid, text, text, jsonb, jsonb)
  from public, anon, authenticated;
revoke all on function private.eva_product_tenants_guard() from public, anon, authenticated;
revoke all on function private.eva_product_tenant_events_append_only() from public, anon, authenticated;

revoke all on function public.eva_product_registry_list(uuid) from public, anon;
revoke all on function public.eva_product_tenant_upsert(uuid, uuid, jsonb, text) from public, anon;
revoke all on function public.eva_product_tenant_set_domain(uuid, text, text, boolean, boolean, text)
  from public, anon;
revoke all on function public.eva_product_tenant_set_module(uuid, text, boolean, jsonb, jsonb, text)
  from public, anon;
revoke all on function public.eva_product_tenant_history(uuid, integer) from public, anon;
revoke all on function public.eva_my_product_instances(text) from public, anon;
revoke all on function public.eva_product_tenant_access_for_actor(uuid, text, text, text)
  from public, anon, authenticated;

grant execute on function public.eva_product_registry_list(uuid) to authenticated;
grant execute on function public.eva_product_tenant_upsert(uuid, uuid, jsonb, text) to authenticated;
grant execute on function public.eva_product_tenant_set_domain(uuid, text, text, boolean, boolean, text)
  to authenticated;
grant execute on function public.eva_product_tenant_set_module(uuid, text, boolean, jsonb, jsonb, text)
  to authenticated;
grant execute on function public.eva_product_tenant_history(uuid, integer) to authenticated;
grant execute on function public.eva_my_product_instances(text) to authenticated;
grant execute on function public.eva_product_tenant_access_for_actor(uuid, text, text, text) to service_role;

comment on table private.eva_product_tenants is
  'Registro central cliente x produto x instancia (eva_product_registry_20261021). Acesso so por RPC.';
comment on function private.eva_product_tenant_can(uuid, text, uuid) is
  'manage/support: product.<code>.<acao> na empresa operadora. open: membro ativo da empresa cliente, instancia pilot/active ligada e acesso ao produto.';

commit;
