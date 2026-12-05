-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609220001_customer_360_registration_contract.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- These fields are independent lifecycles. An account can exist before it has a
-- contract, customer access, or an activated benefit.
alter table gestor.customer_accounts
  add column if not exists customer_origin text not null default 'PREEXISTING',
  add column if not exists registration_status text not null default 'REGISTERED',
  add column if not exists contract_status text not null default 'NOT_CONTRACTED',
  add column if not exists access_status text not null default 'NOT_STARTED',
  add column if not exists benefit_status text not null default 'NOT_ACTIVATED';

alter table gestor.customer_accounts
  add constraint customer_accounts_customer_origin_check
    check (customer_origin in ('PREEXISTING', 'NEW_ACQUISITION')),
  add constraint customer_accounts_registration_status_check
    check (registration_status in ('REGISTERED', 'PENDING_REVIEW', 'BLOCKED', 'ARCHIVED')),
  add constraint customer_accounts_contract_status_check
    check (contract_status in ('NOT_CONTRACTED', 'PENDING_SIGNATURE', 'ACTIVE', 'SUSPENDED', 'TERMINATED')),
  add constraint customer_accounts_access_status_check
    check (access_status in ('NOT_STARTED', 'PENDING', 'ACTIVE', 'BLOCKED', 'REVOKED')),
  add constraint customer_accounts_benefit_status_check
    check (benefit_status in ('NOT_ACTIVATED', 'PENDING_ELIGIBILITY', 'ELIGIBLE', 'ACTIVE', 'SUSPENDED', 'INELIGIBLE'));

-- owner_seller_id is already present. The composite FK closes the cross-tenant
-- assignment gap while retaining the existing single-column FK for compatibility.
alter table gestor.sellers
  add constraint sellers_organization_id_id_key unique (organization_id, id);

alter table gestor.customer_accounts
  add constraint customer_accounts_owner_seller_organization_fkey
  foreign key (organization_id, owner_seller_id)
  references gestor.sellers(organization_id, id);

create or replace view gestor.app_customer_360_directory
with (security_invoker = true)
as
select
  ca.id,
  ca.organization_id,
  ca.account_kind,
  ca.display_name,
  ca.identifier_last4,
  ca.primary_contact_masked,
  ca.status,
  ca.financial_status,
  ca.risk_level,
  ca.owner_seller_id,
  coalesce(stats.contract_count, 0)::integer as contract_count,
  coalesce(stats.subscription_count, 0)::integer as subscription_count,
  coalesce(stats.asset_agreement_count, 0)::integer as asset_agreement_count,
  coalesce(stats.open_invoice_count, 0)::integer as open_invoice_count,
  coalesce(stats.outstanding_cents, 0)::bigint as outstanding_cents,
  coalesce(tasks.open_task_count, 0)::integer as open_task_count,
  last_event.last_event_at,
  ca.customer_origin,
  coalesce(seller_person.preferred_name, seller_person.full_name, seller.referral_code) as responsible_seller,
  ca.registration_status,
  ca.contract_status,
  ca.access_status,
  ca.benefit_status
from gestor.customer_accounts ca
left join gestor.sellers seller
  on seller.id = ca.owner_seller_id
  and seller.organization_id = ca.organization_id
left join gestor.employees seller_employee
  on seller_employee.id = seller.employee_id
  and seller_employee.organization_id = ca.organization_id
left join gestor.people seller_person
  on seller_person.id = seller_employee.person_id
  and seller_person.organization_id = ca.organization_id
left join lateral (
  select
    (select count(*) from gestor.contracts c where c.customer_account_id = ca.id)::integer as contract_count,
    (select count(*) from gestor.subscriptions s where s.customer_account_id = ca.id)::integer as subscription_count,
    (select count(*) from gestor.asset_agreements a where a.customer_account_id = ca.id)::integer as asset_agreement_count,
    (select count(*) from gestor.invoices i where i.customer_account_id = ca.id and i.status in ('OPEN','PARTIALLY_PAID','OVERDUE'))::integer as open_invoice_count,
    (select coalesce(sum(i.balance_cents),0) from gestor.invoices i where i.customer_account_id = ca.id and i.status in ('OPEN','PARTIALLY_PAID','OVERDUE'))::bigint as outstanding_cents
) stats on true
left join lateral (
  select count(*)::integer as open_task_count
  from gestor.customer_tasks t
  where t.customer_account_id = ca.id and t.status in ('OPEN','IN_PROGRESS','OVERDUE')
) tasks on true
left join lateral (
  select max(e.occurred_at) as last_event_at
  from gestor.customer_timeline_events e
  where e.customer_account_id = ca.id
) last_event on true;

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

revoke all on function gestor.create_manual_customer_family(jsonb) from public;
grant execute on function gestor.create_manual_customer_family(jsonb) to authenticated;

commit;

reset search_path;
