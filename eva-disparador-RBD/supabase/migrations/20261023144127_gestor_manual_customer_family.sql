-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609210001_manual_customer_family.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create or replace function gestor.create_manual_customer_family(input_payload jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = gestor, gestor_private, pg_catalog, extensions
as $$
declare
  v_org uuid := nullif(input_payload->>'organizationId', '')::uuid;
  v_seller uuid := nullif(input_payload->>'sellerId', '')::uuid;
  v_titular jsonb := coalesce(input_payload->'titular', '{}'::jsonb);
  v_dependents jsonb := coalesce(input_payload->'dependents', '[]'::jsonb);
  v_address jsonb := input_payload->'address';
  v_person_id uuid;
  v_household_id uuid;
  v_account_id uuid;
  v_address_id uuid;
  v_cpf text;
  v_digits text;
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

  v_titular_name := nullif(btrim(v_titular->>'fullName'), '');
  if v_titular_name is null or char_length(v_titular_name) < 2 or char_length(v_titular_name) > 160 then
    raise exception using errcode = '22023', message = 'Nome do titular inválido.';
  end if;

  -- CPF is normalized and checked again inside the database, independently of the client.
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

  if v_seller is not null and not exists (
    select 1 from gestor.sellers s
    where s.id = v_seller and s.organization_id = v_org and s.status = 'ACTIVE'
  ) then
    raise exception using errcode = '22023', message = 'Vendedor inválido para esta organização.';
  end if;

  insert into gestor.people (
    organization_id, full_name, preferred_name, birth_date, cpf_hash, cpf_last4,
    encrypted_private_data, source, created_by
  ) values (
    v_org, v_titular_name, nullif(btrim(v_titular->>'preferredName'), ''),
    nullif(v_titular->>'birthDate', '')::date,
    encode(extensions.digest(v_cpf, 'sha256'), 'hex'), right(v_cpf, 4),
    nullif(v_titular->>'privateDataCiphertext', ''), 'MANUAL', auth.uid()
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
    end if;
    insert into gestor.people (
      organization_id, full_name, preferred_name, birth_date, cpf_hash, cpf_last4,
      encrypted_private_data, source, created_by
    ) values (
      v_org, v_name, nullif(btrim(v_dep->>'preferredName'), ''), nullif(v_dep->>'birthDate', '')::date,
      case when v_cpf is null then null else encode(extensions.digest(v_cpf, 'sha256'), 'hex') end,
      case when v_cpf is null then null else right(v_cpf, 4) end,
      nullif(v_dep->>'privateDataCiphertext', ''), 'MANUAL', auth.uid()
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
    organization_id, account_kind, household_id, display_name, owner_seller_id
  ) values (v_org, 'HOUSEHOLD', v_household_id,
    coalesce(nullif(btrim(input_payload->>'displayName'), ''), 'Família de ' || v_titular_name), v_seller)
  returning id into v_account_id;

  insert into gestor.customer_account_members (
    organization_id, customer_account_id, person_id, role, relationship, is_primary
  ) values (v_org, v_account_id, (select primary_person_id from gestor.households where id = v_household_id), 'TITULAR', 'TITULAR', true);
  insert into gestor.customer_account_members (organization_id, customer_account_id, person_id, role, relationship)
  select v_org, v_account_id, hm.person_id, 'MEMBER', hm.relationship
  from gestor.household_members hm
  where hm.household_id = v_household_id and hm.person_id <> (select primary_person_id from gestor.households where id = v_household_id);

  return jsonb_build_object('customerAccountId', v_account_id, 'householdId', v_household_id, 'primaryPersonId', (select primary_person_id from gestor.households where id = v_household_id));
exception
  when unique_violation then
    raise exception using errcode = '23505', message = 'Já existe um cliente com este CPF nesta organização.';
end;
$$;

revoke all on function gestor.create_manual_customer_family(jsonb) from public;
grant execute on function gestor.create_manual_customer_family(jsonb) to authenticated;

commit;

reset search_path;
