-- Seed da homologação EVA, parte 60: GestorFlow / Super Gestor (schema gestor).
--
-- Parte opcional, em três pedaços independentes:
--   1. Base (PR #636): as duas empresas pelo RPC real de provisão
--      (gestor_private.provision_yatta_tenant), membros e ligação com o
--      registro central (parte 40, PR #645).
--   2. Celomar (PR #643): veículos em estoque e contratos pela importação real
--      do Celomar (gestor.command_import_celomar_agreement).
--   3. Luto (PR #644): carteira de famílias pela importação real da Luto
--      (preparo, aprovação e gravação: gestor.command_*_luto_portfolio_import).
-- Pedaço cujo schema ainda não está no banco só avisa (PULADO ...) e sai.
--
-- Sem efeito externo: nenhuma organização ganha gateway (sem linha em
-- organization_payment_settings = MANUAL), as importações não criam fatura,
-- cobrança nem evento de integração, e todas as rotinas (scheduled_jobs) das
-- duas empresas ficam desligadas.
--
-- Documentos fictícios: o banco não conhece o pepper nem a chave das Edge
-- Functions, então o resumo do CPF/CNPJ/placa é sha256 de um texto de
-- homologação e a "cópia cifrada" é um marcador no formato v1.<iv>.<dados>
-- que não decifra. A segunda via por CPF e a ativação na MobiMedical não
-- funcionam com esses registros (só as telas internas).
--
-- Ids fixos: pg_temp.hid(70, n) organizações, hid(71, n) veículos em estoque.

-- ---------------------------------------------------------------------------
-- Ajudantes desta parte (pg_temp, somem no fim da sessão)
-- ---------------------------------------------------------------------------

-- Resumo de homologação (64 hex). Nunca é o resumo de produção.
create or replace function pg_temp.gf_hash(p_texto text)
returns text
language sql
immutable
as $$
  select encode(extensions.digest('eva-homolog:' || p_texto, 'sha256'), 'hex')
$$;

-- Marcador no formato da cópia cifrada (v1.<iv>.<dados>). Determinístico para
-- a importação reconhecer o mesmo registro na segunda execução.
create or replace function pg_temp.gf_cifra(p_texto text)
returns text
language sql
immutable
as $$
  select 'v1.' || md5('homolog-iv:' || p_texto) || '.' || md5('homolog-dados:' || p_texto)
$$;

-- ---------------------------------------------------------------------------
-- 1. Base: empresas, membros e registro central
-- ---------------------------------------------------------------------------
do $gestor_base$
declare
  v_celomar uuid := pg_temp.hid(70, 1);
  v_luto uuid := pg_temp.hid(70, 2);
  v_gestor_celomar uuid := pg_temp.hid(2, 8);
  v_operador_luto uuid := pg_temp.hid(2, 9);
  v_org record;
  v_role uuid;
begin
  if to_regclass('gestor.organizations') is null
     or to_regprocedure('gestor_private.provision_yatta_tenant(jsonb)') is null then
    raise notice 'PULADO 60_gestorflow: schema gestor (PR #636) ainda não está neste banco';
    return;
  end if;

  -- Organização criada antes com id fixo; a provisão é idempotente pelo slug
  -- e mantém o id.
  insert into gestor.organizations (id, legal_name, trade_name, slug, timezone, status) values
    (v_celomar, 'Celomar Veículos (teste) Ltda', 'Celomar (teste)', 'homolog-celomar', 'America/Sao_Paulo', 'ACTIVE'),
    (v_luto, 'Luto Cruzeiro do Sul (teste) Ltda', 'Luto Cruzeiro do Sul (teste)', 'homolog-luto-cruzeiro', 'America/Sao_Paulo', 'ACTIVE')
  on conflict (id) do nothing;

  -- Celomar: venda parcelada e locação de veículos (modelo de patrimônio e
  -- recebíveis). Sem domínio, sem gateway e sem portal público.
  perform gestor_private.provision_yatta_tenant(jsonb_build_object(
    'schemaVersion', 1,
    'slug', 'homolog-celomar',
    'product', jsonb_build_object(
      'code', 'YATTA_GESTOR_NEGOCIOS',
      'planCode', 'BUSINESS_ASSETS',
      'verticalTemplateCode', 'ASSET_RECEIVABLES_V1',
      'releaseChannel', 'pilot',
      'commercialProductCode', 'GESTORFLOW'
    ),
    'organization', jsonb_build_object(
      'legalName', 'Celomar Veículos (teste) Ltda',
      'tradeName', 'Celomar (teste)',
      'timezone', 'America/Sao_Paulo'
    ),
    'units', jsonb_build_array(jsonb_build_object('code', 'MATRIZ', 'name', 'Loja Matriz (teste)')),
    'branding', jsonb_build_object(
      'productName', 'Celomar Gestão (homologação)',
      'shortName', 'Celomar (teste)',
      'supportEmail', 'suporte.celomar@eva-homolog.test',
      'supportPhone', pg_temp.fone(1001)
    ),
    'modules', jsonb_build_array(
      'dashboard', 'customers', 'contracts', 'billing', 'assets', 'vehicle_sales', 'vehicle_rentals',
      'asset_expenses', 'receivable_schedules', 'imports', 'reports', 'audit', 'settings', 'integrations'
    )
  ));

  -- Luto: plano funerário Cruzeiro Life (modelo funeral + telemedicina).
  perform gestor_private.provision_yatta_tenant(jsonb_build_object(
    'schemaVersion', 1,
    'slug', 'homolog-luto-cruzeiro',
    'product', jsonb_build_object(
      'code', 'YATTA_GESTOR_NEGOCIOS',
      'planCode', 'BUSINESS_VERTICAL',
      'verticalTemplateCode', 'FUNERAL_TELEMEDICINE_V1',
      'releaseChannel', 'pilot',
      'commercialProductCode', 'CRUZEIRO_LIFE',
      'commercialProductName', 'Cruzeiro Life'
    ),
    'organization', jsonb_build_object(
      'legalName', 'Luto Cruzeiro do Sul (teste) Ltda',
      'tradeName', 'Luto Cruzeiro do Sul (teste)',
      'timezone', 'America/Sao_Paulo'
    ),
    'units', jsonb_build_array(jsonb_build_object('code', 'MATRIZ', 'name', 'Unidade Principal (teste)')),
    'branding', jsonb_build_object(
      'productName', 'Cruzeiro Life (homologação)',
      'shortName', 'Cruzeiro Life (teste)',
      'supportEmail', 'suporte.luto@eva-homolog.test',
      'supportPhone', pg_temp.fone(1002)
    ),
    'modules', jsonb_build_array(
      'dashboard', 'customers', 'sales', 'sellers', 'catalog', 'contracts', 'billing', 'commissions',
      'telemedicine', 'funeral_assistance', 'imports', 'reports', 'audit', 'settings', 'integrations'
    )
  ));

  -- Perfis do gestor com o nome do cadastro da EVA (usuários da parte 10).
  insert into gestor.profiles (id, full_name, status, mfa_required)
  select p.id, p.name, 'ACTIVE', false
  from public.profiles p
  where p.id in (v_gestor_celomar, v_operador_luto)
  on conflict (id) do update set full_name = excluded.full_name;

  -- Membros pela concessão interna (mesma do gatilho gestor_auth_user_membership).
  -- Celomar: gestor é dono. Luto: operadora com atendimento e financeiro.
  for v_org in
    select * from (values
      (v_gestor_celomar, v_celomar, 'OWNER'),
      (v_operador_luto, v_luto, 'SERVICE'),
      (v_operador_luto, v_luto, 'FINANCE')
    ) as m(user_id, org_id, role_code)
  loop
    select r.id into v_role
    from gestor.roles r
    where r.organization_id = v_org.org_id and r.code = v_org.role_code;
    if v_role is null then
      raise notice '60_gestorflow: papel % ausente na organização %', v_org.role_code, v_org.org_id;
      continue;
    end if;
    if to_regprocedure('gestor_private.grant_organization_role(uuid,uuid,uuid,uuid)') is not null then
      perform gestor_private.grant_organization_role(v_org.user_id, v_org.org_id, v_role, null);
    else
      -- Banco sem o endurecimento do vínculo: mesmo efeito, direto nas tabelas.
      insert into gestor.organization_memberships (organization_id, profile_id, status)
      values (v_org.org_id, v_org.user_id, 'ACTIVE')
      on conflict (organization_id, profile_id) do nothing;
      insert into gestor.membership_roles (membership_id, role_id)
      select m.id, v_role from gestor.organization_memberships m
      where m.organization_id = v_org.org_id and m.profile_id = v_org.user_id
      on conflict do nothing;
    end if;
  end loop;

  -- Registro central (parte 40): a instância aponta para a organização e a
  -- organização para a instância (PR #645).
  if to_regclass('private.eva_product_tenants') is null then
    raise notice '60_gestorflow: registro central ausente; organizações sem ligação';
  else
    for v_org in
      select * from (values (pg_temp.hid(60, 1), v_celomar), (pg_temp.hid(60, 2), v_luto)) as t(tenant_id, org_id)
    loop
      if not exists (select 1 from private.eva_product_tenants t where t.id = v_org.tenant_id) then
        raise notice '60_gestorflow: instância % do registro não existe; sem ligação', v_org.tenant_id;
        continue;
      end if;
      update private.eva_product_tenants t
      set external_kind = 'gestor_organization', external_ref = v_org.org_id::text
      where t.id = v_org.tenant_id
        and t.external_ref is distinct from v_org.org_id::text;

      if exists (
        select 1 from information_schema.columns
        where table_schema = 'gestor' and table_name = 'organizations' and column_name = 'registry_tenant_id'
      ) then
        if to_regprocedure('gestor.command_link_registry_tenant(jsonb)') is not null then
          perform gestor.command_link_registry_tenant(jsonb_build_object(
            'organizationId', v_org.org_id, 'registryTenantId', v_org.tenant_id));
        else
          execute 'update gestor.organizations set registry_tenant_id = $1 where id = $2 and registry_tenant_id is null'
            using v_org.tenant_id, v_org.org_id;
        end if;
      end if;
    end loop;
  end if;

  -- Rotinas desligadas: nada roda sozinho na homologação.
  update gestor.scheduled_jobs set enabled = false
  where organization_id in (v_celomar, v_luto) and enabled;
end
$gestor_base$;

-- ---------------------------------------------------------------------------
-- 2. Celomar: estoque, clientes, vendas financiadas e locação
-- ---------------------------------------------------------------------------
do $gestor_celomar$
declare
  v_org uuid := pg_temp.hid(70, 1);
  v_hoje date := timezone('America/Sao_Paulo', now())::date;
  v_job uuid;
  v_res jsonb;
  v_contrato jsonb;
  v_veic record;
begin
  -- Testes separados: o plpgsql resolve a tabela ao preparar a expressão.
  if to_regclass('gestor.organizations') is null then
    raise notice 'PULADO 60_gestorflow (Celomar): schema gestor (PR #636) ainda não está neste banco';
    return;
  end if;
  if not exists (select 1 from gestor.organizations o where o.id = v_org) then
    raise notice 'PULADO 60_gestorflow (Celomar): organização do gestor ausente';
    return;
  end if;
  if to_regclass('gestor.vehicle_rentals') is null
     or to_regprocedure('gestor.command_import_celomar_agreement(jsonb)') is null then
    raise notice 'PULADO 60_gestorflow (Celomar): vertical de veículos (PR #643) ainda não está neste banco';
    return;
  end if;

  -- Três veículos em estoque (o gatilho cria a linha de estoque). Placas
  -- fictícias no padrão TST.
  for v_veic in
    select * from (values
      (1, 'HML-EST-01', 'TST1A23', 'Chevrolet', 'Onix LT', 2022, 2022, 6150000, 7490000, 'AVAILABLE'),
      (2, 'HML-EST-02', 'TST2B34', 'Fiat', 'Argo Drive', 2023, 2023, 6400000, 7690000, 'AVAILABLE'),
      (3, 'HML-EST-03', 'TST3C45', 'Renault', 'Kwid Zen', 2021, 2022, 4300000, 5290000, 'MAINTENANCE')
    ) as v(n, code, placa, marca, modelo, ano_fab, ano_mod, custo, preco, status)
  loop
    insert into gestor.business_assets (
      id, organization_id, code, asset_type, name, status, acquisition_date,
      acquisition_cost_cents, current_value_cents, metadata
    ) values (
      pg_temp.hid(71, v_veic.n), v_org, v_veic.code, 'VEHICLE',
      v_veic.marca || ' ' || v_veic.modelo || ' (teste)', v_veic.status, v_hoje - 20 * v_veic.n,
      v_veic.custo, v_veic.preco, '{"homologSeed":true}'::jsonb
    ) on conflict (id) do nothing;
    insert into gestor.vehicles (
      asset_id, organization_id, plate_hash, plate_masked, make, model,
      manufacture_year, model_year, color, fuel, usage_type, mileage
    ) values (
      pg_temp.hid(71, v_veic.n), v_org, pg_temp.gf_hash('placa:' || v_veic.placa), '***' || right(v_veic.placa, 4),
      v_veic.marca, v_veic.modelo, v_veic.ano_fab, v_veic.ano_mod, 'Prata', 'FLEX', 'STOCK', 30000 + 5000 * v_veic.n
    ) on conflict (asset_id) do nothing;
  end loop;
  update gestor.vehicle_inventory
  set listed_price_cents = a.current_value_cents
  from gestor.business_assets a
  where a.id = gestor.vehicle_inventory.asset_id
    and a.id in (pg_temp.hid(71, 1), pg_temp.hid(71, 2), pg_temp.hid(71, 3))
    and gestor.vehicle_inventory.listed_price_cents is null;

  -- Contratos pela importação real do Celomar: cria cliente, veículo,
  -- contrato, plano de recebíveis e parcelas, sem fatura nem cobrança.
  -- Contrato que já existe (segunda execução) não é reenviado.
  v_res := gestor.command_start_celomar_import(jsonb_build_object(
    'organizationId', v_org,
    'fileSha256', encode(extensions.digest('eva-homolog:celomar-contratos:v1', 'sha256'), 'hex'),
    'fileName', 'celomar-homologacao.csv',
    'totalRows', 3,
    'validRows', 3
  ));
  v_job := (v_res->>'importJobId')::uuid;

  for v_contrato in
    select value from jsonb_array_elements(jsonb_build_array(
      -- Venda 1: entrada + 3 parcelas (paga, vencida em aberto, a vencer).
      jsonb_build_object(
        'rowNumber', 1,
        'customer', jsonb_build_object('cpf', pg_temp.cpf(1101), 'nome', 'Caio Comprador (teste)', 'fone', 1101),
        'vehicle', jsonb_build_object('code', 'HML-VDA-01', 'placa', 'TST4D56', 'make', 'Volkswagen', 'model', 'Polo Track',
          'manufactureYear', 2022, 'modelYear', 2023, 'mileage', 41000),
        'agreement', jsonb_build_object(
          'type', 'VEHICLE_SALE', 'number', 'HML-VDA-0001',
          'saleDate', (v_hoje - 90)::text, 'salePriceCents', 1200000, 'downPaymentCents', 200000,
          'financedPrincipalCents', 1000000, 'declaredInstallmentCount', 3,
          'firstDueDate', (v_hoje - 60)::text, 'frequency', 'MONTHLY'),
        'terms', jsonb_build_object('financingMonthlyRateBasisPoints', 100, 'amortizationMethod', 'PRICE',
          'lateFeeBasisPoints', 200, 'lateInterestMonthlyBasisPoints', 100, 'graceDays', 0),
        'installments', jsonb_build_array(
          jsonb_build_object('sequence', 1, 'dueDate', (v_hoje - 60)::text, 'amountCents', 340000,
            'principalCents', 330000, 'interestCents', 10000, 'paidAmountCents', 340000, 'paidAt', (v_hoje - 58)::text),
          jsonb_build_object('sequence', 2, 'dueDate', (v_hoje - 30)::text, 'amountCents', 340000,
            'principalCents', 333300, 'interestCents', 6700, 'paidAmountCents', 0),
          jsonb_build_object('sequence', 3, 'dueDate', (v_hoje + 30)::text, 'amountCents', 340000,
            'principalCents', 336700, 'interestCents', 3300, 'paidAmountCents', 0))),
      -- Venda 2: 6 parcelas geradas pelos termos (tabela Price), todas a vencer.
      jsonb_build_object(
        'rowNumber', 2,
        'customer', jsonb_build_object('cpf', pg_temp.cpf(1102), 'nome', 'Bruna Financiada (teste)', 'fone', 1102),
        'vehicle', jsonb_build_object('code', 'HML-VDA-02', 'placa', 'TST5E67', 'make', 'Hyundai', 'model', 'HB20 Sense',
          'manufactureYear', 2021, 'modelYear', 2021, 'mileage', 58000),
        'agreement', jsonb_build_object(
          'type', 'VEHICLE_SALE', 'number', 'HML-VDA-0002',
          'saleDate', (v_hoje - 5)::text, 'salePriceCents', 5800000, 'downPaymentCents', 1800000,
          'financedPrincipalCents', 4000000, 'declaredInstallmentCount', 6,
          'firstDueDate', (v_hoje + 25)::text, 'frequency', 'MONTHLY'),
        'terms', jsonb_build_object('financingMonthlyRateBasisPoints', 150, 'amortizationMethod', 'PRICE',
          'lateFeeBasisPoints', 200, 'lateInterestMonthlyBasisPoints', 100, 'graceDays', 3),
        'installments', '[]'::jsonb),
      -- Locação semanal (motorista de aplicativo): semana paga, semana paga
      -- em parte e semana vencida em aberto.
      jsonb_build_object(
        'rowNumber', 3,
        'customer', jsonb_build_object('cpf', pg_temp.cpf(1103), 'nome', 'Davi Motorista (teste)', 'fone', 1103),
        'vehicle', jsonb_build_object('code', 'HML-LOC-01', 'placa', 'TST6F78', 'make', 'Fiat', 'model', 'Mobi Like',
          'manufactureYear', 2023, 'modelYear', 2023, 'mileage', 21000),
        'agreement', jsonb_build_object(
          'type', 'VEHICLE_RENTAL', 'number', 'HML-LOC-0001',
          'startsAt', (v_hoje - 21)::text, 'weeklyAmountCents', 65000, 'securityDepositCents', 130000,
          'firstDueDate', (v_hoje - 21)::text, 'startMileage', 21000, 'platform', 'UBER'),
        'terms', jsonb_build_object('financingMonthlyRateBasisPoints', 0, 'amortizationMethod', 'LINEAR',
          'lateFeeBasisPoints', 200, 'lateInterestMonthlyBasisPoints', 100, 'graceDays', 2),
        'installments', jsonb_build_array(
          jsonb_build_object('sequence', 1, 'dueDate', (v_hoje - 21)::text, 'amountCents', 65000,
            'paidAmountCents', 65000, 'paidAt', (v_hoje - 21)::text),
          jsonb_build_object('sequence', 2, 'dueDate', (v_hoje - 14)::text, 'amountCents', 65000,
            'paidAmountCents', 30000, 'paidAt', (v_hoje - 14)::text),
          jsonb_build_object('sequence', 3, 'dueDate', (v_hoje - 7)::text, 'amountCents', 65000,
            'paidAmountCents', 0)))
    ))
  loop
    if exists (
      select 1 from gestor.asset_agreements a
      where a.organization_id = v_org and a.number = v_contrato #>> '{agreement,number}'
    ) then
      continue;
    end if;
    v_res := gestor.command_import_celomar_agreement(jsonb_build_object(
      'organizationId', v_org,
      'importJobId', v_job,
      'rowNumber', (v_contrato->>'rowNumber')::integer,
      'customer', jsonb_build_object(
        'externalReference', 'HML-CLI-' || (v_contrato #>> '{customer,fone}'),
        'partyType', 'PERSON',
        'identifierType', 'CPF',
        'identifierHash', pg_temp.gf_hash('identifier:' || (v_contrato #>> '{customer,cpf}')),
        'identifierLast4', right(v_contrato #>> '{customer,cpf}', 4),
        'displayName', v_contrato #>> '{customer,nome}',
        'encryptedPrivateData', pg_temp.gf_cifra('cpf:' || (v_contrato #>> '{customer,cpf}')),
        'billingContactHash', pg_temp.gf_hash('fone:' || pg_temp.fone((v_contrato #>> '{customer,fone}')::integer)),
        'billingContactMasked', '*******' || right(pg_temp.fone((v_contrato #>> '{customer,fone}')::integer), 4)
      ),
      'vehicle', (v_contrato->'vehicle') - 'placa' || jsonb_build_object(
        'plateHash', pg_temp.gf_hash('placa:' || (v_contrato #>> '{vehicle,placa}')),
        'plateMasked', '***' || right(v_contrato #>> '{vehicle,placa}', 4),
        'color', 'Branco',
        'fuel', 'FLEX'
      ),
      'agreement', v_contrato->'agreement',
      'terms', v_contrato->'terms',
      'installments', v_contrato->'installments'
    ));
    if v_res->>'status' not in ('IMPORTED', 'ALREADY_IMPORTED') then
      raise exception '60_gestorflow: importação Celomar % voltou %', v_contrato #>> '{agreement,number}', v_res;
    end if;
  end loop;

  perform gestor.command_finish_celomar_import(jsonb_build_object('organizationId', v_org, 'importJobId', v_job));

  update gestor.scheduled_jobs set enabled = false where organization_id = v_org and enabled;
end
$gestor_celomar$;

-- ---------------------------------------------------------------------------
-- 3. Luto: famílias, planos e mensalidades (Cruzeiro Life)
-- ---------------------------------------------------------------------------
do $gestor_luto$
declare
  v_org uuid := pg_temp.hid(70, 2);
  v_ator uuid := pg_temp.hid(2, 9);
  v_hoje date;
  v_mes date;
  v_owner uuid;
  v_familias jsonb;
  v_res jsonb;
  v_job uuid;
begin
  -- Testes separados: o plpgsql resolve a tabela ao preparar a expressão.
  if to_regclass('gestor.organizations') is null then
    raise notice 'PULADO 60_gestorflow (Luto): schema gestor (PR #636) ainda não está neste banco';
    return;
  end if;
  if not exists (select 1 from gestor.organizations o where o.id = v_org) then
    raise notice 'PULADO 60_gestorflow (Luto): organização do gestor ausente';
    return;
  end if;
  if to_regclass('gestor.luto_portfolio_imports') is null
     or to_regprocedure('gestor.command_commit_luto_portfolio_import(jsonb)') is null then
    raise notice 'PULADO 60_gestorflow (Luto): tabelas da Luto (PR #644) ainda não estão neste banco';
    return;
  end if;
  if not exists (select 1 from gestor.organization_memberships m where m.organization_id = v_org and m.profile_id = v_ator) then
    raise notice 'PULADO 60_gestorflow (Luto): operadora da Luto sem vínculo na organização';
    return;
  end if;

  -- Carteira já gravada (segunda execução): nada a fazer.
  if exists (select 1 from gestor.contracts c where c.organization_id = v_org and c.number like 'HML-CL-%') then
    update gestor.scheduled_jobs set enabled = false where organization_id = v_org and enabled;
    return;
  end if;

  v_hoje := gestor_private.organization_today(v_org);
  v_mes := date_trunc('month', v_hoje)::date;

  -- Quatro famílias. Mensalidade do mês anterior vencida no dia 5 sem pagar =
  -- vencida; a do mês seguinte = em aberto.
  --   HML-FAM-01: titular + cônjuge + filha, adesão há 400 dias, carência
  --               cumprida (cobertura total), mensalidades pagas e uma a vencer.
  --   HML-FAM-02: titular + filho, adesão há 20 dias, ainda em carência (90 dias).
  --   HML-FAM-03: titular sozinho, mensalidade do mês passado vencida em aberto.
  --   HML-FAM-04: titular + mãe, plano com telemedicina, uma paga e uma vencida.
  select jsonb_agg(f) into v_familias
  from (
    select jsonb_build_object(
      'familyCode', 'HML-FAM-0' || x.n,
      'sourceLine', x.n + 1,
      'holder', jsonb_build_object(
        'fullName', x.titular,
        'birthDate', x.nascimento,
        'cpfHash', pg_temp.gf_hash('identifier:' || pg_temp.cpf(1200 + x.n)),
        'cpfCiphertext', pg_temp.gf_cifra('cpf:' || pg_temp.cpf(1200 + x.n)),
        'cpfLast4', right(pg_temp.cpf(1200 + x.n), 4),
        'contacts', jsonb_build_array(jsonb_build_object(
          'kind', 'PHONE',
          'valueCiphertext', pg_temp.gf_cifra('fone:' || pg_temp.fone(1200 + x.n)),
          'valueHash', pg_temp.gf_hash('fone:' || pg_temp.fone(1200 + x.n)),
          'valueMasked', '*******' || right(pg_temp.fone(1200 + x.n), 4),
          'isPrimary', true))),
      'address', jsonb_build_object('street', 'Rua de Teste', 'number', (100 + x.n)::text, 'neighborhood', 'Centro',
        'city', 'Curitiba', 'state', 'PR', 'postalCode', '80000000'),
      'dependents', x.dependentes,
      'contracts', jsonb_build_array(jsonb_build_object(
        'number', 'HML-CL-000' || x.n,
        'status', 'ATIVO',
        'adhesionDate', (v_hoje - x.dias_adesao)::text,
        'dueDay', 5,
        'monthlyCents', x.mensal,
        'paymentMethod', 'BOLETO',
        'lateFeeBasisPoints', 200,
        'lateInterestMonthlyBasisPoints', 100,
        'plan', jsonb_build_object('code', x.plano, 'name', x.plano_nome, 'monthlyCents', x.mensal,
          'graceDays', 90, 'includesTelemedicine', x.tele),
        'seller', jsonb_build_object('code', 'HML-VEN-01', 'name', 'Vendedor Luto (teste)', 'active', true),
        'installments', x.mensalidades))
    ) as f
    from (values
      (1, 'Ana Titular (teste)', '1968-03-12', 400, 4990, 'CL-FAMILIA', 'Cruzeiro Life Família (teste)', false,
        jsonb_build_array(
          jsonb_build_object('fullName', 'Marcos Cônjuge (teste)', 'birthDate', '1966-08-20', 'relationship', 'CONJUGE',
            'cpfHash', pg_temp.gf_hash('identifier:' || pg_temp.cpf(1301)), 'cpfCiphertext', pg_temp.gf_cifra('cpf:' || pg_temp.cpf(1301)),
            'cpfLast4', right(pg_temp.cpf(1301), 4), 'funeralCovered', true, 'telemedicineCovered', false),
          jsonb_build_object('fullName', 'Julia Filha (teste)', 'birthDate', '2015-02-14', 'relationship', 'FILHA',
            'funeralCovered', true, 'telemedicineCovered', false)),
        jsonb_build_array(
          jsonb_build_object('competence', to_char(v_mes - interval '2 month', 'YYYY-MM'),
            'dueDate', ((v_mes - interval '2 month')::date + 4)::text, 'amountCents', 4990, 'paidCents', 4990,
            'paidAt', ((v_mes - interval '2 month')::date + 3)::text, 'paymentMethod', 'BOLETO'),
          jsonb_build_object('competence', to_char(v_mes - interval '1 month', 'YYYY-MM'),
            'dueDate', ((v_mes - interval '1 month')::date + 4)::text, 'amountCents', 4990, 'paidCents', 4990,
            'paidAt', ((v_mes - interval '1 month')::date + 4)::text, 'paymentMethod', 'PIX'),
          jsonb_build_object('competence', to_char(v_mes + interval '1 month', 'YYYY-MM'),
            'dueDate', ((v_mes + interval '1 month')::date + 4)::text, 'amountCents', 4990, 'paidCents', 0))),
      (2, 'Bruno Titular (teste)', '1980-11-02', 20, 3990, 'CL-ESSENCIAL', 'Cruzeiro Life Essencial (teste)', false,
        jsonb_build_array(
          jsonb_build_object('fullName', 'Pedro Filho (teste)', 'birthDate', '2008-05-30', 'relationship', 'FILHO',
            'cpfHash', pg_temp.gf_hash('identifier:' || pg_temp.cpf(1302)), 'cpfCiphertext', pg_temp.gf_cifra('cpf:' || pg_temp.cpf(1302)),
            'cpfLast4', right(pg_temp.cpf(1302), 4), 'funeralCovered', true)),
        jsonb_build_array(
          jsonb_build_object('competence', to_char(v_mes + interval '1 month', 'YYYY-MM'),
            'dueDate', ((v_mes + interval '1 month')::date + 4)::text, 'amountCents', 3990, 'paidCents', 0))),
      (3, 'Clara Titular (teste)', '1975-07-21', 200, 3990, 'CL-ESSENCIAL', 'Cruzeiro Life Essencial (teste)', false,
        '[]'::jsonb,
        jsonb_build_array(
          jsonb_build_object('competence', to_char(v_mes - interval '2 month', 'YYYY-MM'),
            'dueDate', ((v_mes - interval '2 month')::date + 4)::text, 'amountCents', 3990, 'paidCents', 3990,
            'paidAt', ((v_mes - interval '2 month')::date + 4)::text, 'paymentMethod', 'BOLETO'),
          jsonb_build_object('competence', to_char(v_mes - interval '1 month', 'YYYY-MM'),
            'dueDate', ((v_mes - interval '1 month')::date + 4)::text, 'amountCents', 3990, 'paidCents', 0))),
      (4, 'Diego Titular (teste)', '1962-01-30', 150, 6990, 'CL-SAUDE', 'Cruzeiro Life + Telemedicina (teste)', true,
        jsonb_build_array(
          jsonb_build_object('fullName', 'Elza Mãe (teste)', 'birthDate', '1940-09-09', 'relationship', 'MAE',
            'cpfHash', pg_temp.gf_hash('identifier:' || pg_temp.cpf(1304)), 'cpfCiphertext', pg_temp.gf_cifra('cpf:' || pg_temp.cpf(1304)),
            'cpfLast4', right(pg_temp.cpf(1304), 4), 'funeralCovered', true, 'telemedicineCovered', true)),
        jsonb_build_array(
          jsonb_build_object('competence', to_char(v_mes - interval '2 month', 'YYYY-MM'),
            'dueDate', ((v_mes - interval '2 month')::date + 4)::text, 'amountCents', 6990, 'paidCents', 6990,
            'paidAt', ((v_mes - interval '2 month')::date + 2)::text, 'paymentMethod', 'PIX'),
          jsonb_build_object('competence', to_char(v_mes - interval '1 month', 'YYYY-MM'),
            'dueDate', ((v_mes - interval '1 month')::date + 4)::text, 'amountCents', 6990, 'paidCents', 0)))
    ) as x(n, titular, nascimento, dias_adesao, mensal, plano, plano_nome, tele, dependentes, mensalidades)
    order by x.n
  ) s;

  -- Aprovar e gravar exige administrador. A operadora ganha o papel de dono só
  -- durante a importação e o perde no fim (fica com atendimento e financeiro).
  select r.id into strict v_owner from gestor.roles r where r.organization_id = v_org and r.code = 'OWNER';
  perform gestor_private.grant_organization_role(v_ator, v_org, v_owner, null);

  v_res := gestor.command_stage_luto_portfolio_import(jsonb_build_object(
    'organizationId', v_org,
    'actorProfileId', v_ator,
    'fileSha256', encode(extensions.digest('eva-homolog:luto-carteira:v1', 'sha256'), 'hex'),
    'fileName', 'carteira-luto-homologacao.csv',
    'families', v_familias
  ));
  v_job := (v_res->>'importJobId')::uuid;
  if (v_res->>'conflicts')::integer > 0 then
    raise exception '60_gestorflow: carteira da Luto com conflito: %', v_res;
  end if;

  -- Opções de cobrança desligadas (padrão): nada vai ao gateway.
  perform gestor.command_approve_luto_portfolio_import(jsonb_build_object(
    'organizationId', v_org, 'actorProfileId', v_ator, 'importJobId', v_job,
    'expectedFamilies', jsonb_array_length(v_familias),
    'options', jsonb_build_object('createFutureBilling', false, 'releaseOpenInstallments', false)
  ));
  v_res := gestor.command_commit_luto_portfolio_import(jsonb_build_object(
    'organizationId', v_org, 'actorProfileId', v_ator, 'importJobId', v_job
  ));
  if v_res->>'status' <> 'COMMITTED' then
    raise exception '60_gestorflow: carteira da Luto não gravada: %', v_res;
  end if;

  delete from gestor.membership_roles mr
  using gestor.organization_memberships m
  where mr.membership_id = m.id
    and m.organization_id = v_org and m.profile_id = v_ator
    and mr.role_id = v_owner;

  update gestor.scheduled_jobs set enabled = false where organization_id = v_org and enabled;
end
$gestor_luto$;
