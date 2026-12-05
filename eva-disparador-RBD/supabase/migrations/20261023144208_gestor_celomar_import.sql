-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170017_celomar_import.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente 17: importação dos contratos em andamento do Celomar (vendas
-- parceladas e locações semanais) a partir das planilhas de
-- templates/imports/celomar/.
--
-- Fluxo: a tela valida os CSVs (simulação, sem gravar), a Edge Function
-- celomar-import calcula hashes e cifra CPF/CNPJ, placa e contatos, e chama
-- os comandos abaixo, um contrato por chamada:
--   gestor.command_start_celomar_import(input)      -> lote em import_jobs
--   gestor.command_import_celomar_agreement(input)  -> cliente, motorista,
--       veículo, acordo, plano com termos e parcelas históricas
--   gestor.command_finish_celomar_import(input)     -> fecha o lote
--
-- Regras:
-- * Idempotente pelo número do contrato: reenviar o mesmo contrato devolve
--   ALREADY_IMPORTED sem gravar nada; dados diferentes devolvem CONFLICT.
-- * O cronograma histórico é gravado exatamente como veio: nada é
--   recalculado. Parcelas pagas entram como PAID e nenhuma fatura, cobrança
--   ou evento de integração é criado; portanto nada vai ao gateway (Asaas ou
--   o gateway manual). Parcelas em aberto ficam OPEN ou OVERDUE para a régua emitir.
-- * Termos de juros e taxas (docs/28 seção 2) vão para o plano como snapshot.

-- ---------------------------------------------------------------------------
-- 0. Colunas de termos e da divisão principal/juros
-- ---------------------------------------------------------------------------
-- São criadas pela migration 202610170003 (frente 6), que roda antes desta.
-- Os "if not exists" só agem em bases sem aquela migration e mantêm os mesmos
-- nomes, tipos e padrões; constraints e gatilhos continuam sendo dela.
alter table gestor.receivable_plans
  add column if not exists financing_monthly_rate_basis_points integer not null default 0,
  add column if not exists amortization_method text not null default 'LINEAR',
  add column if not exists late_interest_monthly_basis_points integer not null default 0,
  add column if not exists late_interest_mode text not null default 'DAILY_SIMPLE';

alter table gestor.receivable_installments
  add column if not exists principal_cents bigint,
  add column if not exists interest_cents bigint not null default 0;

-- ---------------------------------------------------------------------------
-- 1. Tipo de lote
-- ---------------------------------------------------------------------------
alter table gestor.import_jobs
  drop constraint if exists import_jobs_import_type_check;
alter table gestor.import_jobs
  add constraint import_jobs_import_type_check
  check (import_type in (
    'CUSTOMERS',
    'DEPENDENTS',
    'LEGACY_CONTRACTS',
    'OPEN_BALANCES',
    'SELLERS',
    'CELOMAR_CONTRACTS'
  ));

-- Localiza rapidamente contratos importados (idempotência).
create index if not exists asset_agreements_import_source_idx
  on gestor.asset_agreements (organization_id, (metadata ->> 'importSource'))
  where metadata ? 'importSource';

-- ---------------------------------------------------------------------------
-- 2. Funções auxiliares (internas)
-- ---------------------------------------------------------------------------

-- Impressão digital estável do contrato: o input sem campos cifrados (que
-- mudam a cada envio por causa do IV aleatório) nem campos do lote.
create or replace function gestor_private.celomar_import_fingerprint(input jsonb)
returns text
language sql
immutable
set search_path = pg_catalog, gestor, extensions
as $$
  select encode(
    digest(
      (
        (input - 'organizationId' - 'importJobId' - 'rowNumber' - 'tenantSlug'
          - 'sourceFile' - 'sourceLine' - 'scheduleDifferenceCents')
        || jsonb_build_object(
          'customer',
          coalesce(input -> 'customer', '{}'::jsonb)
            - 'encryptedPrivateData' - 'billingContactCiphertext' - 'billingEmailCiphertext',
          'driver',
          case
            when jsonb_typeof(input -> 'driver') = 'object'
              then (input -> 'driver')
                - 'encryptedPrivateData' - 'billingContactCiphertext' - 'billingEmailCiphertext'
            else 'null'::jsonb
          end,
          'vehicle',
          coalesce(input -> 'vehicle', '{}'::jsonb) - 'encryptedVehicleData'
        )
      )::text,
      'sha256'
    ),
    'hex'
  );
$$;

-- Cliente ou motorista. Reaproveita a contraparte com o mesmo CPF/CNPJ (hash)
-- e só preenche contatos que estavam vazios; nunca sobrescreve cadastro
-- existente. Devolve {id, created}.
create or replace function gestor_private.celomar_import_party(
  target_org_id uuid,
  party jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_party_type text := upper(coalesce(party ->> 'partyType', ''));
  v_identifier_type text := upper(coalesce(party ->> 'identifierType', ''));
  v_identifier_hash text := nullif(btrim(party ->> 'identifierHash'), '');
  v_identifier_last4 text := party ->> 'identifierLast4';
  v_display_name text := nullif(btrim(party ->> 'displayName'), '');
  v_person_id uuid;
  v_counterparty_id uuid;
begin
  if jsonb_typeof(party) is distinct from 'object' then
    raise exception 'Cliente ausente no contrato importado.' using errcode = '22023';
  end if;
  if v_party_type not in ('PERSON', 'LEGAL_ENTITY')
     or v_identifier_type not in ('CPF', 'CNPJ')
     or (v_party_type = 'PERSON') <> (v_identifier_type = 'CPF') then
    raise exception 'Tipo de cliente e documento incompatíveis.' using errcode = '22023';
  end if;
  if v_display_name is null
     or v_identifier_hash is null
     or length(v_identifier_hash) < 32
     or coalesce(length(v_identifier_last4), 0) <> 4 then
    raise exception 'Identificação do cliente incompleta.' using errcode = '22023';
  end if;

  select c.id into v_counterparty_id
  from gestor.counterparties c
  where c.organization_id = target_org_id
    and c.identifier_type = v_identifier_type
    and c.identifier_hash = v_identifier_hash;

  if v_counterparty_id is not null then
    update gestor.counterparties c
    set external_reference = coalesce(
          c.external_reference,
          case
            when not exists (
              select 1 from gestor.counterparties other
              where other.organization_id = target_org_id
                and other.external_reference = nullif(party ->> 'externalReference', '')
            ) then nullif(party ->> 'externalReference', '')
          end
        ),
        billing_contact_ciphertext = coalesce(c.billing_contact_ciphertext, nullif(party ->> 'billingContactCiphertext', '')),
        billing_contact_hash = coalesce(c.billing_contact_hash, nullif(party ->> 'billingContactHash', '')),
        billing_contact_masked = coalesce(c.billing_contact_masked, nullif(party ->> 'billingContactMasked', '')),
        billing_email_ciphertext = coalesce(c.billing_email_ciphertext, nullif(party ->> 'billingEmailCiphertext', '')),
        billing_email_masked = coalesce(c.billing_email_masked, nullif(party ->> 'billingEmailMasked', ''))
    where c.id = v_counterparty_id;
    return jsonb_build_object('id', v_counterparty_id, 'created', false);
  end if;

  if v_party_type = 'PERSON' then
    select p.id into v_person_id
    from gestor.people p
    where p.organization_id = target_org_id
      and p.cpf_hash = v_identifier_hash
      and p.status <> 'MERGED'
    limit 1;

    if v_person_id is null then
      insert into gestor.people (
        organization_id, full_name, cpf_hash, cpf_last4,
        encrypted_private_data, source, status, created_by
      ) values (
        target_org_id, v_display_name, v_identifier_hash, v_identifier_last4,
        nullif(party ->> 'encryptedPrivateData', ''), 'IMPORT', 'ACTIVE', auth.uid()
      )
      returning id into v_person_id;
    end if;
  end if;

  insert into gestor.counterparties (
    organization_id, external_reference, party_type, person_id, display_name,
    legal_name, identifier_type, identifier_hash, identifier_last4,
    encrypted_private_data, billing_contact_ciphertext, billing_contact_hash,
    billing_contact_masked, billing_email_ciphertext, billing_email_masked,
    status, metadata, created_by
  ) values (
    target_org_id,
    case
      when not exists (
        select 1 from gestor.counterparties other
        where other.organization_id = target_org_id
          and other.external_reference = nullif(party ->> 'externalReference', '')
      ) then nullif(party ->> 'externalReference', '')
    end,
    v_party_type,
    v_person_id,
    v_display_name,
    case when v_party_type = 'LEGAL_ENTITY' then v_display_name end,
    v_identifier_type,
    v_identifier_hash,
    v_identifier_last4,
    nullif(party ->> 'encryptedPrivateData', ''),
    nullif(party ->> 'billingContactCiphertext', ''),
    nullif(party ->> 'billingContactHash', ''),
    nullif(party ->> 'billingContactMasked', ''),
    nullif(party ->> 'billingEmailCiphertext', ''),
    nullif(party ->> 'billingEmailMasked', ''),
    'ACTIVE',
    jsonb_build_object('importSource', 'CELOMAR_IMPORT'),
    auth.uid()
  )
  returning id into v_counterparty_id;

  return jsonb_build_object('id', v_counterparty_id, 'created', true);
end;
$$;

-- Veículo: reaproveita pela placa (hash) ou pelo código; exige que esteja
-- disponível. Devolve {id, created}.
create or replace function gestor_private.celomar_import_vehicle(
  target_org_id uuid,
  vehicle jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_code text := nullif(btrim(vehicle ->> 'code'), '');
  v_plate_hash text := nullif(btrim(vehicle ->> 'plateHash'), '');
  v_make text := nullif(btrim(vehicle ->> 'make'), '');
  v_model text := nullif(btrim(vehicle ->> 'model'), '');
  v_manufacture_year integer := nullif(vehicle ->> 'manufactureYear', '')::integer;
  v_model_year integer := nullif(vehicle ->> 'modelYear', '')::integer;
  v_asset gestor.business_assets%rowtype;
  v_existing_plate text;
  v_asset_id uuid;
begin
  if jsonb_typeof(vehicle) is distinct from 'object' then
    raise exception 'Veículo ausente no contrato importado.' using errcode = '22023';
  end if;
  if v_code is null or v_plate_hash is null or v_make is null or v_model is null
     or v_manufacture_year is null or v_model_year is null then
    raise exception 'Identificação do veículo incompleta.' using errcode = '22023';
  end if;

  select a.* into v_asset
  from gestor.vehicles v
  join gestor.business_assets a on a.id = v.asset_id
  where v.organization_id = target_org_id
    and v.plate_hash = v_plate_hash
  for update of a;

  if v_asset.id is null then
    select a.* into v_asset
    from gestor.business_assets a
    where a.organization_id = target_org_id
      and a.code = v_code
    for update;

    if v_asset.id is not null then
      select v.plate_hash into v_existing_plate
      from gestor.vehicles v
      where v.asset_id = v_asset.id;
      if v_asset.asset_type <> 'VEHICLE'
         or (v_existing_plate is not null and v_existing_plate <> v_plate_hash) then
        raise exception 'Código % já pertence a outro bem cadastrado.', v_code
          using errcode = '23505';
      end if;
    end if;
  end if;

  if v_asset.id is not null then
    if v_asset.status <> 'AVAILABLE' then
      raise exception 'Veículo % não está disponível no sistema (situação %).', v_code, v_asset.status
        using errcode = '55000';
    end if;
    update gestor.vehicles v
    set plate_hash = v_plate_hash,
        plate_masked = coalesce(v.plate_masked, nullif(vehicle ->> 'plateMasked', ''))
    where v.asset_id = v_asset.id and v.plate_hash is null;
    return jsonb_build_object('id', v_asset.id, 'created', false);
  end if;

  insert into gestor.business_assets (
    organization_id, external_reference, code, asset_type, name, status,
    acquisition_date, acquisition_cost_cents, metadata, created_by
  ) values (
    target_org_id,
    case
      when not exists (
        select 1 from gestor.business_assets other
        where other.organization_id = target_org_id and other.external_reference = v_code
      ) then v_code
    end,
    v_code,
    'VEHICLE',
    coalesce(
      nullif(btrim(vehicle ->> 'name'), ''),
      concat_ws(' ', v_make, v_model, nullif(btrim(vehicle ->> 'trim'), ''), v_model_year::text)
    ),
    'AVAILABLE',
    nullif(vehicle ->> 'acquisitionDate', '')::date,
    nullif(vehicle ->> 'acquisitionCostCents', '')::bigint,
    jsonb_build_object('importSource', 'CELOMAR_IMPORT'),
    auth.uid()
  )
  returning id into v_asset_id;

  insert into gestor.vehicles (
    asset_id, organization_id, plate_hash, plate_masked, renavam_hash,
    encrypted_vehicle_data, chassis_last6, make, model, trim,
    manufacture_year, model_year, color, fuel, usage_type, mileage
  ) values (
    v_asset_id,
    target_org_id,
    v_plate_hash,
    nullif(vehicle ->> 'plateMasked', ''),
    nullif(vehicle ->> 'renavamHash', ''),
    nullif(vehicle ->> 'encryptedVehicleData', ''),
    nullif(vehicle ->> 'chassisLast6', ''),
    v_make,
    v_model,
    nullif(btrim(vehicle ->> 'trim'), ''),
    v_manufacture_year,
    v_model_year,
    nullif(btrim(vehicle ->> 'color'), ''),
    nullif(btrim(vehicle ->> 'fuel'), ''),
    coalesce(nullif(vehicle ->> 'usageType', ''), 'STOCK'),
    coalesce(nullif(vehicle ->> 'mileage', '')::integer, 0)
  );

  return jsonb_build_object('id', v_asset_id, 'created', true);
end;
$$;

-- Registra o resultado da linha no lote (sem dados pessoais).
create or replace function gestor_private.celomar_import_record_row(
  target_org_id uuid,
  target_job_id uuid,
  target_row_number integer,
  row_status text,
  row_summary jsonb,
  row_errors jsonb,
  agreement_id uuid
)
returns void
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
begin
  if target_job_id is null then
    return;
  end if;

  insert into gestor.import_rows (
    organization_id, import_job_id, row_number, raw_data, normalized_data,
    status, errors, target_entity_type, target_entity_id
  ) values (
    target_org_id,
    target_job_id,
    target_row_number,
    jsonb_build_object('agreementNumber', row_summary ->> 'agreementNumber'),
    row_summary,
    row_status,
    coalesce(row_errors, '[]'::jsonb),
    'ASSET_AGREEMENT',
    agreement_id
  )
  on conflict (import_job_id, row_number) do update
  set normalized_data = excluded.normalized_data,
      status = excluded.status,
      errors = excluded.errors,
      target_entity_type = excluded.target_entity_type,
      target_entity_id = excluded.target_entity_id;

  update gestor.import_jobs j
  set imported_rows = (
        select count(*)::integer
        from gestor.import_rows r
        where r.import_job_id = target_job_id and r.status in ('IMPORTED', 'SKIPPED')
      ),
      status = case when j.status in ('UPLOADED', 'VALIDATED') then 'IMPORTING' else j.status end,
      started_at = coalesce(j.started_at, timezone('utc', now()))
  where j.id = target_job_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Comandos
-- ---------------------------------------------------------------------------

create or replace function gestor_private.celomar_import_assert_permission(
  target_org_id uuid,
  agreement_type text
)
returns void
language plpgsql
stable
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
begin
  if auth.uid() is null or coalesce(auth.role(), '') = 'service_role' then
    return;
  end if;
  if not gestor_private.has_permission(target_org_id, 'assets.write')
     or (agreement_type = 'VEHICLE_SALE' and not gestor_private.has_permission(target_org_id, 'vehicle_sales.write'))
     or (agreement_type = 'VEHICLE_RENTAL' and not gestor_private.has_permission(target_org_id, 'leases.write'))
     or (agreement_type is null and not (
       gestor_private.has_permission(target_org_id, 'vehicle_sales.write')
       or gestor_private.has_permission(target_org_id, 'leases.write')
     )) then
    raise exception 'Permissão negada para importar contratos.' using errcode = '42501';
  end if;
end;
$$;

-- Abre (ou reabre) o lote do arquivo. Idempotente por hash do arquivo.
create or replace function gestor.command_start_celomar_import(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input ->> 'organizationId', '')::uuid;
  v_sha text := lower(nullif(btrim(input ->> 'fileSha256'), ''));
  v_job gestor.import_jobs%rowtype;
begin
  if target_org_id is null then
    raise exception 'organizationId é obrigatório.' using errcode = '22023';
  end if;
  if v_sha is null or v_sha !~ '^[0-9a-f]{64}$' then
    raise exception 'fileSha256 inválido.' using errcode = '22023';
  end if;
  perform gestor_private.celomar_import_assert_permission(target_org_id, null);

  insert into gestor.import_jobs (
    organization_id, import_type, file_name, file_sha256, status,
    total_rows, valid_rows, invalid_rows, report, started_by, started_at
  ) values (
    target_org_id,
    'CELOMAR_CONTRACTS',
    coalesce(nullif(btrim(input ->> 'fileName'), ''), 'celomar.csv'),
    v_sha,
    'VALIDATED',
    greatest(coalesce(nullif(input ->> 'totalRows', '')::integer, 0), 0),
    greatest(coalesce(nullif(input ->> 'validRows', '')::integer, 0), 0),
    greatest(coalesce(nullif(input ->> 'invalidRows', '')::integer, 0), 0),
    coalesce(input -> 'report', '{}'::jsonb),
    auth.uid(),
    timezone('utc', now())
  )
  on conflict (organization_id, import_type, file_sha256) do update
  set status = case
        when gestor.import_jobs.status in ('COMPLETED', 'COMPLETED_WITH_ERRORS', 'FAILED', 'CANCELLED')
          then 'VALIDATED'
        else gestor.import_jobs.status
      end,
      completed_at = null
  returning * into v_job;

  return jsonb_build_object(
    'importJobId', v_job.id,
    'status', v_job.status,
    'importedRows', v_job.imported_rows
  );
end;
$$;

create or replace function gestor.command_import_celomar_agreement(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input ->> 'organizationId', '')::uuid;
  v_job_id uuid := nullif(input ->> 'importJobId', '')::uuid;
  v_row_number integer := nullif(input ->> 'rowNumber', '')::integer;
  v_agreement jsonb := coalesce(input -> 'agreement', '{}'::jsonb);
  v_terms jsonb := coalesce(input -> 'terms', '{}'::jsonb);
  v_items jsonb := coalesce(input -> 'installments', '[]'::jsonb);
  v_norm jsonb;
  v_type text := upper(coalesce(v_agreement ->> 'type', ''));
  v_number text := nullif(btrim(v_agreement ->> 'number'), '');
  v_today date := timezone('America/Sao_Paulo', now())::date;
  v_fingerprint text;
  v_existing gestor.asset_agreements%rowtype;
  v_existing_plan_id uuid;
  v_response jsonb;
  v_summary jsonb;
  -- termos
  v_rate integer := coalesce(nullif(v_terms ->> 'financingMonthlyRateBasisPoints', '')::integer, 0);
  v_method text := upper(coalesce(nullif(v_terms ->> 'amortizationMethod', ''), 'LINEAR'));
  v_late_fee integer := coalesce(nullif(v_terms ->> 'lateFeeBasisPoints', '')::integer, 0);
  v_late_interest integer := coalesce(nullif(v_terms ->> 'lateInterestMonthlyBasisPoints', '')::integer, 0);
  v_grace integer := coalesce(nullif(v_terms ->> 'graceDays', '')::integer, 0);
  -- contrato
  v_frequency text;
  v_principal bigint;
  v_sale_price bigint;
  v_down_payment bigint;
  v_declared_count integer;
  v_starts_at date;
  v_ends_at date;
  v_first_due date;
  v_deposit bigint;
  v_count integer;
  v_installment_count integer;
  v_generated integer := 0;
  -- entidades
  v_customer jsonb;
  v_driver jsonb;
  v_vehicle jsonb;
  v_agreement_id uuid;
  v_plan_id uuid;
  v_agreement_status text;
  v_plan_status text;
  v_asset_status text;
  v_paid_count integer;
  v_open_count integer;
  v_overdue_count integer;
  v_partial jsonb;
begin
  if target_org_id is null then
    raise exception 'organizationId é obrigatório.' using errcode = '22023';
  end if;
  if v_type not in ('VEHICLE_SALE', 'VEHICLE_RENTAL') then
    raise exception 'Tipo de contrato inválido: use VEHICLE_SALE ou VEHICLE_RENTAL.' using errcode = '22023';
  end if;
  if v_number is null or length(v_number) > 60 then
    raise exception 'Número do contrato é obrigatório (até 60 caracteres).' using errcode = '22023';
  end if;
  if jsonb_typeof(v_items) <> 'array' then
    raise exception 'installments precisa ser uma lista.' using errcode = '22023';
  end if;

  perform gestor_private.celomar_import_assert_permission(target_org_id, v_type);

  if v_job_id is not null and not exists (
    select 1 from gestor.import_jobs j
    where j.id = v_job_id
      and j.organization_id = target_org_id
      and j.import_type = 'CELOMAR_CONTRACTS'
  ) then
    raise exception 'Lote de importação não encontrado.' using errcode = '22023';
  end if;
  if v_job_id is not null and (v_row_number is null or v_row_number < 1) then
    raise exception 'rowNumber é obrigatório com importJobId.' using errcode = '22023';
  end if;

  -- Uma importação por organização de cada vez: evita corrida entre dois
  -- envios do mesmo contrato, cliente ou veículo.
  perform pg_advisory_xact_lock(hashtextextended('celomar-import:' || target_org_id::text, 0));

  v_fingerprint := gestor_private.celomar_import_fingerprint(input);

  -- Idempotência pelo número do contrato.
  select * into v_existing
  from gestor.asset_agreements a
  where a.organization_id = target_org_id
    and a.number = v_number;

  if v_existing.id is not null then
    select p.id into v_existing_plan_id
    from gestor.receivable_plans p
    where p.agreement_id = v_existing.id
    order by p.created_at
    limit 1;

    if v_existing.metadata ->> 'importSource' = 'CELOMAR_IMPORT'
       and v_existing.metadata ->> 'importFingerprint' = v_fingerprint then
      v_response := jsonb_build_object(
        'status', 'ALREADY_IMPORTED',
        'agreementId', v_existing.id,
        'agreementNumber', v_number,
        'agreementStatus', v_existing.status,
        'receivablePlanId', v_existing_plan_id
      );
      perform gestor_private.celomar_import_record_row(
        target_org_id, v_job_id, v_row_number, 'SKIPPED', v_response, '[]'::jsonb, v_existing.id
      );
    else
      v_response := jsonb_build_object(
        'status', 'CONFLICT',
        'agreementId', v_existing.id,
        'agreementNumber', v_number,
        'message', case
          when v_existing.metadata ->> 'importSource' = 'CELOMAR_IMPORT'
            then format('Contrato %s já foi importado com outros dados; nada foi alterado.', v_number)
          else format('Já existe um contrato %s cadastrado no sistema; nada foi alterado.', v_number)
        end
      );
      perform gestor_private.celomar_import_record_row(
        target_org_id, v_job_id, v_row_number, 'DUPLICATE', v_response,
        jsonb_build_array(v_response ->> 'message'), v_existing.id
      );
    end if;
    return v_response;
  end if;

  -- Termos (mesmos limites de gestor_private.resolve_charge_terms, migration 202610170003).
  if v_rate not between 0 and 2000
     or v_late_fee not between 0 and 10000
     or v_late_interest not between 0 and 2000
     or v_grace not between 0 and 90 then
    raise exception 'Termos de cobrança fora dos limites.' using errcode = '22023';
  end if;
  if v_method not in ('PRICE', 'LINEAR') or (v_rate > 0) <> (v_method = 'PRICE') then
    raise exception 'amortizationMethod incompatível com a taxa: PRICE com juros, LINEAR sem juros.'
      using errcode = '22023';
  end if;

  if v_type = 'VEHICLE_SALE' then
    v_frequency := upper(coalesce(nullif(v_agreement ->> 'frequency', ''), 'MONTHLY'));
    v_sale_price := nullif(v_agreement ->> 'salePriceCents', '')::bigint;
    v_down_payment := coalesce(nullif(v_agreement ->> 'downPaymentCents', '')::bigint, 0);
    v_principal := nullif(v_agreement ->> 'financedPrincipalCents', '')::bigint;
    v_declared_count := nullif(v_agreement ->> 'declaredInstallmentCount', '')::integer;
    v_starts_at := nullif(v_agreement ->> 'saleDate', '')::date;
    v_first_due := nullif(v_agreement ->> 'firstDueDate', '')::date;
    if v_frequency not in ('MONTHLY', 'WEEKLY') then
      raise exception 'Periodicidade da venda inválida.' using errcode = '22023';
    end if;
    if v_rate > 0 and v_frequency <> 'MONTHLY' then
      raise exception 'Juros de parcelamento só valem para venda mensal.' using errcode = '22023';
    end if;
    if v_sale_price is null or v_sale_price <= 0
       or v_principal is null or v_principal <= 0
       or v_down_payment < 0
       or v_down_payment + v_principal > v_sale_price then
      raise exception 'Valores da venda inválidos: entrada + financiado não pode passar do valor da venda.'
        using errcode = '22023';
    end if;
    if v_declared_count is null or v_declared_count not between 1 and 480 then
      raise exception 'Número de parcelas inválido.' using errcode = '22023';
    end if;
    if v_starts_at is null or v_starts_at > v_today or v_first_due is null then
      raise exception 'Datas da venda inválidas.' using errcode = '22023';
    end if;
  else
    if v_rate <> 0 then
      raise exception 'Locação usa juros de parcelamento 0.' using errcode = '22023';
    end if;
    v_frequency := 'WEEKLY';
    v_principal := nullif(v_agreement ->> 'weeklyAmountCents', '')::bigint;
    v_deposit := coalesce(nullif(v_agreement ->> 'securityDepositCents', '')::bigint, 0);
    v_starts_at := nullif(v_agreement ->> 'startsAt', '')::date;
    v_ends_at := nullif(v_agreement ->> 'endsAt', '')::date;
    v_first_due := coalesce(nullif(v_agreement ->> 'firstDueDate', '')::date, v_starts_at);
    if v_principal is null or v_principal <= 0 or v_deposit < 0 then
      raise exception 'Valor semanal ou caução inválidos.' using errcode = '22023';
    end if;
    if v_starts_at is null or (v_ends_at is not null and v_ends_at < v_starts_at) then
      raise exception 'Datas da locação inválidas.' using errcode = '22023';
    end if;
  end if;

  -- Parcelas históricas, normalizadas e validadas antes de qualquer gravação.
  -- A divisão principal/juros vem pronta do importador; nada é recalculado.
  select coalesce(
           jsonb_agg(
             jsonb_build_object(
               'sequence', (item ->> 'sequence')::integer,
               'due_date', (item ->> 'dueDate')::date,
               'amount_cents', (item ->> 'amountCents')::bigint,
               'principal_cents', coalesce(
                 nullif(item ->> 'principalCents', '')::bigint,
                 (item ->> 'amountCents')::bigint - coalesce(nullif(item ->> 'interestCents', '')::bigint, 0)
               ),
               'interest_cents', coalesce(nullif(item ->> 'interestCents', '')::bigint, 0),
               'paid_amount_cents', coalesce(nullif(item ->> 'paidAmountCents', '')::bigint, 0),
               'paid_at', nullif(item ->> 'paidAt', '')::date
             )
           ),
           '[]'::jsonb
         )
  into v_norm
  from jsonb_array_elements(v_items) as item;

  v_count := jsonb_array_length(v_norm);
  if v_count > 480 then
    raise exception 'Cronograma com mais de 480 parcelas.' using errcode = '22023';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(v_norm) as i(
      sequence integer, due_date date, amount_cents bigint, principal_cents bigint,
      interest_cents bigint, paid_amount_cents bigint, paid_at date
    )
    where i.sequence is null or i.sequence < 1
       or i.due_date is null
       or i.amount_cents is null or i.amount_cents <= 0
       or i.principal_cents < 0 or i.interest_cents < 0
       or i.principal_cents + i.interest_cents <> i.amount_cents
       or i.paid_amount_cents < 0
       or (i.paid_amount_cents > 0 and i.paid_at is null)
       or i.paid_at > v_today
  ) then
    raise exception 'Parcela histórica inválida: confira número, vencimento, valor, divisão principal/juros e pagamento.'
      using errcode = '22023';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(v_norm) as i(sequence integer)
    group by i.sequence
    having count(*) > 1
  ) then
    raise exception 'Número de parcela repetido no contrato %.', v_number using errcode = '22023';
  end if;

  if v_count > 0 then
    select min(i.due_date) into v_first_due
    from jsonb_to_recordset(v_norm) as i(due_date date);
  end if;
  v_installment_count := case
    when v_type = 'VEHICLE_SALE' then case when v_count > 0 then v_count else v_declared_count end
  end;

  -- Cliente, motorista e veículo.
  v_customer := gestor_private.celomar_import_party(target_org_id, input -> 'customer');
  if jsonb_typeof(input -> 'driver') = 'object' then
    if v_type <> 'VEHICLE_RENTAL' then
      raise exception 'Motorista só existe em locação.' using errcode = '22023';
    end if;
    if upper(coalesce(input -> 'driver' ->> 'identifierType', '')) <> 'CPF' then
      raise exception 'Motorista precisa ter CPF.' using errcode = '22023';
    end if;
    v_driver := gestor_private.celomar_import_party(target_org_id, input -> 'driver');
  else
    if v_type = 'VEHICLE_RENTAL' and upper(coalesce(input -> 'customer' ->> 'identifierType', '')) <> 'CPF' then
      raise exception 'Locação para empresa exige motorista com CPF.' using errcode = '22023';
    end if;
    v_driver := v_customer;
  end if;
  v_vehicle := gestor_private.celomar_import_vehicle(target_org_id, input -> 'vehicle');

  -- Parcelas parciais guardam a data do pagamento no acordo (paid_at da
  -- parcela só é preenchido quando ela está quitada).
  select coalesce(
           jsonb_agg(
             jsonb_build_object(
               'sequence', i.sequence,
               'paidAt', i.paid_at,
               'paidAmountCents', i.paid_amount_cents
             )
             order by i.sequence
           ),
           '[]'::jsonb
         )
  into v_partial
  from jsonb_to_recordset(v_norm) as i(
    sequence integer, amount_cents bigint, paid_amount_cents bigint, paid_at date
  )
  where i.paid_amount_cents > 0 and i.paid_amount_cents < i.amount_cents;

  insert into gestor.asset_agreements (
    organization_id, number, agreement_type, asset_id, counterparty_id,
    status, starts_at, ends_at, activated_at, total_contract_cents,
    recurring_amount_cents, due_day, terms_snapshot, metadata, created_by
  ) values (
    target_org_id,
    v_number,
    v_type,
    (v_vehicle ->> 'id')::uuid,
    (v_customer ->> 'id')::uuid,
    'ACTIVE',
    v_starts_at,
    v_ends_at,
    timezone('utc', now()),
    case when v_type = 'VEHICLE_SALE' then v_sale_price end,
    case when v_type = 'VEHICLE_RENTAL' then v_principal end,
    case
      when v_frequency = 'MONTHLY' and extract(day from v_first_due) <= 28
        then extract(day from v_first_due)::integer
    end,
    jsonb_build_object(
      'financingMonthlyRateBasisPoints', v_rate,
      'amortizationMethod', v_method,
      'lateFeeBasisPoints', v_late_fee,
      'lateInterestMonthlyBasisPoints', v_late_interest,
      'graceDays', v_grace,
      'scheduleImportedAsIs', v_count > 0
    ),
    jsonb_build_object(
      'importSource', 'CELOMAR_IMPORT',
      'importFingerprint', v_fingerprint,
      'importJobId', v_job_id,
      'importedAt', timezone('utc', now()),
      'sourceFile', input ->> 'sourceFile',
      'sourceLine', nullif(input ->> 'sourceLine', '')::integer,
      'declaredInstallmentCount', v_declared_count,
      'scheduleDifferenceCents', nullif(input ->> 'scheduleDifferenceCents', '')::bigint,
      'partialPayments', v_partial
    ),
    auth.uid()
  )
  returning id into v_agreement_id;

  if v_type = 'VEHICLE_SALE' then
    insert into gestor.vehicle_sales (
      agreement_id, organization_id, sale_mode, sale_price_cents,
      down_payment_cents, financed_principal_cents, installment_count,
      first_due_date, installment_frequency, contract_interest_basis_points,
      delivery_date
    ) values (
      v_agreement_id, target_org_id, 'INSTALLMENT', v_sale_price,
      v_down_payment, v_principal, v_installment_count,
      v_first_due, v_frequency, v_rate,
      v_starts_at
    );
  else
    insert into gestor.vehicle_rentals (
      agreement_id, organization_id, driver_counterparty_id, rental_frequency,
      rental_amount_cents, security_deposit_cents, start_mileage,
      ride_hailing_platform
    ) values (
      v_agreement_id,
      target_org_id,
      (v_driver ->> 'id')::uuid,
      'WEEKLY',
      v_principal,
      v_deposit,
      coalesce(nullif(v_agreement ->> 'startMileage', '')::integer, 0),
      nullif(btrim(v_agreement ->> 'platform'), '')
    );
  end if;

  insert into gestor.receivable_plans (
    organization_id, agreement_id, counterparty_id, schedule_type, frequency,
    principal_cents, installment_count, first_due_date, due_day,
    late_fee_basis_points, daily_interest_basis_points, grace_days,
    financing_monthly_rate_basis_points, amortization_method,
    late_interest_monthly_basis_points, late_interest_mode,
    correction_mode, status, terms_snapshot
  ) values (
    target_org_id,
    v_agreement_id,
    (v_customer ->> 'id')::uuid,
    case when v_type = 'VEHICLE_SALE' then 'VEHICLE_SALE' else 'VEHICLE_RENT' end,
    v_frequency,
    v_principal,
    v_installment_count,
    v_first_due,
    case
      when v_frequency = 'MONTHLY' and extract(day from v_first_due) <= 28
        then extract(day from v_first_due)::integer
    end,
    v_late_fee,
    0,
    v_grace,
    v_rate,
    v_method,
    v_late_interest,
    'MONTHLY_PRO_RATA',
    'NONE',
    'ACTIVE',
    jsonb_build_object(
      'financingMonthlyRateBasisPoints', v_rate,
      'amortizationMethod', v_method,
      'lateFeeBasisPoints', v_late_fee,
      'lateInterestMonthlyBasisPoints', v_late_interest,
      'lateInterestMode', 'MONTHLY_PRO_RATA',
      'dailyInterestBasisPoints', 0,
      'graceDays', v_grace,
      'source', 'CELOMAR_IMPORT',
      'scheduleImportedAsIs', v_count > 0
    )
  )
  returning id into v_plan_id;

  -- Cronograma exatamente como veio. Sem invoice_id: nenhuma cobrança no gateway.
  insert into gestor.receivable_installments (
    organization_id, receivable_plan_id, sequence, due_date,
    original_amount_cents, principal_cents, interest_cents,
    paid_amount_cents, status, paid_at
  )
  select
    target_org_id,
    v_plan_id,
    i.sequence,
    i.due_date,
    i.amount_cents,
    i.principal_cents,
    i.interest_cents,
    i.paid_amount_cents,
    case
      when i.paid_amount_cents >= i.amount_cents then 'PAID'
      when i.paid_amount_cents > 0 then 'PARTIALLY_PAID'
      when i.due_date < v_today then 'OVERDUE'
      else 'OPEN'
    end,
    case
      when i.paid_amount_cents >= i.amount_cents
        then (i.paid_at + time '12:00') at time zone 'America/Sao_Paulo'
    end
  from jsonb_to_recordset(v_norm) as i(
    sequence integer, due_date date, amount_cents bigint, principal_cents bigint,
    interest_cents bigint, paid_amount_cents bigint, paid_at date
  )
  order by i.sequence;

  -- Venda sem histórico: o sistema gera o cronograma pelos termos do plano.
  if v_type = 'VEHICLE_SALE' and v_count = 0 then
    v_generated := gestor_private.generate_receivable_installments(v_plan_id);
    update gestor.receivable_installments ri
    set principal_cents = coalesce(ri.principal_cents, ri.original_amount_cents - ri.interest_cents),
        status = case when ri.status in ('OPEN', 'PLANNED') and ri.due_date < v_today then 'OVERDUE' else ri.status end
    where ri.receivable_plan_id = v_plan_id;
  end if;
  -- Locação sem histórico: a geração recorrente (GENERATE_ASSET_RECEIVABLES)
  -- cria as semanas a partir de first_due_date.

  select
    count(*) filter (where ri.status = 'PAID'),
    count(*) filter (where ri.status <> 'PAID'),
    count(*) filter (where ri.status <> 'PAID' and ri.due_date < v_today)
  into v_paid_count, v_open_count, v_overdue_count
  from gestor.receivable_installments ri
  where ri.receivable_plan_id = v_plan_id;

  if v_type = 'VEHICLE_RENTAL' and v_ends_at is not null and v_ends_at < v_today then
    v_agreement_status := 'COMPLETED';
  elsif v_type = 'VEHICLE_SALE' and v_paid_count > 0 and v_open_count = 0 then
    v_agreement_status := 'COMPLETED';
  elsif v_overdue_count > 0 then
    v_agreement_status := 'OVERDUE';
  else
    v_agreement_status := 'ACTIVE';
  end if;
  v_plan_status := case when v_agreement_status = 'COMPLETED' then 'COMPLETED' else 'ACTIVE' end;
  v_asset_status := case
    when v_type = 'VEHICLE_SALE' then 'SOLD'
    when v_agreement_status = 'COMPLETED' then 'AVAILABLE'
    else 'RENTED'
  end;

  update gestor.asset_agreements
  set status = v_agreement_status
  where id = v_agreement_id and status is distinct from v_agreement_status;
  update gestor.receivable_plans
  set status = v_plan_status
  where id = v_plan_id and status is distinct from v_plan_status;
  update gestor.business_assets
  set status = v_asset_status, updated_at = timezone('utc', now())
  where id = (v_vehicle ->> 'id')::uuid and organization_id = target_org_id;

  if v_job_id is not null then
    insert into gestor.import_rollback_entries (
      organization_id, import_job_id, entity_type, entity_id, operation, after_snapshot
    )
    select target_org_id, v_job_id, e.entity_type, e.entity_id, e.operation, e.snapshot
    from (values
      ('asset_agreement', v_agreement_id, 'INSERT', jsonb_build_object('number', v_number)),
      ('receivable_plan', v_plan_id, 'INSERT', jsonb_build_object('installments', v_count + v_generated)),
      (
        'counterparty',
        (v_customer ->> 'id')::uuid,
        case when (v_customer ->> 'created')::boolean then 'INSERT' else 'LINK' end,
        '{}'::jsonb
      ),
      (
        'business_asset',
        (v_vehicle ->> 'id')::uuid,
        case when (v_vehicle ->> 'created')::boolean then 'INSERT' else 'LINK' end,
        jsonb_build_object('status', v_asset_status)
      )
    ) as e(entity_type, entity_id, operation, snapshot)
    union all
    select target_org_id, v_job_id, 'counterparty', (v_driver ->> 'id')::uuid,
      case when (v_driver ->> 'created')::boolean then 'INSERT' else 'LINK' end, '{}'::jsonb
    where (v_driver ->> 'id') <> (v_customer ->> 'id');
  end if;

  v_response := jsonb_build_object(
    'status', 'IMPORTED',
    'agreementId', v_agreement_id,
    'agreementNumber', v_number,
    'agreementType', v_type,
    'agreementStatus', v_agreement_status,
    'counterpartyId', (v_customer ->> 'id')::uuid,
    'driverCounterpartyId', (v_driver ->> 'id')::uuid,
    'assetId', (v_vehicle ->> 'id')::uuid,
    'receivablePlanId', v_plan_id,
    'installments', v_count + v_generated,
    'generatedInstallments', v_generated,
    'paidInstallments', v_paid_count,
    'overdueInstallments', v_overdue_count
  );
  v_summary := v_response || jsonb_build_object(
    'terms', v_terms,
    'schedule', v_items
  );
  perform gestor_private.celomar_import_record_row(
    target_org_id, v_job_id, v_row_number, 'IMPORTED', v_summary, '[]'::jsonb, v_agreement_id
  );
  return v_response;
end;
$$;

-- Registra no lote um contrato que falhou na gravação (a transação do
-- contrato foi desfeita; o lote continua).
create or replace function gestor.command_record_celomar_import_failure(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  target_org_id uuid := nullif(input ->> 'organizationId', '')::uuid;
  v_job_id uuid := nullif(input ->> 'importJobId', '')::uuid;
  v_row_number integer := nullif(input ->> 'rowNumber', '')::integer;
begin
  perform gestor_private.celomar_import_assert_permission(target_org_id, null);
  if v_job_id is null or v_row_number is null or not exists (
    select 1 from gestor.import_jobs j
    where j.id = v_job_id and j.organization_id = target_org_id
      and j.import_type = 'CELOMAR_CONTRACTS'
  ) then
    raise exception 'Lote de importação não encontrado.' using errcode = '22023';
  end if;
  perform gestor_private.celomar_import_record_row(
    target_org_id, v_job_id, v_row_number, 'FAILED',
    jsonb_build_object('agreementNumber', left(coalesce(input ->> 'agreementNumber', ''), 60)),
    jsonb_build_array(left(coalesce(input ->> 'message', 'Falha ao gravar.'), 500)),
    null
  );
  return jsonb_build_object('recorded', true);
end;
$$;

create or replace function gestor.command_finish_celomar_import(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  target_org_id uuid := nullif(input ->> 'organizationId', '')::uuid;
  v_job_id uuid := nullif(input ->> 'importJobId', '')::uuid;
  v_imported integer;
  v_skipped integer;
  v_failed integer;
  v_status text;
begin
  perform gestor_private.celomar_import_assert_permission(target_org_id, null);
  if not exists (
    select 1 from gestor.import_jobs j
    where j.id = v_job_id and j.organization_id = target_org_id
      and j.import_type = 'CELOMAR_CONTRACTS'
  ) then
    raise exception 'Lote de importação não encontrado.' using errcode = '22023';
  end if;

  select
    count(*) filter (where status = 'IMPORTED'),
    count(*) filter (where status = 'SKIPPED'),
    count(*) filter (where status in ('FAILED', 'DUPLICATE', 'INVALID'))
  into v_imported, v_skipped, v_failed
  from gestor.import_rows
  where import_job_id = v_job_id;

  v_status := case when v_failed > 0 then 'COMPLETED_WITH_ERRORS' else 'COMPLETED' end;
  update gestor.import_jobs
  set status = v_status,
      imported_rows = v_imported + v_skipped,
      completed_at = timezone('utc', now()),
      report = report || jsonb_build_object(
        'imported', v_imported,
        'alreadyImported', v_skipped,
        'failed', v_failed
      )
  where id = v_job_id;

  return jsonb_build_object(
    'importJobId', v_job_id,
    'status', v_status,
    'imported', v_imported,
    'alreadyImported', v_skipped,
    'failed', v_failed
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Permissões de execução
-- ---------------------------------------------------------------------------
revoke all on function gestor_private.celomar_import_fingerprint(jsonb) from public, anon, authenticated;
revoke all on function gestor_private.celomar_import_party(uuid, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.celomar_import_vehicle(uuid, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.celomar_import_record_row(uuid, uuid, integer, text, jsonb, jsonb, uuid)
  from public, anon, authenticated;
revoke all on function gestor_private.celomar_import_assert_permission(uuid, text) from public, anon, authenticated;
revoke all on function gestor.command_start_celomar_import(jsonb) from public, anon;
revoke all on function gestor.command_import_celomar_agreement(jsonb) from public, anon;
revoke all on function gestor.command_record_celomar_import_failure(jsonb) from public, anon;
revoke all on function gestor.command_finish_celomar_import(jsonb) from public, anon;

grant execute on function gestor.command_start_celomar_import(jsonb) to authenticated, service_role;
grant execute on function gestor.command_import_celomar_agreement(jsonb) to authenticated, service_role;
grant execute on function gestor.command_record_celomar_import_failure(jsonb) to authenticated, service_role;
grant execute on function gestor.command_finish_celomar_import(jsonb) to authenticated, service_role;

commit;

reset search_path;
