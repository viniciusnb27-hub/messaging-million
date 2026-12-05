-- gestorflow_clientes_20261023: Celomar e Luto (Cruzeiro Life) prontos no banco da EVA.
--
-- Registra os dois primeiros clientes do GestorFlow logo depois do deploy único:
--   * empresa cliente em public.crm_empresas (login único da EVA);
--   * organização no schema gestor pela provisão real (gestor_private.provision_yatta_tenant),
--     com marca, unidade, papéis, módulos e domínios;
--   * instância no registro central (private.eva_product_tenants): Celomar no GESTORFLOW,
--     Luto no CRUZEIRO_LIFE, operadora MobiMedical, com domínios, módulos e histórico;
--   * organização ligada à instância (gestor.organizations.registry_tenant_id).
--
-- Tudo nasce FECHADO: instância "pilot" com enabled = false e sem linha em
-- private.eva_product_switches. Como a organização já nasce ligada ao registro, ninguém
-- entra no sistema do cliente até o dono ligar a instância e o produto (comandos no PR).
-- Padrões seguros enquanto o cliente não decide (Luto: 44 perguntas em aberto):
--   * integrações (Asaas, EVA, MobiMedical, assinatura) desligadas, Asaas em
--     SANDBOX; sem linha em organization_payment_settings = cobrança MANUAL;
--   * segunda via pública (public_payment_portal) desligada;
--   * todas as rotinas (gestor.scheduled_jobs) das duas empresas desligadas;
--   * nenhum convite, usuário, e-mail, WhatsApp, cobrança ou chamada externa;
--   * Luto só com o endereço de testes (luto-teste.yattatecnologia.com); os domínios
--     lutocruzeirodosul.com.br esperam o cliente.
--
-- Operadora: MobiMedical (a EVA abre numa empresa só, #661; a Yatta Tecnologia sai no #688).
-- Banco vazio (local, CI, homologação antes do seed): a migration só avisa e não registra
-- nada; o pgTAP gestor_clientes_celomar_luto chama a mesma função com uma operadora de teste.
-- Banco com empresas e sem a MobiMedical: a migration falha, para o deploy não passar sem
-- registrar Celomar e Luto.
-- Idempotente: empresa, organização e instância já existentes não são alteradas.
--
-- gestor_private.register_eva_client é SECURITY INVOKER e sem EXECUTE para os papéis da
-- API: só quem é dono do banco (migration, SQL do painel) chama.

begin;

-- Clientes iniciais. Fonte: products/super-gestor/tenants/celomar-patrimonio.json e
-- luto-cruzeiro.json, com os padrões seguros acima.
create or replace function gestor_private.eva_client_seed_specs()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_array(
    jsonb_build_object(
      'productCode', 'GESTORFLOW',
      'clientEmpresa', jsonb_build_object('slug', 'celomar-automoveis', 'name', 'Celomar Automóveis'),
      'registry', jsonb_build_object(
        'slug', 'celomar',
        'displayName', 'Celomar Automóveis',
        'domains', jsonb_build_array(
          jsonb_build_object('hostname', 'gestao.celomarautomoveis.com', 'type', 'APP', 'primary', true),
          jsonb_build_object('hostname', 'celomarautomoveis.com', 'type', 'PORTAL', 'primary', true)
        ),
        'metadata', jsonb_build_object(
          'seed', 'gestorflow_clientes_20261023',
          'gestorTenantSlug', 'celomar-patrimonio',
          'pendingDecisions', jsonb_build_array(
            'Razão social, CNPJ, e-mail e telefone de suporte',
            'E-mail do dono (convite OWNER)',
            'Conta Asaas própria no CNPJ do Celomar (hoje sem gateway: MANUAL)',
            'Aprovação jurídica dos contratos de venda parcelada e locação',
            'Segunda via pública com código por WhatsApp/e-mail'
          )
        )
      ),
      'gestor', jsonb_build_object(
        'schemaVersion', 1,
        'slug', 'celomar-patrimonio',
        'product', jsonb_build_object(
          'code', 'YATTA_GESTOR_NEGOCIOS',
          'planCode', 'BUSINESS_ASSETS',
          'verticalTemplateCode', 'ASSET_RECEIVABLES_V1',
          'releaseChannel', 'pilot',
          'commercialProductCode', 'GESTORFLOW'
        ),
        'organization', jsonb_build_object(
          'legalName', 'A DEFINIR — OPERAÇÃO CELOMAR',
          'tradeName', 'Celomar Patrimônio e Recebíveis',
          'timezone', 'America/Sao_Paulo',
          'locale', 'pt-BR',
          'currency', 'BRL'
        ),
        'units', jsonb_build_array(jsonb_build_object(
          'code', 'MATRIZ', 'name', 'Unidade Principal', 'timezone', 'America/Sao_Paulo')),
        'branding', jsonb_build_object(
          'productName', 'Celomar — Patrimônio e Recebíveis',
          'shortName', 'Celomar',
          'primaryColor', '#101A2E',
          'secondaryColor', '#3156D3',
          'accentColor', '#B89245',
          'backgroundColor', '#F4F6FA'
        ),
        -- PAYMENT_PORTAL por último: tenant_domains tem hostname único e a régua usa o
        -- último tipo gravado no link da segunda via.
        'domains', jsonb_build_array(
          jsonb_build_object('hostname', 'gestao.celomarautomoveis.com', 'kind', 'APP', 'primary', true),
          jsonb_build_object('hostname', 'celomarautomoveis.com', 'kind', 'PORTAL', 'primary', true),
          jsonb_build_object('hostname', 'gestao.celomarautomoveis.com', 'kind', 'PAYMENT_PORTAL', 'primary', true)
        ),
        'modules', jsonb_build_array(
          'dashboard', 'customers', 'contracts', 'billing', 'assets', 'vehicle_sales', 'vehicle_rentals',
          'asset_expenses', 'receivable_schedules', 'public_payment_portal', 'client_portal', 'integrations',
          'imports', 'reports', 'audit', 'settings', 'customer_360', 'notifications', 'document_builder',
          'universal_billing'
        ),
        'integrations', jsonb_build_object(
          'asaas', jsonb_build_object('mode', 'SANDBOX', 'enabled', false),
          'eva', jsonb_build_object('mode', 'FAKE', 'enabled', false),
          'mobimedical', jsonb_build_object('mode', 'FAKE', 'enabled', false),
          'signature', jsonb_build_object('mode', 'FAKE', 'enabled', false)
        ),
        'publicPaymentPortal', jsonb_build_object(
          'enabled', false, 'requireOtp', true, 'lookupIdentifiers', jsonb_build_array('CPF', 'CNPJ'),
          'allowedMethods', jsonb_build_array('PIX', 'BOLETO'), 'tokenMinutes', 15, 'maxAttempts', 5),
        'businessConfig', jsonb_build_object(
          'productionSalesBlocked', true, 'pricingApproved', false, 'legalDocumentsApproved', false,
          'migrationApproved', false)
      )
    ),
    jsonb_build_object(
      'productCode', 'CRUZEIRO_LIFE',
      'clientEmpresa', jsonb_build_object('slug', 'luto-cruzeiro-do-sul', 'name', 'Luto Cruzeiro do Sul'),
      'registry', jsonb_build_object(
        'slug', 'luto-cruzeiro',
        'displayName', 'Luto Cruzeiro do Sul',
        'domains', jsonb_build_array(
          jsonb_build_object('hostname', 'luto-teste.yattatecnologia.com', 'type', 'APP', 'primary', true)
        ),
        'metadata', jsonb_build_object(
          'seed', 'gestorflow_clientes_20261023',
          'gestorTenantSlug', 'luto-cruzeiro',
          'questionnaire', 'products/super-gestor/client-intake/luto-cruzeiro-open-decisions.md',
          'pendingDecisions', jsonb_build_array(
            'Preço, adesão, manutenção, vencimento e carência (perguntas 1 a 5)',
            'Coberturas, dependentes, reajuste, atraso, inadimplência e cancelamento (6 a 11)',
            'Formas de pagamento, conta Asaas da Luto, avulsas e nota fiscal (12 a 15)',
            'Telemedicina: venda, preço por vida, consentimento e carteira atual (16 a 19)',
            'Taxas, comissão, vendedores e canal de venda (20 a 23)',
            'Carteira atual e migração (24 a 29)',
            'Documentos, assinatura e privacidade (37 a 39)',
            'Domínios lutocruzeirodosul.com.br (gestao, cliente, cadastro)'
          )
        )
      ),
      'gestor', jsonb_build_object(
        'schemaVersion', 1,
        'slug', 'luto-cruzeiro',
        'product', jsonb_build_object(
          'code', 'YATTA_GESTOR_NEGOCIOS',
          'planCode', 'BUSINESS_VERTICAL',
          'verticalTemplateCode', 'FUNERAL_TELEMEDICINE_V1',
          'releaseChannel', 'pilot',
          'commercialProductCode', 'CRUZEIRO_LIFE',
          'commercialProductName', 'Cruzeiro Life'
        ),
        'organization', jsonb_build_object(
          'legalName', 'CRUZ DO SUL LTDA-ME',
          'tradeName', 'Luto Cruzeiro do Sul',
          'timezone', 'America/Sao_Paulo',
          'locale', 'pt-BR',
          'currency', 'BRL'
        ),
        'units', jsonb_build_array(jsonb_build_object(
          'code', 'MATRIZ', 'name', 'Unidade Principal', 'timezone', 'America/Sao_Paulo')),
        'branding', jsonb_build_object(
          'productName', 'Cruzeiro Life — Gestão de Benefícios',
          'shortName', 'Cruzeiro Life',
          'primaryColor', '#101A2E',
          'secondaryColor', '#3156D3',
          'accentColor', '#B89245',
          'backgroundColor', '#F4F6FA'
        ),
        'domains', jsonb_build_array(
          jsonb_build_object('hostname', 'luto-teste.yattatecnologia.com', 'kind', 'APP', 'primary', true)
        ),
        'modules', jsonb_build_array(
          'dashboard', 'customers', 'sales', 'sellers', 'catalog', 'contracts', 'billing', 'commissions',
          'telemedicine', 'funeral_assistance', 'client_portal', 'integrations', 'imports', 'reports',
          'audit', 'settings', 'customer_360', 'custom_fields', 'workflow_engine', 'notifications',
          'document_builder', 'universal_importer', 'universal_billing', 'public_payment_portal'
        ),
        'integrations', jsonb_build_object(
          'asaas', jsonb_build_object('mode', 'SANDBOX', 'enabled', false),
          'eva', jsonb_build_object('mode', 'FAKE', 'enabled', false),
          'mobimedical', jsonb_build_object('mode', 'FAKE', 'enabled', false),
          'signature', jsonb_build_object('mode', 'FAKE', 'enabled', false)
        ),
        'publicPaymentPortal', jsonb_build_object(
          'enabled', false, 'requireOtp', true, 'lookupIdentifiers', jsonb_build_array('CPF'),
          'allowedMethods', jsonb_build_array('PIX', 'BOLETO'), 'tokenMinutes', 15, 'maxAttempts', 5),
        'businessConfig', jsonb_build_object(
          'productionSalesBlocked', true, 'pricingApproved', false, 'splitApproved', false,
          'commissionApproved', false, 'legalDocumentsApproved', false, 'migrationApproved', false)
      )
    )
  );
$$;

-- Registra um cliente (spec no formato acima) para a operadora informada. Não altera
-- empresa, organização nem instância que já existam; devolve os ids.
create or replace function gestor_private.register_eva_client(p_operator_empresa_id uuid, p_spec jsonb)
returns jsonb
language plpgsql
security invoker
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
  v_provisioned boolean := false;
  v_registered boolean := false;
  v_domain jsonb;
begin
  if p_operator_empresa_id is null
     or not exists (select 1 from public.crm_empresas e where e.id = p_operator_empresa_id) then
    raise exception 'operator empresa not found' using errcode = 'P0002';
  end if;
  if v_client_slug is null or v_gestor_slug is null or v_registry ->> 'slug' is null then
    raise exception 'client spec incomplete' using errcode = '22023';
  end if;
  v_product := private.eva_product_canonical(p_spec ->> 'productCode');

  -- Empresa cliente (login único da EVA): sem membros; a equipe do cliente entra pelo
  -- convite do gestor.
  select e.id into v_client_id from public.crm_empresas e where e.slug = v_client_slug;
  if v_client_id is null then
    insert into public.crm_empresas (name, slug, active)
    values (p_spec #>> '{clientEmpresa,name}', v_client_slug, true)
    returning id into v_client_id;
  end if;

  -- Organização no gestor.
  select o.id, o.registry_tenant_id into v_org_id, v_linked
  from gestor.organizations o where o.slug = v_gestor_slug;
  if v_org_id is null then
    v_org_id := (gestor_private.provision_yatta_tenant(p_spec -> 'gestor') ->> 'organizationId')::uuid;
    v_provisioned := true;
    -- Nada roda sozinho até o dono ligar.
    update gestor.scheduled_jobs set enabled = false
    where organization_id = v_org_id and enabled;
  end if;

  -- Instância no registro central.
  select t.id into v_tenant_id
  from private.eva_product_tenants t
  where t.product_id = v_product.id
    and t.external_kind = 'gestor_organization'
    and t.external_ref = v_org_id::text;
  if v_tenant_id is null then
    insert into private.eva_product_tenants (
      product_id, operator_empresa_id, client_empresa_id, slug, display_name, status, enabled,
      external_kind, external_ref, branding, metadata
    ) values (
      v_product.id, p_operator_empresa_id, v_client_id, v_registry ->> 'slug', v_registry ->> 'displayName',
      'pilot', false, 'gestor_organization', v_org_id::text,
      coalesce(p_spec #> '{gestor,branding}', '{}'::jsonb), coalesce(v_registry -> 'metadata', '{}'::jsonb)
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
      tenant_id, product_id, event_type, reason, after_state, actor_role
    ) values (
      v_tenant_id, v_product.id, 'tenant.created',
      'Cliente inicial do GestorFlow registrado pela migration gestorflow_clientes_20261023 (desligado).',
      private.eva_product_tenant_json(v_tenant_id, true), 'migration'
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

  return jsonb_build_object(
    'productCode', v_product.code,
    'clientEmpresaId', v_client_id,
    'organizationId', v_org_id,
    'registryTenantId', v_tenant_id,
    'provisioned', v_provisioned,
    'registered', v_registered
  );
end;
$$;

revoke all on function gestor_private.eva_client_seed_specs() from public, anon, authenticated, service_role;
revoke all on function gestor_private.register_eva_client(uuid, jsonb) from public, anon, authenticated, service_role;

comment on function gestor_private.register_eva_client(uuid, jsonb) is
  'Registra um cliente do GestorFlow (empresa EVA, organização gestor, instância desligada no registro central). Só o dono do banco.';

-- Operadora: MobiMedical. Null só em banco vazio, onde a única empresa é a
-- yatta-comercial que a 20260718153612 cria; com outras empresas e sem a MobiMedical, falha.
create or replace function gestor_private.eva_clients_operator()
returns uuid
language plpgsql
stable
set search_path = ''
as $fn$
declare
  v_operator uuid;
begin
  select e.id into v_operator
  from public.crm_empresas e
  where e.slug = 'mobimedical-67043320000108' and e.active;
  if v_operator is not null then
    return v_operator;
  end if;
  if not exists (select 1 from public.crm_empresas e where e.slug <> 'yatta-comercial') then
    return null;
  end if;
  raise exception 'gestorflow_clientes_20261023: operadora MobiMedical (mobimedical-67043320000108) ausente; Celomar e Luto não registrados'
    using errcode = '55000';
end;
$fn$;

revoke all on function gestor_private.eva_clients_operator() from public, anon, authenticated, service_role;

do $$
declare
  v_operator uuid := gestor_private.eva_clients_operator();
  v_spec jsonb;
begin
  if v_operator is null then
    raise notice 'gestorflow_clientes_20261023: banco sem empresas; Celomar e Luto não registrados';
    return;
  end if;
  for v_spec in select value from jsonb_array_elements(gestor_private.eva_client_seed_specs())
  loop
    raise notice 'gestorflow_clientes_20261023: %', gestor_private.register_eva_client(v_operator, v_spec);
  end loop;
end
$$;

commit;
