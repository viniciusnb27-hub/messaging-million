-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170020_counterparty_address.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Endereço e CNH no cadastro de cliente (gestor.counterparties) e registro de
-- acesso aos dados completos do contrato (Edge Function contract-data).
--
-- Endereço: colunas em texto, como em gestor.addresses.
-- CNH: segue o padrão dos demais dados sensíveis do cadastro
-- (identifier_hash/identifier_last4/encrypted_private_data e
-- billing_contact_hash/billing_contact_ciphertext): hash com pepper para busca,
-- final de 4 dígitos para exibição e o número completo cifrado (AES-GCM,
-- DATA_ENCRYPTION_KEY) pela Edge Function asset-operations. O banco nunca vê o
-- número da CNH em claro.

alter table gestor.counterparties
  add column if not exists postal_code text,
  add column if not exists street text,
  add column if not exists number text,
  add column if not exists complement text,
  add column if not exists district text,
  add column if not exists city text,
  add column if not exists state text,
  add column if not exists driver_license_hash text,
  add column if not exists driver_license_last4 text,
  add column if not exists driver_license_ciphertext text;

comment on column gestor.counterparties.driver_license_hash is
  'SHA-256 com pepper do número da CNH (namespace driver-license).';
comment on column gestor.counterparties.driver_license_last4 is
  'Últimos 4 dígitos da CNH, para exibição.';
comment on column gestor.counterparties.driver_license_ciphertext is
  'Número da CNH cifrado pela Edge Function (formato v1.<iv>.<dados>).';

alter table gestor.counterparties
  drop constraint if exists counterparties_postal_code_format,
  add constraint counterparties_postal_code_format
    check (postal_code is null or postal_code ~ '^[0-9]{8}$'),
  drop constraint if exists counterparties_state_format,
  add constraint counterparties_state_format
    check (state is null or state ~ '^[A-Z]{2}$'),
  drop constraint if exists counterparties_address_lengths,
  add constraint counterparties_address_lengths
    check (
      coalesce(char_length(street), 0) <= 200
      and coalesce(char_length(number), 0) <= 20
      and coalesce(char_length(complement), 0) <= 120
      and coalesce(char_length(district), 0) <= 120
      and coalesce(char_length(city), 0) <= 120
    ),
  drop constraint if exists counterparties_driver_license_complete,
  add constraint counterparties_driver_license_complete
    check (
      (driver_license_hash is null and driver_license_last4 is null and driver_license_ciphertext is null)
      or (
        driver_license_hash is not null
        and driver_license_last4 ~ '^[0-9]{4}$'
        and driver_license_ciphertext like 'v1.%'
      )
    );

-- Mesma função de 202609200022_asset_master_commands.sql, agora com endereço
-- (postalCode, street, number, complement, district, city, state) e CNH
-- (driverLicenseHash, driverLicenseLast4, driverLicenseCiphertext).
-- Endereço informado substitui o endereço anterior inteiro; sem endereço no
-- input, o gravado é mantido. CNH idem.
create or replace function gestor.command_upsert_counterparty(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'asset:upsert_counterparty';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_party_type text := input->>'partyType';
  v_identifier_type text := input->>'identifierType';
  v_identifier_hash text := input->>'identifierHash';
  v_identifier_last4 text := input->>'identifierLast4';
  v_person_id uuid := nullif(input->>'personId', '')::uuid;
  v_postal_code text := nullif(regexp_replace(coalesce(input->>'postalCode', ''), '[^0-9]', '', 'g'), '');
  v_street text := nullif(btrim(coalesce(input->>'street', '')), '');
  v_number text := nullif(btrim(coalesce(input->>'number', '')), '');
  v_complement text := nullif(btrim(coalesce(input->>'complement', '')), '');
  v_district text := nullif(btrim(coalesce(input->>'district', '')), '');
  v_city text := nullif(btrim(coalesce(input->>'city', '')), '');
  v_state text := nullif(upper(btrim(coalesce(input->>'state', ''))), '');
  v_has_address boolean;
  v_driver_license_hash text := nullif(input->>'driverLicenseHash', '');
  v_driver_license_last4 text := nullif(input->>'driverLicenseLast4', '');
  v_driver_license_ciphertext text := nullif(input->>'driverLicenseCiphertext', '');
  v_has_driver_license boolean;
  v_counterparty_id uuid;
  v_response jsonb;
begin
  if v_key is null or length(v_key) < 8 then
    raise exception 'idempotencyKey is required';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not (
       gestor_private.has_permission(target_org_id, 'customers.write')
       or gestor_private.has_permission(target_org_id, 'assets.write')
     ) then
    raise exception 'Customer or asset write permission required';
  end if;

  if v_party_type not in ('PERSON', 'LEGAL_ENTITY') then
    raise exception 'invalid party type';
  end if;
  if v_identifier_type not in ('CPF', 'CNPJ') then
    raise exception 'invalid identifier type';
  end if;
  if (v_party_type = 'PERSON' and v_identifier_type <> 'CPF')
     or (v_party_type = 'LEGAL_ENTITY' and v_identifier_type <> 'CNPJ') then
    raise exception 'party and identifier types are incompatible';
  end if;
  if nullif(input->>'displayName', '') is null
     or nullif(v_identifier_hash, '') is null
     or length(v_identifier_last4) <> 4 then
    raise exception 'counterparty identity is incomplete';
  end if;

  v_has_address := coalesce(
    v_postal_code, v_street, v_number, v_complement, v_district, v_city, v_state
  ) is not null;
  if v_has_address then
    if v_street is null or v_city is null or v_state is null then
      raise exception 'address requires street, city and state' using errcode = '22023';
    end if;
    if v_state !~ '^[A-Z]{2}$' then
      raise exception 'state must have 2 letters' using errcode = '22023';
    end if;
    if v_postal_code is not null and v_postal_code !~ '^[0-9]{8}$' then
      raise exception 'postalCode must have 8 digits' using errcode = '22023';
    end if;
  end if;

  v_has_driver_license := coalesce(
    v_driver_license_hash, v_driver_license_last4, v_driver_license_ciphertext
  ) is not null;
  if v_has_driver_license and (
    v_driver_license_hash is null
    or coalesce(v_driver_license_last4, '') !~ '^[0-9]{4}$'
    or coalesce(v_driver_license_ciphertext, '') not like 'v1.%'
  ) then
    raise exception 'driver license data is incomplete' using errcode = '22023';
  end if;

  if v_person_id is not null and not exists (
    select 1
    from gestor.people
    where id = v_person_id
      and organization_id = target_org_id
      and status <> 'MERGED'
  ) then
    raise exception 'person does not belong to organization';
  end if;

  if v_party_type = 'PERSON' and v_person_id is null then
    select id into v_person_id
    from gestor.people
    where organization_id = target_org_id
      and cpf_hash = v_identifier_hash
      and status <> 'MERGED'
    limit 1;

    if v_person_id is null then
      insert into gestor.people (
        organization_id,
        full_name,
        cpf_hash,
        cpf_last4,
        encrypted_private_data,
        source,
        status,
        created_by
      ) values (
        target_org_id,
        input->>'displayName',
        v_identifier_hash,
        v_identifier_last4,
        input->>'encryptedPrivateData',
        coalesce(input->>'source', 'API'),
        'ACTIVE',
        auth.uid()
      )
      returning id into v_person_id;
    end if;
  end if;

  insert into gestor.counterparties (
    organization_id,
    external_reference,
    party_type,
    person_id,
    display_name,
    legal_name,
    trade_name,
    identifier_type,
    identifier_hash,
    identifier_last4,
    encrypted_private_data,
    billing_contact_ciphertext,
    billing_contact_hash,
    billing_contact_masked,
    billing_email_ciphertext,
    billing_email_masked,
    postal_code,
    street,
    number,
    complement,
    district,
    city,
    state,
    driver_license_hash,
    driver_license_last4,
    driver_license_ciphertext,
    status,
    metadata,
    created_by
  ) values (
    target_org_id,
    nullif(input->>'externalReference', ''),
    v_party_type,
    v_person_id,
    input->>'displayName',
    nullif(input->>'legalName', ''),
    nullif(input->>'tradeName', ''),
    v_identifier_type,
    v_identifier_hash,
    v_identifier_last4,
    input->>'encryptedPrivateData',
    nullif(input->>'billingContactCiphertext', ''),
    nullif(input->>'billingContactHash', ''),
    nullif(input->>'billingContactMasked', ''),
    nullif(input->>'billingEmailCiphertext', ''),
    nullif(input->>'billingEmailMasked', ''),
    v_postal_code,
    v_street,
    v_number,
    v_complement,
    v_district,
    v_city,
    v_state,
    v_driver_license_hash,
    v_driver_license_last4,
    v_driver_license_ciphertext,
    coalesce(input->>'status', 'ACTIVE'),
    coalesce(input->'metadata', '{}'::jsonb),
    auth.uid()
  )
  on conflict (organization_id, identifier_type, identifier_hash)
  do update set
    external_reference = coalesce(
      excluded.external_reference,
      gestor.counterparties.external_reference
    ),
    person_id = coalesce(excluded.person_id, gestor.counterparties.person_id),
    display_name = excluded.display_name,
    legal_name = excluded.legal_name,
    trade_name = excluded.trade_name,
    encrypted_private_data = coalesce(
      excluded.encrypted_private_data,
      gestor.counterparties.encrypted_private_data
    ),
    billing_contact_ciphertext = coalesce(
      excluded.billing_contact_ciphertext,
      gestor.counterparties.billing_contact_ciphertext
    ),
    billing_contact_hash = coalesce(
      excluded.billing_contact_hash,
      gestor.counterparties.billing_contact_hash
    ),
    billing_contact_masked = coalesce(
      excluded.billing_contact_masked,
      gestor.counterparties.billing_contact_masked
    ),
    billing_email_ciphertext = coalesce(
      excluded.billing_email_ciphertext,
      gestor.counterparties.billing_email_ciphertext
    ),
    billing_email_masked = coalesce(
      excluded.billing_email_masked,
      gestor.counterparties.billing_email_masked
    ),
    postal_code = case when v_has_address then excluded.postal_code else gestor.counterparties.postal_code end,
    street = case when v_has_address then excluded.street else gestor.counterparties.street end,
    number = case when v_has_address then excluded.number else gestor.counterparties.number end,
    complement = case when v_has_address then excluded.complement else gestor.counterparties.complement end,
    district = case when v_has_address then excluded.district else gestor.counterparties.district end,
    city = case when v_has_address then excluded.city else gestor.counterparties.city end,
    state = case when v_has_address then excluded.state else gestor.counterparties.state end,
    driver_license_hash = case
      when v_has_driver_license then excluded.driver_license_hash
      else gestor.counterparties.driver_license_hash
    end,
    driver_license_last4 = case
      when v_has_driver_license then excluded.driver_license_last4
      else gestor.counterparties.driver_license_last4
    end,
    driver_license_ciphertext = case
      when v_has_driver_license then excluded.driver_license_ciphertext
      else gestor.counterparties.driver_license_ciphertext
    end,
    status = excluded.status,
    metadata = gestor.counterparties.metadata || excluded.metadata,
    updated_at = timezone('utc', now())
  returning id into v_counterparty_id;

  v_response := jsonb_build_object(
    'counterpartyId', v_counterparty_id,
    'personId', v_person_id
  );
  perform gestor_private.save_idempotent_response(
    target_org_id,
    v_scope,
    v_key,
    input,
    v_response
  );
  return v_response;
end;
$$;

-- Autoriza e audita a leitura dos dados completos (decifrados) de um contrato
-- de veículo pela Edge Function contract-data. A Edge Function chama este
-- comando com o JWT do usuário ANTES de decifrar qualquer dado: sem permissão
-- de contratos (contracts.read/contracts.write) ou assets.read na organização
-- do acordo, nada é lido. Acordo inexistente e sem permissão dão o mesmo erro,
-- para não revelar ids de outras organizações.
-- input: {agreementId, requestId?}
create or replace function gestor.command_record_contract_data_access(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  v_agreement_id uuid;
  v_organization_id uuid;
  v_agreement_type text;
  v_request_id text;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'input must be a json object' using errcode = '22023';
  end if;
  begin
    v_agreement_id := nullif(input->>'agreementId', '')::uuid;
  exception
    when invalid_text_representation then
      raise exception 'agreementId must be a uuid' using errcode = '22023';
  end;
  if v_agreement_id is null then
    raise exception 'agreementId is required' using errcode = '22023';
  end if;
  if auth.uid() is null and coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  select a.organization_id, a.agreement_type
  into v_organization_id, v_agreement_type
  from gestor.asset_agreements a
  where a.id = v_agreement_id;

  if v_organization_id is null or (
    coalesce(auth.role(), '') <> 'service_role'
    and not (
      gestor_private.has_permission(v_organization_id, 'contracts.read')
      or gestor_private.has_permission(v_organization_id, 'contracts.write')
      or gestor_private.has_permission(v_organization_id, 'assets.read')
    )
  ) then
    raise exception 'Contract data permission required' using errcode = '42501';
  end if;

  begin
    v_request_id := current_setting('request.headers', true)::jsonb->>'x-request-id';
  exception when others then
    v_request_id := null;
  end;
  v_request_id := coalesce(left(nullif(input->>'requestId', ''), 120), v_request_id);

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, request_id, source, table_name,
    record_id, operation, metadata
  ) values (
    v_organization_id, auth.uid(), v_request_id, 'CONTRACT_DATA', 'asset_agreements',
    v_agreement_id::text, 'EXPORT',
    jsonb_build_object(
      'purpose', 'CONTRACT_DOCUMENT',
      'agreementType', v_agreement_type,
      'decryptedFields', jsonb_build_array(
        'vehicle.plate', 'vehicle.renavam', 'vehicle.chassis',
        'counterparty.identifier', 'counterparty.driverLicense', 'counterparty.address',
        'organization.taxId'
      )
    )
  );

  return jsonb_build_object(
    'agreementId', v_agreement_id,
    'organizationId', v_organization_id,
    'agreementType', v_agreement_type
  );
end;
$$;

revoke all on function gestor.command_upsert_counterparty(jsonb) from public, anon;
revoke all on function gestor.command_record_contract_data_access(jsonb) from public, anon;
grant execute on function gestor.command_upsert_counterparty(jsonb) to authenticated, service_role;
grant execute on function gestor.command_record_contract_data_access(jsonb) to authenticated, service_role;

commit;

reset search_path;
