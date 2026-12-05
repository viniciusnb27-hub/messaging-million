-- eva_trem_gf_20261103: provisionamento self-service de cliente do GestorFlow.
--
-- Até aqui cada cliente nascia por SQL fixo (gestor_private.register_eva_client com
-- eva_client_seed_specs, 20261023153000). Agora:
--   * gestor_private.platform_provision_core é o núcleo único: empresa cliente da EVA,
--     organização no gestor (gestor_private.provision_yatta_tenant), marca, domínios,
--     módulos, instância no registro central DESLIGADA (enabled = false, status pilot),
--     ligação organização -> instância, convite OWNER opcional e auditoria;
--   * gestor.platform_provision_tenant(payload) monta a spec a partir de um template de
--     vertical (patrimonio, luto, juridico) e chama o núcleo. O seed fixo
--     (register_eva_client) passa a ser um wrapper do mesmo núcleo, sem mudar o que faz;
--   * gestor.platform_set_tenant_enabled liga/desliga a instância no registro;
--   * gestor.platform_resend_owner_invite reemite o convite OWNER (o do Celomar expirou em 25/10);
--   * gestor.platform_set_tenant_domain inclui/remove domínio;
--   * gestor.platform_list_tenants e gestor.platform_vertical_templates alimentam o assistente;
--   * gestor.get_tenant_runtime(p_host) é o contrato público com o runtime
--     (products/super-gestor/docs/CONTRATO-TENANT-RUNTIME.md): anon recebe só marca,
--     vertical, módulos e suporte, e null para host desconhecido ou tenant desligado.
--
-- Quem chama as RPCs platform_*: só usuário logado (role authenticated, com auth.uid())
-- ativo em gestor.platform_members com PLATFORM_OWNER ou PLATFORM_ADMIN. service_role e
-- anon são recusados, para nenhuma chave de serviço no navegador provisionar cliente.
-- Cada ação grava gestor.audit_logs (source PLATFORM_ADMIN) e, no registro central,
-- private.eva_product_tenant_events.
--
-- Nada liga sozinho: instância desligada, produto continua dependendo de
-- private.eva_product_switches, rotinas desligadas, integrações FAKE/SANDBOX desligadas,
-- segunda via pública desligada. O convite só grava a linha em
-- gestor.organization_invitations (nenhum e-mail, WhatsApp ou chamada externa).
-- dono: Ederson (liga cada cliente pelo assistente da plataforma ou pelo C-Level).
--
-- padrao-eva: nome-livre funções do schema gestor seguem o nome do contrato com o runtime (gestor.platform_*, gestor.get_tenant_runtime).

begin;

-- ---------------------------------------------------------------------------
-- Marca: cor secundária e WhatsApp de suporte (aditivo).
-- ---------------------------------------------------------------------------
alter table gestor.tenant_branding
  add column if not exists secondary_color text
    check (secondary_color is null or secondary_color ~ '^#[0-9A-Fa-f]{6}$'),
  add column if not exists support_whatsapp text
    check (support_whatsapp is null or support_whatsapp ~ '^\+?[0-9]{10,15}$');

update gestor.tenant_branding b
set secondary_color = t.config #>> '{branding,secondaryColor}'
from gestor.platform_tenants t
where t.id = b.tenant_id
  and b.secondary_color is null
  and (t.config #>> '{branding,secondaryColor}') ~ '^#[0-9A-Fa-f]{6}$';

-- ---------------------------------------------------------------------------
-- Templates de vertical. Fonte única do assistente e da RPC. Para uma vertical nova
-- (ex.: juridico), basta uma entrada aqui; o código de template desconhecido cai no
-- caminho genérico de provision_yatta_tenant (produção bloqueada).
-- ---------------------------------------------------------------------------
create or replace function gestor.platform_vertical_templates()
returns jsonb
language sql
immutable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'patrimonio', jsonb_build_object(
      'label', 'Patrimônio e recebíveis',
      'verticalTemplateCode', 'ASSET_RECEIVABLES_V1',
      'planCode', 'BUSINESS_ASSETS',
      'productCode', 'GESTORFLOW',
      'modules', jsonb_build_array(
        'dashboard', 'customers', 'contracts', 'billing', 'assets', 'vehicle_sales', 'vehicle_rentals',
        'asset_expenses', 'receivable_schedules', 'public_payment_portal', 'client_portal', 'integrations',
        'imports', 'reports', 'audit', 'settings', 'customer_360', 'notifications', 'document_builder',
        'universal_billing'),
      'publicPaymentPortal', jsonb_build_object(
        'enabled', false, 'requireOtp', true, 'lookupIdentifiers', jsonb_build_array('CPF', 'CNPJ'),
        'allowedMethods', jsonb_build_array('PIX', 'BOLETO'), 'tokenMinutes', 15, 'maxAttempts', 5),
      'businessConfig', jsonb_build_object(
        'productionSalesBlocked', true, 'pricingApproved', false, 'legalDocumentsApproved', false,
        'migrationApproved', false)
    ),
    'luto', jsonb_build_object(
      'label', 'Planos funerários e benefícios',
      'verticalTemplateCode', 'FUNERAL_TELEMEDICINE_V1',
      'planCode', 'BUSINESS_VERTICAL',
      'productCode', 'GESTORFLOW',
      'modules', jsonb_build_array(
        'dashboard', 'customers', 'sales', 'sellers', 'catalog', 'contracts', 'billing', 'commissions',
        'telemedicine', 'funeral_assistance', 'client_portal', 'integrations', 'imports', 'reports',
        'audit', 'settings', 'customer_360', 'custom_fields', 'workflow_engine', 'notifications',
        'document_builder', 'universal_importer', 'universal_billing', 'public_payment_portal'),
      'publicPaymentPortal', jsonb_build_object(
        'enabled', false, 'requireOtp', true, 'lookupIdentifiers', jsonb_build_array('CPF'),
        'allowedMethods', jsonb_build_array('PIX', 'BOLETO'), 'tokenMinutes', 15, 'maxAttempts', 5),
      'businessConfig', jsonb_build_object(
        'productionSalesBlocked', true, 'pricingApproved', false, 'splitApproved', false,
        'commissionApproved', false, 'legalDocumentsApproved', false, 'migrationApproved', false)
    ),
    'juridico', jsonb_build_object(
      'label', 'Escritório de advocacia (em preparação)',
      'verticalTemplateCode', 'LEGAL_SERVICES_V1',
      'planCode', 'BUSINESS_VERTICAL',
      'productCode', 'GESTORFLOW',
      'modules', jsonb_build_array(
        'dashboard', 'customers', 'contracts', 'billing', 'client_portal', 'imports', 'reports',
        'audit', 'settings', 'customer_360', 'custom_fields', 'workflow_engine', 'notifications',
        'document_builder', 'universal_billing'),
      'publicPaymentPortal', jsonb_build_object(
        'enabled', false, 'requireOtp', true, 'lookupIdentifiers', jsonb_build_array('CPF', 'CNPJ'),
        'allowedMethods', jsonb_build_array('PIX', 'BOLETO'), 'tokenMinutes', 15, 'maxAttempts', 5),
      'businessConfig', jsonb_build_object(
        'productionSalesBlocked', true, 'pricingApproved', false, 'legalDocumentsApproved', false,
        'migrationApproved', false)
    )
  );
$$;

-- Código de template -> nome curto da vertical, usado no runtime.
create or replace function gestor_private.platform_vertical_of(p_template_code text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case upper(coalesce(p_template_code, ''))
    when 'ASSET_RECEIVABLES_V1' then 'patrimonio'
    when 'FUNERAL_TELEMEDICINE_V1' then 'luto'
    when 'LEGAL_SERVICES_V1' then 'juridico'
    when '' then 'generico'
    else lower(p_template_code)
  end;
$$;

-- ---------------------------------------------------------------------------
-- Autoridade e auditoria.
-- ---------------------------------------------------------------------------
-- SECURITY DEFINER (justificativa): lê gestor.platform_members (RLS) pela função de
-- plataforma já existente; recusa service_role e anon (precisa de usuário logado).
create or replace function gestor_private.platform_require_admin()
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null
     or coalesce(auth.role(), '') <> 'authenticated'
     or not gestor_private.is_platform_member(array['PLATFORM_OWNER', 'PLATFORM_ADMIN']) then
    raise exception 'platform_admin_required' using errcode = '42501';
  end if;
  return v_user;
end;
$$;

-- SECURITY DEFINER (justificativa): grava em gestor.audit_logs, que não tem escrita pela API.
create or replace function gestor_private.platform_audit(
  p_organization_id uuid,
  p_table_name text,
  p_record_id text,
  p_operation text,
  p_old jsonb,
  p_new jsonb,
  p_metadata jsonb
)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into gestor.audit_logs (
    organization_id, actor_profile_id, request_id, source, table_name, record_id, operation,
    old_data, new_data, metadata
  ) values (
    p_organization_id, auth.uid(),
    current_setting('request.headers', true)::jsonb ->> 'x-request-id',
    'PLATFORM_ADMIN', p_table_name, p_record_id, p_operation, p_old, p_new,
    coalesce(p_metadata, '{}'::jsonb)
  );
$$;

-- ---------------------------------------------------------------------------
-- Convite OWNER. Substitui o pendente do mesmo e-mail; com p_consume, consome na hora se o
-- usuário já existe com e-mail confirmado (mesma regra de gestor.command_create_organization_invitation).
-- ---------------------------------------------------------------------------
-- SECURITY DEFINER (justificativa): grava em gestor.organization_invitations, que só
-- aceita escrita pelos comandos; quem chama já passou por platform_require_admin ou é o seed.
create or replace function gestor_private.platform_issue_owner_invite(
  p_organization_id uuid,
  p_email text,
  p_expires_in_days integer,
  p_actor uuid,
  p_consume boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_days integer := coalesce(p_expires_in_days, 7);
  v_role_id uuid;
  v_invite gestor.organization_invitations;
  v_existing_user uuid;
begin
  if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'invalid email' using errcode = '22023';
  end if;
  if v_days < 1 or v_days > 30 then
    raise exception 'expiresInDays must be between 1 and 30' using errcode = '22023';
  end if;
  select r.id into v_role_id
  from gestor.roles r
  where r.organization_id = p_organization_id and r.code::text = 'OWNER';
  if v_role_id is null then
    raise exception 'OWNER role not found in organization' using errcode = 'P0002';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('org_invitation:' || p_organization_id::text || ':' || v_email, 0));

  update gestor.organization_invitations
  set revoked_at = timezone('utc', now()),
      revoked_by = case when exists (select 1 from gestor.profiles p where p.id = p_actor) then p_actor end
  where organization_id = p_organization_id
    and lower(email::text) = v_email
    and accepted_at is null
    and revoked_at is null;

  insert into gestor.organization_invitations (
    organization_id, email, role_id, expires_at, created_by, created_via
  ) values (
    p_organization_id, v_email, v_role_id,
    timezone('utc', now()) + make_interval(days => v_days),
    case when exists (select 1 from gestor.profiles p where p.id = p_actor) then p_actor end,
    case when p_actor is null then 'SERVICE' else 'COMMAND' end
  )
  returning * into v_invite;

  select au.id into v_existing_user
  from auth.users au
  where lower(au.email) = v_email and au.email_confirmed_at is not null
  limit 1;
  if v_existing_user is not null and p_consume then
    perform gestor_private.consume_organization_invitations(v_existing_user);
    select * into v_invite from gestor.organization_invitations where id = v_invite.id;
  end if;

  return jsonb_build_object(
    'invitationId', v_invite.id,
    'organizationId', v_invite.organization_id,
    'email', v_invite.email,
    'roleCode', 'OWNER',
    'expiresAt', v_invite.expires_at,
    'accepted', v_invite.accepted_at is not null
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- Núcleo de provisão (spec no formato de eva_client_seed_specs, mais "owner" opcional).
-- p_strict = true (assistente): slug, empresa, organização ou instância já existentes são
-- erro (nunca sobrescreve outro cliente). p_strict = false (seed): reaproveita o que
-- existe sem alterar, como register_eva_client sempre fez.
-- ---------------------------------------------------------------------------
-- SECURITY DEFINER (justificativa): escreve em gestor_private/private (registro central) e
-- em tabelas do gestor sem escrita pela API. Sem EXECUTE para os papéis da API: só é
-- chamado pelas RPCs com checagem de plataforma e pelo seed (dono do banco).
create or replace function gestor_private.platform_provision_core(
  p_operator_empresa_id uuid,
  p_spec jsonb,
  p_actor uuid,
  p_actor_role text,
  p_reason text,
  p_strict boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_product public.eva_products;
  v_client_slug text := p_spec #>> '{clientEmpresa,slug}';
  v_gestor_slug text := p_spec #>> '{gestor,slug}';
  v_registry jsonb := coalesce(p_spec -> 'registry', '{}'::jsonb);
  v_client_id uuid;
  v_org_id uuid;
  v_linked uuid;
  v_tenant_id uuid;
  v_gestor_tenant_id uuid;
  v_provisioned boolean := false;
  v_registered boolean := false;
  v_domain jsonb;
  v_invite jsonb;
begin
  if p_operator_empresa_id is null
     or not exists (select 1 from public.crm_empresas e where e.id = p_operator_empresa_id) then
    raise exception 'operator empresa not found' using errcode = 'P0002';
  end if;
  if v_client_slug is null or v_gestor_slug is null or v_registry ->> 'slug' is null then
    raise exception 'client spec incomplete' using errcode = '22023';
  end if;
  v_product := private.eva_product_canonical(p_spec ->> 'productCode');

  perform pg_advisory_xact_lock(hashtextextended('gestor_platform_provision:' || v_gestor_slug, 0));

  if p_strict and (
    exists (select 1 from public.crm_empresas e where e.slug = v_client_slug)
    or exists (select 1 from gestor.organizations o where o.slug::text = v_gestor_slug)
    or exists (select 1 from gestor.platform_tenants t where t.slug::text = v_gestor_slug)
    or exists (select 1 from private.eva_product_tenants t
               where t.product_id = v_product.id and t.slug = v_registry ->> 'slug')
  ) then
    raise exception 'tenant slug already exists' using errcode = '23505';
  end if;
  if p_strict and exists (
    select 1
    from jsonb_array_elements(coalesce(p_spec #> '{gestor,domains}', '[]'::jsonb)) as d(value)
    where exists (select 1 from gestor.tenant_domains td
                  where lower(td.hostname::text) = lower(d.value ->> 'hostname'))
       or exists (select 1 from private.eva_product_tenant_domains rd
                  where rd.hostname = lower(d.value ->> 'hostname'))
  ) then
    raise exception 'domain already in use' using errcode = '23505';
  end if;

  -- Empresa cliente (login único da EVA): sem membros; a equipe entra pelo convite.
  select e.id into v_client_id from public.crm_empresas e where e.slug = v_client_slug;
  if v_client_id is null then
    insert into public.crm_empresas (name, slug, active)
    values (p_spec #>> '{clientEmpresa,name}', v_client_slug, true)
    returning id into v_client_id;
  end if;

  -- Organização no gestor.
  select o.id, o.registry_tenant_id into v_org_id, v_linked
  from gestor.organizations o where o.slug::text = v_gestor_slug;
  if v_org_id is null then
    v_org_id := (gestor_private.provision_yatta_tenant(p_spec -> 'gestor') ->> 'organizationId')::uuid;
    v_provisioned := true;
    -- Nada roda sozinho até o dono ligar.
    update gestor.scheduled_jobs set enabled = false
    where organization_id = v_org_id and enabled;
    -- Campos de marca e dados legais que provision_yatta_tenant não grava.
    update gestor.tenant_branding b
    set secondary_color = coalesce(nullif(p_spec #>> '{gestor,branding,secondaryColor}', ''), b.secondary_color),
        support_whatsapp = coalesce(nullif(p_spec #>> '{gestor,branding,supportWhatsapp}', ''), b.support_whatsapp)
    where b.organization_id = v_org_id;
    if nullif(p_spec #>> '{legal,taxIdDigits}', '') is not null then
      update gestor.organizations o
      set tax_id_hash = encode(extensions.digest(p_spec #>> '{legal,taxIdDigits}', 'sha256'), 'hex'),
          tax_id_last4 = right(p_spec #>> '{legal,taxIdDigits}', 4)
      where o.id = v_org_id;
    end if;
  end if;
  select t.id into v_gestor_tenant_id from gestor.platform_tenants t where t.organization_id = v_org_id;

  -- Instância no registro central (desligada).
  select t.id into v_tenant_id
  from private.eva_product_tenants t
  where t.product_id = v_product.id
    and t.external_kind = 'gestor_organization'
    and t.external_ref = v_org_id::text;
  if v_tenant_id is null then
    insert into private.eva_product_tenants (
      product_id, operator_empresa_id, client_empresa_id, slug, display_name, status, enabled,
      external_kind, external_ref, branding, metadata, created_by
    ) values (
      v_product.id, p_operator_empresa_id, v_client_id, v_registry ->> 'slug', v_registry ->> 'displayName',
      'pilot', false, 'gestor_organization', v_org_id::text,
      coalesce(p_spec #> '{gestor,branding}', '{}'::jsonb), coalesce(v_registry -> 'metadata', '{}'::jsonb),
      case when exists (select 1 from auth.users u where u.id = p_actor) then p_actor end
    )
    returning id into v_tenant_id;
    v_registered := true;

    for v_domain in select value from jsonb_array_elements(coalesce(v_registry -> 'domains', '[]'::jsonb))
    loop
      insert into private.eva_product_tenant_domains (tenant_id, hostname, domain_type, is_primary)
      values (v_tenant_id, lower(v_domain ->> 'hostname'), v_domain ->> 'type',
        coalesce((v_domain ->> 'primary')::boolean, false))
      on conflict (hostname) do nothing;
    end loop;

    insert into private.eva_product_tenant_modules (tenant_id, module_code, enabled, source)
    select v_tenant_id, m.code, true, 'TEMPLATE'
    from jsonb_array_elements_text(coalesce(p_spec #> '{gestor,modules}', '[]'::jsonb)) as m(code)
    on conflict (tenant_id, module_code) do nothing;

    insert into private.eva_product_tenant_events (
      tenant_id, product_id, event_type, reason, after_state, actor_user_id, actor_role
    ) values (
      v_tenant_id, v_product.id, 'tenant.created', p_reason,
      private.eva_product_tenant_json(v_tenant_id, true),
      case when exists (select 1 from auth.users u where u.id = p_actor) then p_actor end,
      p_actor_role
    );
  end if;

  -- Ligação organização -> instância (mesma regra de gestor.command_link_registry_tenant).
  if v_linked is null then
    update gestor.organizations
    set registry_tenant_id = v_tenant_id, updated_at = timezone('utc', now())
    where id = v_org_id and registry_tenant_id is null;
  elsif v_linked <> v_tenant_id then
    raise exception 'organization already linked to another registry tenant' using errcode = '23505';
  end if;

  if nullif(p_spec #>> '{owner,email}', '') is not null then
    v_invite := gestor_private.platform_issue_owner_invite(
      v_org_id, p_spec #>> '{owner,email}',
      nullif(p_spec #>> '{owner,expiresInDays}', '')::integer, p_actor);
  end if;

  if v_provisioned and p_actor is not null then
    perform gestor_private.platform_audit(v_org_id, 'platform_tenants', v_gestor_tenant_id::text, 'INSERT',
      null, jsonb_build_object('slug', v_gestor_slug, 'registryTenantId', v_tenant_id, 'enabled', false),
      jsonb_build_object('action', 'platform.provision_tenant', 'reason', p_reason));
  end if;

  return jsonb_build_object(
    'productCode', v_product.code,
    'clientEmpresaId', v_client_id,
    'organizationId', v_org_id,
    'tenantId', v_gestor_tenant_id,
    'tenantSlug', v_gestor_slug,
    'registryTenantId', v_tenant_id,
    'enabled', false,
    'provisioned', v_provisioned,
    'registered', v_registered,
    'invitation', v_invite
  );
end;
$$;

-- Seed fixo: agora um wrapper do núcleo, com o mesmo comportamento (idempotente, sem convite
-- quando a spec não traz "owner").
create or replace function gestor_private.register_eva_client(p_operator_empresa_id uuid, p_spec jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select gestor_private.platform_provision_core(
    p_operator_empresa_id, p_spec, null, 'migration',
    'Cliente inicial do GestorFlow registrado pela migration gestorflow_clientes_20261023 (desligado).',
    false);
$$;

-- ---------------------------------------------------------------------------
-- RPCs da plataforma.
-- ---------------------------------------------------------------------------

-- payload: {
--   vertical: 'patrimonio' | 'luto' | 'juridico', slug, displayName, reason,
--   legal: {legalName, tradeName?, taxId?},
--   brand?: {name?, shortName?, logoUrl?, primaryColor?, secondaryColor?},
--   support?: {email?, whatsapp?},
--   modules?: text[] (subconjunto do template; padrão: todos do template),
--   domains?: [{hostname, kind: APP|PORTAL|ONBOARDING|PAYMENT_PORTAL, primary?}],
--   owner?: {email, expiresInDays?},
--   operatorEmpresaId? (padrão: MobiMedical), idempotencyKey?
-- }
-- SECURITY DEFINER (justificativa): chama o núcleo, que escreve no registro central (schema
-- private, sem USAGE para authenticated). Checa platform admin antes de qualquer escrita.
create or replace function gestor.platform_provision_tenant(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := gestor_private.platform_require_admin();
  v_payload jsonb := coalesce(payload, '{}'::jsonb);
  v_vertical text := lower(btrim(coalesce(v_payload ->> 'vertical', '')));
  v_template jsonb;
  v_slug text := lower(btrim(coalesce(v_payload ->> 'slug', '')));
  v_display text := btrim(coalesce(v_payload ->> 'displayName', ''));
  v_reason text := btrim(coalesce(v_payload ->> 'reason', ''));
  v_legal_name text := btrim(coalesce(v_payload #>> '{legal,legalName}', ''));
  v_trade_name text;
  v_tax_id text := regexp_replace(coalesce(v_payload #>> '{legal,taxId}', ''), '[^0-9]', '', 'g');
  v_brand jsonb := coalesce(v_payload -> 'brand', '{}'::jsonb);
  v_primary text;
  v_secondary text;
  v_support_email text := nullif(lower(btrim(coalesce(v_payload #>> '{support,email}', ''))), '');
  v_support_whatsapp text := nullif(regexp_replace(coalesce(v_payload #>> '{support,whatsapp}', ''), '[^0-9+]', '', 'g'), '');
  v_modules jsonb;
  v_domains jsonb := '[]'::jsonb;
  v_registry_domains jsonb := '[]'::jsonb;
  v_domain jsonb;
  v_host text;
  v_kind text;
  v_operator uuid;
  v_idem text := nullif(btrim(coalesce(v_payload ->> 'idempotencyKey', '')), '');
  v_run gestor.tenant_provisioning_runs;
  v_spec jsonb;
  v_result jsonb;
begin
  if jsonb_typeof(v_payload) <> 'object' then
    raise exception 'payload must be an object' using errcode = '22023';
  end if;

  if v_idem is not null then
    select * into v_run from gestor.tenant_provisioning_runs r where r.idempotency_key = v_idem;
    if v_run.id is not null and v_run.status = 'SUCCEEDED' then
      return v_run.result || jsonb_build_object('replayed', true);
    end if;
  end if;

  v_template := gestor.platform_vertical_templates() -> v_vertical;
  if v_template is null then
    raise exception 'unknown vertical' using errcode = '22023';
  end if;
  if v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' or char_length(v_slug) > 60 then
    raise exception 'invalid slug' using errcode = '22023';
  end if;
  if char_length(v_display) not between 2 and 160 then
    raise exception 'invalid displayName' using errcode = '22023';
  end if;
  if char_length(v_reason) < 3 or char_length(v_reason) > 500 then
    raise exception 'reason required' using errcode = '22023';
  end if;
  if char_length(v_legal_name) < 2 then
    raise exception 'legal.legalName required' using errcode = '22023';
  end if;
  v_trade_name := coalesce(nullif(btrim(coalesce(v_payload #>> '{legal,tradeName}', '')), ''), v_display);
  if v_tax_id <> '' and char_length(v_tax_id) not in (11, 14) then
    raise exception 'invalid legal.taxId' using errcode = '22023';
  end if;

  v_primary := coalesce(nullif(v_brand ->> 'primaryColor', ''), '#101A2E');
  v_secondary := coalesce(nullif(v_brand ->> 'secondaryColor', ''), '#3156D3');
  if v_primary !~ '^#[0-9A-Fa-f]{6}$' or v_secondary !~ '^#[0-9A-Fa-f]{6}$' then
    raise exception 'invalid brand color' using errcode = '22023';
  end if;
  if nullif(v_brand ->> 'logoUrl', '') is not null and (v_brand ->> 'logoUrl') !~ '^https://' then
    raise exception 'logoUrl must be https' using errcode = '22023';
  end if;
  if v_support_email is not null and v_support_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'invalid support.email' using errcode = '22023';
  end if;
  if v_support_whatsapp is not null and v_support_whatsapp !~ '^\+?[0-9]{10,15}$' then
    raise exception 'invalid support.whatsapp' using errcode = '22023';
  end if;

  -- Módulos: subconjunto do template.
  if v_payload ? 'modules' then
    if jsonb_typeof(v_payload -> 'modules') <> 'array' or exists (
      select 1 from jsonb_array_elements_text(v_payload -> 'modules') m(code)
      where not (v_template -> 'modules') ? m.code
    ) then
      raise exception 'modules must be a subset of the vertical template' using errcode = '22023';
    end if;
    select coalesce(jsonb_agg(distinct m.code), '[]'::jsonb) into v_modules
    from jsonb_array_elements_text(v_payload -> 'modules') m(code);
  else
    v_modules := v_template -> 'modules';
  end if;

  -- Domínios.
  for v_domain in select value from jsonb_array_elements(coalesce(v_payload -> 'domains', '[]'::jsonb))
  loop
    v_host := lower(btrim(coalesce(v_domain ->> 'hostname', '')));
    v_kind := upper(coalesce(nullif(v_domain ->> 'kind', ''), 'APP'));
    if v_host !~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$' or char_length(v_host) > 253 then
      raise exception 'invalid hostname' using errcode = '22023';
    end if;
    if v_kind not in ('APP', 'PORTAL', 'ONBOARDING', 'PAYMENT_PORTAL') then
      raise exception 'invalid domain kind' using errcode = '22023';
    end if;
    v_domains := v_domains || jsonb_build_array(jsonb_build_object(
      'hostname', v_host, 'kind', v_kind, 'primary', coalesce((v_domain ->> 'primary')::boolean,
        not v_domains @> jsonb_build_array(jsonb_build_object('kind', v_kind)))));
    if v_kind <> 'PAYMENT_PORTAL' then
      v_registry_domains := v_registry_domains || jsonb_build_array(jsonb_build_object(
        'hostname', v_host, 'type', v_kind, 'primary', coalesce((v_domain ->> 'primary')::boolean,
          not v_registry_domains @> jsonb_build_array(jsonb_build_object('type', v_kind)))));
    end if;
  end loop;

  begin
    v_operator := nullif(v_payload ->> 'operatorEmpresaId', '')::uuid;
  exception when invalid_text_representation then
    raise exception 'invalid operatorEmpresaId' using errcode = '22023';
  end;
  v_operator := coalesce(v_operator, gestor_private.eva_clients_operator());
  if v_operator is null then
    raise exception 'operator empresa not found' using errcode = 'P0002';
  end if;

  v_spec := jsonb_build_object(
    'productCode', v_template ->> 'productCode',
    'clientEmpresa', jsonb_build_object('slug', v_slug, 'name', v_display),
    'registry', jsonb_build_object(
      'slug', v_slug,
      'displayName', v_display,
      'domains', v_registry_domains,
      'metadata', jsonb_build_object(
        'source', 'platform_provision_tenant',
        'vertical', v_vertical,
        'gestorTenantSlug', v_slug,
        'taxIdLast4', nullif(right(v_tax_id, 4), ''),
        'supportEmail', v_support_email)
    ),
    'legal', jsonb_build_object('taxIdDigits', nullif(v_tax_id, '')),
    'owner', v_payload -> 'owner',
    'gestor', jsonb_build_object(
      'schemaVersion', 1,
      'slug', v_slug,
      'product', jsonb_build_object(
        'code', 'YATTA_GESTOR_NEGOCIOS',
        'planCode', v_template ->> 'planCode',
        'verticalTemplateCode', v_template ->> 'verticalTemplateCode',
        'releaseChannel', 'pilot',
        'commercialProductCode', v_template ->> 'productCode'),
      'organization', jsonb_build_object(
        'legalName', v_legal_name, 'tradeName', v_trade_name,
        'timezone', 'America/Sao_Paulo', 'locale', 'pt-BR', 'currency', 'BRL'),
      'units', jsonb_build_array(jsonb_build_object(
        'code', 'MATRIZ', 'name', 'Unidade Principal', 'timezone', 'America/Sao_Paulo')),
      'branding', jsonb_build_object(
        'productName', coalesce(nullif(btrim(coalesce(v_brand ->> 'name', '')), ''), v_display),
        'shortName', coalesce(nullif(btrim(coalesce(v_brand ->> 'shortName', '')), ''), v_display),
        'logoUrl', nullif(v_brand ->> 'logoUrl', ''),
        'primaryColor', v_primary,
        'secondaryColor', v_secondary,
        'accentColor', '#B89245',
        'backgroundColor', '#F4F6FA',
        'supportEmail', v_support_email,
        'supportPhone', v_support_whatsapp,
        'supportWhatsapp', v_support_whatsapp),
      'domains', v_domains,
      'modules', v_modules,
      'integrations', jsonb_build_object(
        'asaas', jsonb_build_object('mode', 'SANDBOX', 'enabled', false),
        'eva', jsonb_build_object('mode', 'FAKE', 'enabled', false),
        'mobimedical', jsonb_build_object('mode', 'FAKE', 'enabled', false),
        'signature', jsonb_build_object('mode', 'FAKE', 'enabled', false)),
      'publicPaymentPortal', v_template -> 'publicPaymentPortal',
      'businessConfig', v_template -> 'businessConfig')
  );

  perform set_config('gestor_private.audit_source', 'PLATFORM_ADMIN', true);
  v_result := gestor_private.platform_provision_core(v_operator, v_spec, v_actor, 'platform_admin', v_reason, true);

  insert into gestor.tenant_provisioning_runs (
    tenant_id, requested_slug, template_code, template_version, idempotency_key, status, plan,
    result, started_at, completed_at, requested_by
  ) values (
    (v_result ->> 'tenantId')::uuid, v_slug, v_template ->> 'verticalTemplateCode', 1,
    coalesce(v_idem, 'platform:' || v_slug || ':' || gen_random_uuid()::text), 'SUCCEEDED',
    v_spec - 'legal', v_result, timezone('utc', now()), timezone('utc', now()),
    case when exists (select 1 from gestor.profiles p where p.id = v_actor) then v_actor end
  );

  return v_result;
end;
$$;

-- Liga/desliga a instância do cliente no registro central. p_tenant_id = gestor.platform_tenants.id.
-- Ligar exige instância não encerrada; o produto ainda depende de private.eva_product_switches.
-- SECURITY DEFINER (justificativa): altera private.eva_product_tenants (sem USAGE para
-- authenticated) depois da checagem de platform admin.
create or replace function gestor.platform_set_tenant_enabled(
  p_tenant_id uuid,
  p_enabled boolean,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := gestor_private.platform_require_admin();
  v_org gestor.organizations;
  v_registry private.eva_product_tenants;
  v_before jsonb;
begin
  if p_enabled is null then
    raise exception 'enabled required' using errcode = '22023';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) not between 3 and 500 then
    raise exception 'reason required' using errcode = '22023';
  end if;
  select o.* into v_org
  from gestor.platform_tenants t
  join gestor.organizations o on o.id = t.organization_id
  where t.id = p_tenant_id;
  if v_org.id is null then
    raise exception 'tenant not found' using errcode = 'P0002';
  end if;
  if v_org.registry_tenant_id is null then
    raise exception 'tenant not linked to registry' using errcode = '55000';
  end if;
  select * into v_registry from private.eva_product_tenants where id = v_org.registry_tenant_id for update;
  if p_enabled and v_registry.status = 'closed' then
    raise exception 'eva_product_tenant_closed' using errcode = '55000';
  end if;

  v_before := private.eva_product_tenant_json(v_registry.id, true);
  if v_registry.enabled is distinct from p_enabled then
    update private.eva_product_tenants set enabled = p_enabled where id = v_registry.id;
    insert into private.eva_product_tenant_events (
      tenant_id, product_id, event_type, reason, before_state, after_state, actor_user_id, actor_role
    ) values (
      v_registry.id, v_registry.product_id,
      case when p_enabled then 'tenant.switched_on' else 'tenant.switched_off' end,
      btrim(p_reason), v_before, private.eva_product_tenant_json(v_registry.id, true),
      v_actor, 'platform_admin'
    );
    perform gestor_private.platform_audit(v_org.id, 'platform_tenants', p_tenant_id::text, 'STATE_TRANSITION',
      jsonb_build_object('enabled', v_registry.enabled), jsonb_build_object('enabled', p_enabled),
      jsonb_build_object('action', 'platform.set_tenant_enabled', 'reason', btrim(p_reason)));
  end if;

  return jsonb_build_object(
    'tenantId', p_tenant_id,
    'registryTenantId', v_registry.id,
    'enabled', p_enabled,
    'open', private.eva_product_tenant_is_open(v_registry.id)
  );
end;
$$;

-- As Edge Functions com chave de serviço não passam por has_permission: conferem aqui se a
-- instância da organização está aberta. Mesma regra das funções de vínculo.
-- SECURITY DEFINER (justificativa): lê o registro central (schema private); EXECUTE só para
-- service_role e devolve só verdadeiro ou falso.
create or replace function gestor.tenant_instance_open(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select gestor_private.registry_tenant_open(target_organization_id);
$$;

-- Reemite o convite OWNER. Sem e-mail: usa o do último convite OWNER não aceito da organização.
-- Com OWNER ativo é recusado: reenvio não troca dono. E-mail diferente do último convite
-- fica pendente (não consome): ninguém vira OWNER na hora por um e-mail digitado aqui.
-- SECURITY DEFINER (justificativa): lê e grava gestor.organization_invitations (escrita só por
-- comando) depois da checagem de platform admin.
create or replace function gestor.platform_resend_owner_invite(
  p_tenant_id uuid,
  p_email text default null,
  p_expires_in_days integer default 7
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := gestor_private.platform_require_admin();
  v_org_id uuid;
  v_email text := nullif(lower(btrim(coalesce(p_email, ''))), '');
  v_last_email text;
  v_invite jsonb;
begin
  select t.organization_id into v_org_id from gestor.platform_tenants t where t.id = p_tenant_id;
  if v_org_id is null then
    raise exception 'tenant not found' using errcode = 'P0002';
  end if;
  if exists (
    select 1
    from gestor.organization_memberships m
    join gestor.membership_roles mr on mr.membership_id = m.id
    join gestor.roles r on r.id = mr.role_id
    where m.organization_id = v_org_id and m.status = 'ACTIVE'
      and r.organization_id = v_org_id and r.code::text = 'OWNER'
  ) then
    raise exception 'organization already has an active owner' using errcode = '55000';
  end if;
  select lower(i.email::text) into v_last_email
  from gestor.organization_invitations i
  join gestor.roles r on r.id = i.role_id
  where i.organization_id = v_org_id and r.code::text = 'OWNER' and i.accepted_at is null
  order by i.created_at desc
  limit 1;
  v_email := coalesce(v_email, v_last_email);
  if v_email is null then
    raise exception 'owner email required' using errcode = '22023';
  end if;

  v_invite := gestor_private.platform_issue_owner_invite(v_org_id, v_email, p_expires_in_days, v_actor,
    v_email is not distinct from v_last_email);
  perform gestor_private.platform_audit(v_org_id, 'organization_invitations', v_invite ->> 'invitationId', 'INSERT',
    null, v_invite, jsonb_build_object('action', 'platform.resend_owner_invite'));
  return v_invite;
end;
$$;

-- Inclui/atualiza (p_remove = false) ou remove um domínio do tenant. Hostname de outro
-- tenant é erro. PAYMENT_PORTAL fica só no gestor (o registro não tem esse tipo).
-- SECURITY DEFINER (justificativa): grava gestor.tenant_domains e o espelho em
-- private.eva_product_tenant_domains depois da checagem de platform admin.
create or replace function gestor.platform_set_tenant_domain(
  p_tenant_id uuid,
  p_hostname text,
  p_kind text default 'APP',
  p_primary boolean default true,
  p_remove boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := gestor_private.platform_require_admin();
  v_tenant gestor.platform_tenants;
  v_registry_id uuid;
  v_host text := lower(btrim(coalesce(p_hostname, '')));
  v_kind text := upper(coalesce(nullif(p_kind, ''), 'APP'));
  v_owner uuid;
begin
  select * into v_tenant from gestor.platform_tenants t where t.id = p_tenant_id;
  if v_tenant.id is null then
    raise exception 'tenant not found' using errcode = 'P0002';
  end if;
  if v_host !~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$' or char_length(v_host) > 253 then
    raise exception 'invalid hostname' using errcode = '22023';
  end if;
  if v_kind not in ('APP', 'PORTAL', 'ONBOARDING', 'PAYMENT_PORTAL') then
    raise exception 'invalid domain kind' using errcode = '22023';
  end if;
  select o.registry_tenant_id into v_registry_id from gestor.organizations o where o.id = v_tenant.organization_id;

  select d.tenant_id into v_owner from gestor.tenant_domains d where lower(d.hostname::text) = v_host;
  if v_owner is not null and v_owner <> v_tenant.id then
    raise exception 'domain already in use' using errcode = '23505';
  end if;
  if exists (select 1 from private.eva_product_tenant_domains rd
             where rd.hostname = v_host and rd.tenant_id is distinct from v_registry_id) then
    raise exception 'domain already in use' using errcode = '23505';
  end if;

  if p_remove then
    delete from gestor.tenant_domains where lower(hostname::text) = v_host and tenant_id = v_tenant.id;
    delete from private.eva_product_tenant_domains where hostname = v_host and tenant_id = v_registry_id;
  else
    if coalesce(p_primary, false) then
      update gestor.tenant_domains set is_primary = false
      where tenant_id = v_tenant.id and domain_type = v_kind and lower(hostname::text) <> v_host;
    end if;
    insert into gestor.tenant_domains (tenant_id, organization_id, hostname, domain_type, is_primary,
      verification_status, tls_status)
    values (v_tenant.id, v_tenant.organization_id, v_host, v_kind, coalesce(p_primary, false), 'PENDING', 'PENDING')
    on conflict (hostname) do update
    set domain_type = excluded.domain_type, is_primary = excluded.is_primary;

    if v_registry_id is not null and v_kind <> 'PAYMENT_PORTAL' then
      if coalesce(p_primary, false) then
        update private.eva_product_tenant_domains set is_primary = false
        where tenant_id = v_registry_id and domain_type = v_kind and hostname <> v_host;
      end if;
      insert into private.eva_product_tenant_domains (tenant_id, hostname, domain_type, is_primary)
      values (v_registry_id, v_host, v_kind, coalesce(p_primary, false))
      on conflict (hostname) do update
      set domain_type = excluded.domain_type, is_primary = excluded.is_primary, updated_at = now();
    end if;
  end if;

  perform gestor_private.platform_audit(v_tenant.organization_id, 'tenant_domains', v_host,
    case when p_remove then 'DELETE' else 'INSERT' end, null,
    jsonb_build_object('hostname', v_host, 'kind', v_kind, 'primary', coalesce(p_primary, false)),
    jsonb_build_object('action', 'platform.set_tenant_domain'));

  return jsonb_build_object('tenantId', v_tenant.id, 'hostname', v_host, 'kind', v_kind,
    'primary', coalesce(p_primary, false), 'removed', coalesce(p_remove, false));
end;
$$;

-- Lista para o assistente: tenant, vertical, ligado/aberto, domínios e último convite OWNER.
-- SECURITY DEFINER (justificativa): junta o registro central (schema private) depois da
-- checagem de platform admin.
create or replace function gestor.platform_list_tenants()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform gestor_private.platform_require_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'tenantId', t.id,
      'organizationId', o.id,
      'slug', t.slug::text,
      'displayName', coalesce(r.display_name, b.tenant_name, o.trade_name),
      'vertical', gestor_private.platform_vertical_of(t.vertical_template_code),
      'status', t.status,
      'releaseChannel', t.release_channel,
      'provisionedAt', t.provisioned_at,
      'registryTenantId', r.id,
      'registryStatus', r.status,
      'enabled', coalesce(r.enabled, false),
      'open', coalesce(private.eva_product_tenant_is_open(r.id), false),
      'domains', coalesce((
        select jsonb_agg(jsonb_build_object('hostname', d.hostname::text, 'kind', d.domain_type,
          'primary', d.is_primary, 'verification', d.verification_status) order by d.domain_type, d.hostname)
        from gestor.tenant_domains d where d.tenant_id = t.id), '[]'::jsonb),
      'modulesEnabled', (select count(*) from gestor.tenant_module_entitlements e
                         where e.tenant_id = t.id and e.enabled),
      'ownerInvite', (
        select jsonb_build_object('email', i.email::text, 'expiresAt', i.expires_at,
          'state', case
            when i.accepted_at is not null then 'ACCEPTED'
            when i.revoked_at is not null then 'REVOKED'
            when i.expires_at <= timezone('utc', now()) then 'EXPIRED'
            else 'PENDING' end)
        from gestor.organization_invitations i
        join gestor.roles ro on ro.id = i.role_id
        where i.organization_id = o.id and ro.code::text = 'OWNER'
        order by i.created_at desc
        limit 1)
    ) order by t.slug)
    from gestor.platform_tenants t
    join gestor.organizations o on o.id = t.organization_id
    left join gestor.tenant_branding b on b.tenant_id = t.id
    left join private.eva_product_tenants r on r.id = o.registry_tenant_id
  ), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- Contrato público com o runtime (CONTRATO-TENANT-RUNTIME.md).
-- ---------------------------------------------------------------------------
-- SECURITY DEFINER (justificativa): anon não lê gestor.tenant_domains/tenant_branding (RLS)
-- nem o registro central; a função devolve só o recorte público da marca.
-- padrao-eva: definer-anon o runtime resolve a marca pelo host antes do login; só dado público, null se host desconhecido ou tenant desligado.
create or replace function gestor.get_tenant_runtime(p_host text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with host as (
    select regexp_replace(regexp_replace(lower(btrim(coalesce(p_host, ''))), ':[0-9]+$', ''), '\.$', '') as name
  )
  select jsonb_build_object(
    'tenant_slug', t.slug::text,
    'vertical', gestor_private.platform_vertical_of(t.vertical_template_code),
    'brand', jsonb_build_object(
      'name', coalesce(b.product_name, b.tenant_name, o.trade_name),
      'logo_url', b.logo_url,
      'primary_color', coalesce(b.primary_color, '#101A2E'),
      'secondary_color', coalesce(b.secondary_color, '#3156D3')
    ),
    'modules', coalesce((
      select to_jsonb(array_agg(e.module_code::text order by e.module_code::text))
      from gestor.tenant_module_entitlements e
      where e.tenant_id = t.id and e.enabled
        and not exists (select 1 from private.eva_product_tenant_modules rm
                        where rm.tenant_id = o.registry_tenant_id
                          and rm.module_code = e.module_code::text and not rm.enabled)
    ), '[]'::jsonb),
    'support', jsonb_build_object(
      'email', b.support_email::text,
      'whatsapp', coalesce(b.support_whatsapp, b.support_phone)
    )
  )
  from host h
  join gestor.tenant_domains d on lower(d.hostname::text) = h.name
  join gestor.platform_tenants t on t.id = d.tenant_id
  join gestor.organizations o on o.id = t.organization_id
  left join gestor.tenant_branding b on b.tenant_id = t.id
  where char_length(h.name) between 3 and 253
    and d.verification_status <> 'DISABLED'
    and t.status in ('ACTIVE', 'TRIAL')
    and o.status = 'ACTIVE'
    and o.registry_tenant_id is not null
    and private.eva_product_tenant_is_open(o.registry_tenant_id)
  limit 1;
$$;

-- ---------------------------------------------------------------------------
-- Privilégios.
-- ---------------------------------------------------------------------------
revoke all on function gestor.platform_vertical_templates() from public, anon;
revoke all on function gestor_private.platform_vertical_of(text) from public, anon, authenticated;
revoke all on function gestor_private.platform_require_admin() from public, anon, authenticated, service_role;
revoke all on function gestor_private.platform_audit(uuid, text, text, text, jsonb, jsonb, jsonb)
  from public, anon, authenticated, service_role;
revoke all on function gestor_private.platform_issue_owner_invite(uuid, text, integer, uuid, boolean)
  from public, anon, authenticated, service_role;
revoke all on function gestor_private.platform_provision_core(uuid, jsonb, uuid, text, text, boolean)
  from public, anon, authenticated, service_role;
revoke all on function gestor_private.register_eva_client(uuid, jsonb) from public, anon, authenticated, service_role;
revoke all on function gestor.platform_provision_tenant(jsonb) from public, anon, service_role;
revoke all on function gestor.platform_set_tenant_enabled(uuid, boolean, text) from public, anon, service_role;
revoke all on function gestor.platform_resend_owner_invite(uuid, text, integer) from public, anon, service_role;
revoke all on function gestor.platform_set_tenant_domain(uuid, text, text, boolean, boolean) from public, anon, service_role;
revoke all on function gestor.platform_list_tenants() from public, anon, service_role;
revoke all on function gestor.get_tenant_runtime(text) from public;
revoke all on function gestor.tenant_instance_open(uuid) from public, anon, authenticated;

grant execute on function gestor.platform_vertical_templates() to authenticated;
grant execute on function gestor.platform_provision_tenant(jsonb) to authenticated;
grant execute on function gestor.platform_set_tenant_enabled(uuid, boolean, text) to authenticated;
grant execute on function gestor.platform_resend_owner_invite(uuid, text, integer) to authenticated;
grant execute on function gestor.platform_set_tenant_domain(uuid, text, text, boolean, boolean) to authenticated;
grant execute on function gestor.platform_list_tenants() to authenticated;
grant execute on function gestor.get_tenant_runtime(text) to anon, authenticated, service_role;
grant execute on function gestor.tenant_instance_open(uuid) to service_role;

comment on function gestor.platform_provision_tenant(jsonb) is
  'Cria cliente do GestorFlow a partir de template de vertical, desligado. Só platform admin (PLATFORM_OWNER/ADMIN) logado.';
comment on function gestor.get_tenant_runtime(text) is
  'Contrato público com o runtime: marca, vertical, módulos e suporte do tenant do host. Null se desconhecido ou desligado.';

commit;
