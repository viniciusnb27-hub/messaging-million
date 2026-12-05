-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610190020_luto_cpf_pepper.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

-- L17: CPF da família com resumo com segredo (pepper) e cópia cifrada.
--
-- Problema confirmado na base 25a017e0: create_manual_customer_family gravava
-- people.cpf_hash = sha256(cpf), sem o pepper, e não gravava cópia cifrada.
-- A segunda via (public-payment-portal) procura sha256("<pepper>:identifier:<cpf>")
-- em payment_portal_subjects (montada por gestor_private.rebuild_payment_portal_subjects
-- a partir de people.cpf_hash), então a família cadastrada à mão nunca era
-- encontrada. Sem a cópia cifrada também não dava para criar o cliente no
-- Asaas nem ativar a vida na LSX/MobiMedical.
--
-- O pepper e a chave ficam só nas variáveis das Edge Functions
-- (PUBLIC_PAYMENT_SECURITY_PEPPER e DATA_ENCRYPTION_KEY), como na importação
-- do Celomar. Por isso o banco não calcula o resumo: recebe pronto da função
-- manual-customer (_shared/person-cpf.ts) e recusa o resumo sem segredo.
--
-- 1. create_manual_customer_family (parte da versão 202609220001 com as
--    permissões da 202610170005): exige cpfHash e cpfCiphertext do titular e
--    de todo dependente com CPF; grava os dois em people.
-- 2. reveal_person_cpf_ciphertext: só service_role. Devolve a cópia cifrada
--    para o servidor decifrar (Asaas e LSX) e grava a leitura em audit_logs.
-- 3. people_cpf_rehash_candidates e people_cpf_rehash_apply: só service_role,
--    usadas pelo scripts/luto-recalcular-resumo-cpf.mjs para corrigir os
--    registros antigos, com auditoria. Nada é apagado: a linha antiga da
--    segunda via fica INACTIVE.
begin;

-- ---------------------------------------------------------------------------
-- 1. Cadastro manual
-- ---------------------------------------------------------------------------
create or replace function gestor.create_manual_customer_family(input_payload jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = gestor, gestor_private, pg_catalog, extensions
as $$
declare
  v_org uuid := nullif(input_payload->>'organizationId', '')::uuid;
  v_seller uuid := nullif(input_payload->>'sellerId', '')::uuid;
  v_customer_origin text := nullif(input_payload->>'customerOrigin', '');
  v_titular jsonb := coalesce(input_payload->'titular', '{}'::jsonb);
  v_dependents jsonb := coalesce(input_payload->'dependents', '[]'::jsonb);
  v_address jsonb := input_payload->'address';
  v_person_id uuid;
  v_household_id uuid;
  v_account_id uuid;
  v_address_id uuid;
  v_cpf text;
  v_cpf_hash text;
  v_cpf_ciphertext text;
  v_sum integer;
  v_check integer;
  v_i integer;
  v_contact jsonb;
  v_dep jsonb;
  v_dep_id uuid;
  v_name text;
  v_titular_name text;
begin
  if v_org is null or not gestor_private.has_permission(v_org, 'customers.write') then
    raise exception using errcode = '42501', message = 'Sem permissão para cadastrar clientes nesta organização.';
  end if;

  if v_customer_origin not in ('PREEXISTING', 'NEW_ACQUISITION') then
    raise exception using errcode = '22023', message = 'Origem do cliente inválida.';
  end if;

  if v_seller is null or not exists (
    select 1 from gestor.sellers s
    where s.id = v_seller and s.organization_id = v_org and s.status = 'ACTIVE'
  ) then
    raise exception using errcode = '22023', message = 'Vendedor inválido para esta organização.';
  end if;

  v_titular_name := nullif(btrim(v_titular->>'fullName'), '');
  if v_titular_name is null or char_length(v_titular_name) < 2 or char_length(v_titular_name) > 160 then
    raise exception using errcode = '22023', message = 'Nome do titular inválido.';
  end if;

  v_cpf := regexp_replace(coalesce(v_titular->>'cpf', ''), '\D', '', 'g');
  if char_length(v_cpf) <> 11 or v_cpf ~ '^(.)\1{10}$' then
    raise exception using errcode = '22023', message = 'CPF do titular inválido.';
  end if;
  v_sum := 0;
  for v_i in 1..9 loop v_sum := v_sum + substr(v_cpf, v_i, 1)::integer * (11 - v_i); end loop;
  v_check := case when (v_sum % 11) < 2 then 0 else 11 - (v_sum % 11) end;
  if v_check <> substr(v_cpf, 10, 1)::integer then
    raise exception using errcode = '22023', message = 'CPF do titular inválido.';
  end if;
  v_sum := 0;
  for v_i in 1..10 loop v_sum := v_sum + substr(v_cpf, v_i, 1)::integer * (12 - v_i); end loop;
  v_check := case when (v_sum % 11) < 2 then 0 else 11 - (v_sum % 11) end;
  if v_check <> substr(v_cpf, 11, 1)::integer then
    raise exception using errcode = '22023', message = 'CPF do titular inválido.';
  end if;

  -- Resumo com segredo e cópia cifrada vêm da manual-customer. Resumo sem
  -- segredo (sha256 do CPF puro) é recusado: a segunda via não o acharia.
  v_cpf_hash := lower(nullif(btrim(v_titular->>'cpfHash'), ''));
  v_cpf_ciphertext := nullif(btrim(v_titular->>'cpfCiphertext'), '');
  if v_cpf_hash is null or v_cpf_hash !~ '^[0-9a-f]{64}$'
    or v_cpf_hash = encode(extensions.digest(v_cpf, 'sha256'), 'hex')
    or v_cpf_ciphertext is null or v_cpf_ciphertext !~ '^v1\.[^.]+\.[^.]+$' then
    raise exception using errcode = '22023',
      message = 'CPF do titular sem resumo protegido ou sem cópia cifrada. Cadastre pela função manual-customer.';
  end if;

  insert into gestor.people (
    organization_id, full_name, preferred_name, birth_date, cpf_hash, cpf_last4,
    encrypted_private_data, source, created_by
  ) values (
    v_org, v_titular_name, nullif(btrim(v_titular->>'preferredName'), ''),
    nullif(v_titular->>'birthDate', '')::date,
    v_cpf_hash, right(v_cpf, 4),
    v_cpf_ciphertext, 'MANUAL', auth.uid()
  ) returning id into v_person_id;

  for v_contact in select value from jsonb_array_elements(coalesce(v_titular->'contacts', '[]'::jsonb)) loop
    if v_contact->>'kind' not in ('EMAIL', 'PHONE', 'WHATSAPP')
      or nullif(v_contact->>'valueCiphertext', '') is null
      or nullif(v_contact->>'valueMasked', '') is null then
      raise exception using errcode = '22023', message = 'Contato do titular inválido.';
    end if;
    insert into gestor.person_contacts (
      organization_id, person_id, kind, value_ciphertext, value_hash, value_masked, is_primary
    ) values (
      v_org, v_person_id, v_contact->>'kind', v_contact->>'valueCiphertext',
      nullif(v_contact->>'valueHash', ''), v_contact->>'valueMasked', coalesce((v_contact->>'isPrimary')::boolean, false)
    );
  end loop;

  insert into gestor.households (organization_id, display_name, primary_person_id)
  values (v_org, coalesce(nullif(btrim(input_payload->>'displayName'), ''), 'Família de ' || v_titular_name), v_person_id)
  returning id into v_household_id;

  insert into gestor.household_members (household_id, person_id, relationship, is_primary)
  values (v_household_id, v_person_id, 'TITULAR', true);

  for v_dep in select value from jsonb_array_elements(v_dependents) loop
    v_name := nullif(btrim(v_dep->>'fullName'), '');
    if v_name is null or char_length(v_name) < 2 or char_length(v_name) > 160 then
      raise exception using errcode = '22023', message = 'Nome de dependente inválido.';
    end if;
    v_cpf := nullif(regexp_replace(coalesce(v_dep->>'cpf', ''), '\D', '', 'g'), '');
    v_cpf_hash := null;
    v_cpf_ciphertext := null;
    if v_cpf is not null and (char_length(v_cpf) <> 11 or v_cpf ~ '^(.)\1{10}$') then
      raise exception using errcode = '22023', message = 'CPF de dependente inválido.';
    end if;
    if v_cpf is not null then
      v_sum := 0;
      for v_i in 1..9 loop v_sum := v_sum + substr(v_cpf, v_i, 1)::integer * (11 - v_i); end loop;
      v_check := case when (v_sum % 11) < 2 then 0 else 11 - (v_sum % 11) end;
      if v_check <> substr(v_cpf, 10, 1)::integer then raise exception using errcode = '22023', message = 'CPF de dependente inválido.'; end if;
      v_sum := 0;
      for v_i in 1..10 loop v_sum := v_sum + substr(v_cpf, v_i, 1)::integer * (12 - v_i); end loop;
      v_check := case when (v_sum % 11) < 2 then 0 else 11 - (v_sum % 11) end;
      if v_check <> substr(v_cpf, 11, 1)::integer then raise exception using errcode = '22023', message = 'CPF de dependente inválido.'; end if;
      v_cpf_hash := lower(nullif(btrim(v_dep->>'cpfHash'), ''));
      v_cpf_ciphertext := nullif(btrim(v_dep->>'cpfCiphertext'), '');
      if v_cpf_hash is null or v_cpf_hash !~ '^[0-9a-f]{64}$'
        or v_cpf_hash = encode(extensions.digest(v_cpf, 'sha256'), 'hex')
        or v_cpf_ciphertext is null or v_cpf_ciphertext !~ '^v1\.[^.]+\.[^.]+$' then
        raise exception using errcode = '22023',
          message = 'CPF de dependente sem resumo protegido ou sem cópia cifrada. Cadastre pela função manual-customer.';
      end if;
    end if;
    insert into gestor.people (
      organization_id, full_name, preferred_name, birth_date, cpf_hash, cpf_last4,
      encrypted_private_data, source, created_by
    ) values (
      v_org, v_name, nullif(btrim(v_dep->>'preferredName'), ''), nullif(v_dep->>'birthDate', '')::date,
      v_cpf_hash,
      case when v_cpf is null then null else right(v_cpf, 4) end,
      v_cpf_ciphertext, 'MANUAL', auth.uid()
    ) returning id into v_dep_id;
    insert into gestor.household_members (household_id, person_id, relationship)
    values (v_household_id, v_dep_id, coalesce(nullif(btrim(v_dep->>'relationship'), ''), 'DEPENDENTE'));
  end loop;

  if v_address is not null then
    if nullif(btrim(v_address->>'street'), '') is null or nullif(btrim(v_address->>'city'), '') is null
      or char_length(coalesce(v_address->>'state', '')) <> 2 then
      raise exception using errcode = '22023', message = 'Endereço inválido.';
    end if;
    insert into gestor.addresses (
      organization_id, person_id, street, number, complement, neighborhood, city, state, postal_code, proximity
    ) values (
      v_org, v_person_id, btrim(v_address->>'street'), nullif(btrim(v_address->>'number'), ''),
      nullif(btrim(v_address->>'complement'), ''), nullif(btrim(v_address->>'neighborhood'), ''),
      btrim(v_address->>'city'), upper(v_address->>'state'), nullif(regexp_replace(coalesce(v_address->>'postalCode', ''), '\D', '', 'g'), ''),
      nullif(btrim(v_address->>'proximity'), '')
    ) returning id into v_address_id;
    update gestor.households set primary_address_id = v_address_id where id = v_household_id;
  end if;

  insert into gestor.customer_accounts (
    organization_id, account_kind, household_id, display_name, owner_seller_id,
    customer_origin, registration_status, contract_status, access_status, benefit_status
  ) values (
    v_org, 'HOUSEHOLD', v_household_id,
    coalesce(nullif(btrim(input_payload->>'displayName'), ''), 'Família de ' || v_titular_name), v_seller,
    v_customer_origin, 'REGISTERED', 'NOT_CONTRACTED', 'NOT_STARTED', 'NOT_ACTIVATED'
  ) returning id into v_account_id;

  insert into gestor.customer_account_members (
    organization_id, customer_account_id, person_id, role, relationship, is_primary
  ) values (v_org, v_account_id, v_person_id, 'TITULAR', 'TITULAR', true);
  insert into gestor.customer_account_members (organization_id, customer_account_id, person_id, role, relationship)
  select v_org, v_account_id, hm.person_id, 'MEMBER', hm.relationship
  from gestor.household_members hm
  where hm.household_id = v_household_id and hm.person_id <> v_person_id;

  insert into gestor.customer_timeline_events (
    organization_id, customer_account_id, event_type, title, description, source, actor_profile_id, metadata
  ) values (
    v_org, v_account_id, 'CUSTOMER_REGISTERED', 'Cadastro manual criado',
    'Origem e responsável comercial registrados no Customer 360.', 'MANUAL_CUSTOMER', auth.uid(),
    jsonb_build_object('customerOrigin', v_customer_origin, 'sellerId', v_seller)
  );

  return jsonb_build_object(
    'customerAccountId', v_account_id,
    'householdId', v_household_id,
    'primaryPersonId', v_person_id,
    'customerOrigin', v_customer_origin,
    'ownerSellerId', v_seller,
    'registrationStatus', 'REGISTERED',
    'contractStatus', 'NOT_CONTRACTED',
    'accessStatus', 'NOT_STARTED',
    'benefitStatus', 'NOT_ACTIVATED'
  );
exception
  when unique_violation then
    raise exception using errcode = '23505', message = 'Já existe um cliente com este CPF nesta organização.';
end;
$$;

revoke all on function gestor.create_manual_customer_family(jsonb) from public, anon;
grant execute on function gestor.create_manual_customer_family(jsonb) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Leitura da cópia cifrada pelo servidor (Asaas e LSX), com auditoria
-- ---------------------------------------------------------------------------
create or replace function gestor.reveal_person_cpf_ciphertext(
  target_organization_id uuid,
  target_person_id uuid,
  purpose text,
  request_id text default null
)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_ciphertext text;
begin
  if purpose is null or purpose not in ('ASAAS_CUSTOMER', 'LSX_LIFE_ACTIVATION') then
    raise exception using errcode = '22023', message = 'Finalidade inválida para ler o CPF.';
  end if;

  select p.encrypted_private_data into v_ciphertext
  from gestor.people p
  where p.id = target_person_id
    and p.organization_id = target_organization_id;

  if v_ciphertext is null then
    raise exception using errcode = 'P0002', message = 'CPF cifrado não encontrado para esta pessoa.';
  end if;

  insert into gestor.audit_logs (
    organization_id, request_id, source, table_name, record_id, operation, metadata
  ) values (
    target_organization_id, request_id, 'reveal_person_cpf_ciphertext', 'people',
    target_person_id::text, 'EXPORT',
    jsonb_build_object('field', 'cpf', 'purpose', purpose)
  );

  return v_ciphertext;
end;
$$;

revoke all on function gestor.reveal_person_cpf_ciphertext(uuid, uuid, text, text) from public, anon, authenticated;
grant execute on function gestor.reveal_person_cpf_ciphertext(uuid, uuid, text, text) to service_role;

-- ---------------------------------------------------------------------------
-- 3. Recálculo dos registros antigos (scripts/luto-recalcular-resumo-cpf.mjs)
-- ---------------------------------------------------------------------------
create or replace function gestor.people_cpf_rehash_candidates(
  target_organization_id uuid,
  request_id text default null
)
returns table (person_id uuid, cpf_hash text, cpf_last4 text, cpf_ciphertext text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if target_organization_id is null then
    raise exception using errcode = '22023', message = 'Organização obrigatória.';
  end if;

  select count(*)::integer into v_count
  from gestor.people p
  where p.organization_id = target_organization_id
    and p.cpf_hash is not null
    and p.status <> 'MERGED';

  insert into gestor.audit_logs (
    organization_id, request_id, source, table_name, operation, metadata
  ) values (
    target_organization_id, request_id, 'people_cpf_rehash_candidates', 'people', 'EXPORT',
    jsonb_build_object('field', 'cpf', 'purpose', 'CPF_REHASH', 'rows', v_count)
  );

  return query
  select p.id, p.cpf_hash, p.cpf_last4, p.encrypted_private_data
  from gestor.people p
  where p.organization_id = target_organization_id
    and p.cpf_hash is not null
    and p.status <> 'MERGED'
  order by p.created_at, p.id;
end;
$$;

create or replace function gestor.people_cpf_rehash_apply(
  target_organization_id uuid,
  target_person_id uuid,
  expected_cpf_hash text,
  new_cpf_hash text,
  new_cpf_ciphertext text default null,
  request_id text default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_hash text := lower(nullif(btrim(new_cpf_hash), ''));
  v_ciphertext text := nullif(btrim(new_cpf_ciphertext), '');
  v_current_ciphertext text;
  v_hash_changed boolean;
  v_ciphertext_added boolean;
  v_subjects integer := 0;
begin
  if target_organization_id is null or target_person_id is null or expected_cpf_hash is null then
    raise exception using errcode = '22023', message = 'Organização, pessoa e resumo atual são obrigatórios.';
  end if;
  if v_hash is null or v_hash !~ '^[0-9a-f]{64}$' then
    raise exception using errcode = '22023', message = 'Novo resumo do CPF inválido.';
  end if;
  if v_ciphertext is not null and v_ciphertext !~ '^v1\.[^.]+\.[^.]+$' then
    raise exception using errcode = '22023', message = 'Cópia cifrada do CPF inválida.';
  end if;

  select p.encrypted_private_data into v_current_ciphertext
  from gestor.people p
  where p.id = target_person_id
    and p.organization_id = target_organization_id
    and p.cpf_hash = expected_cpf_hash
  for update;
  if not found then
    -- Mudou desde a leitura (ou não é desta empresa): o script relê e tenta de novo.
    return jsonb_build_object('status', 'STALE');
  end if;

  v_hash_changed := v_hash <> expected_cpf_hash;
  v_ciphertext_added := v_current_ciphertext is null and v_ciphertext is not null;
  if not v_hash_changed and not v_ciphertext_added then
    return jsonb_build_object('status', 'UNCHANGED');
  end if;

  begin
    update gestor.people
    set cpf_hash = v_hash,
        encrypted_private_data = coalesce(encrypted_private_data, v_ciphertext),
        updated_at = timezone('utc', now())
    where id = target_person_id;
  exception when unique_violation then
    -- Já existe outra pessoa com este CPF na empresa: fica para revisão manual.
    return jsonb_build_object('status', 'CONFLICT');
  end;

  -- A linha da segunda via com o resumo antigo não é apagada: fica INACTIVE.
  -- O script chama rebuild_payment_portal_subjects para criar a nova.
  if v_hash_changed then
    update gestor.payment_portal_subjects s
    set status = 'INACTIVE', updated_at = timezone('utc', now())
    where s.organization_id = target_organization_id
      and s.identifier_type = 'CPF'
      and s.identifier_hash = expected_cpf_hash
      and s.counterparty_id is null
      and s.status <> 'INACTIVE';
    get diagnostics v_subjects = row_count;
  end if;

  insert into gestor.audit_logs (
    organization_id, request_id, source, table_name, record_id, operation, metadata
  ) values (
    target_organization_id, request_id, 'people_cpf_rehash_apply', 'people',
    target_person_id::text, 'UPDATE',
    jsonb_build_object(
      'field', 'cpf', 'purpose', 'CPF_REHASH',
      'hashChanged', v_hash_changed, 'ciphertextAdded', v_ciphertext_added,
      'portalSubjectsInactivated', v_subjects
    )
  );

  return jsonb_build_object(
    'status', 'UPDATED',
    'hashChanged', v_hash_changed,
    'ciphertextAdded', v_ciphertext_added,
    'portalSubjectsInactivated', v_subjects
  );
end;
$$;

revoke all on function gestor.people_cpf_rehash_candidates(uuid, text) from public, anon, authenticated;
revoke all on function gestor.people_cpf_rehash_apply(uuid, uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function gestor.people_cpf_rehash_candidates(uuid, text) to service_role;
grant execute on function gestor.people_cpf_rehash_apply(uuid, uuid, text, text, text, text) to service_role;

commit;

reset search_path;
