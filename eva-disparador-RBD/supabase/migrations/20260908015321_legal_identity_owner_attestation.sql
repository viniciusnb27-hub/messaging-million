-- Local governed owner-attestation command. This records no Receita/RFB receipt,
-- creates no charge, entitlement, provider activation, or external effect.
begin;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('LEGAL_IDENTITY_OWNER_ATTESTATION', 'FINANCE', 'Atestação do owner para identidade legal do tenant', 'HIGH')
on conflict (code) do nothing;

insert into public.eva_command_catalog(
  command_type, domain, record_type, mutation_mode, required_capability,
  risk_class, requires_human_approval, external_effect
) values (
  'finance.tenant-legal-identity.owner-attest', 'FINANCE', 'TENANT_LEGAL_IDENTITY', 'CUSTOM',
  'finance.management.manage', 'HIGH', true, false
) on conflict (command_type) do nothing;

create or replace function private.eva_cnpj_checksum_valid(p_cnpj text)
returns boolean
language plpgsql
immutable
set search_path = pg_catalog
as $$
declare
  v_sum integer := 0;
  v_index integer;
  v_digit integer;
  v_expected integer;
  v_weights_one integer[] := array[5,4,3,2,9,8,7,6,5,4,3,2];
  v_weights_two integer[] := array[6,5,4,3,2,9,8,7,6,5,4,3,2];
begin
  if p_cnpj is null or p_cnpj !~ '^[0-9]{14}$'
     or p_cnpj = repeat(substr(p_cnpj, 1, 1), 14) then
    return false;
  end if;
  for v_index in 1..12 loop
    v_sum := v_sum + substring(p_cnpj from v_index for 1)::integer * v_weights_one[v_index];
  end loop;
  v_expected := case when v_sum % 11 < 2 then 0 else 11 - (v_sum % 11) end;
  if substring(p_cnpj from 13 for 1)::integer <> v_expected then return false; end if;
  v_sum := 0;
  for v_index in 1..13 loop
    v_sum := v_sum + substring(p_cnpj from v_index for 1)::integer * v_weights_two[v_index];
  end loop;
  v_expected := case when v_sum % 11 < 2 then 0 else 11 - (v_sum % 11) end;
  return substring(p_cnpj from 14 for 1)::integer = v_expected;
end;
$$;

create or replace function private.eva_legal_identity_owner_attestation_guard()
returns trigger
language plpgsql
set search_path = pg_catalog
as $$
begin
  if tg_table_name = 'eva_commands'
     and to_jsonb(old)->>'command_type' = 'finance.tenant-legal-identity.owner-attest' then
    raise exception 'legal_identity_attestation_evidence_immutable' using errcode = '42501';
  end if;
  if tg_table_name = 'eva_event_ledger'
     and to_jsonb(old)->>'event_type' = 'FINANCE_TENANT_LEGAL_IDENTITY_OWNER_ATTESTED' then
    raise exception 'legal_identity_attestation_evidence_immutable' using errcode = '42501';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;

drop trigger if exists eva_legal_identity_attestation_command_guard on public.eva_commands;
create trigger eva_legal_identity_attestation_command_guard
before update or delete on public.eva_commands
for each row execute function private.eva_legal_identity_owner_attestation_guard();

drop trigger if exists eva_legal_identity_attestation_event_guard on public.eva_event_ledger;
create trigger eva_legal_identity_attestation_event_guard
before update or delete on public.eva_event_ledger
for each row execute function private.eva_legal_identity_owner_attestation_guard();

create or replace function public.eva_finance_owner_attestation_context(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_owner uuid;
  v_identity public.eva_finance_tenant_legal_identities;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'legal_identity_service_role_required' using errcode = '42501';
  end if;
  if not exists (select 1 from public.crm_empresas where id = p_empresa_id and active) then
    raise exception 'legal_identity_company_inactive' using errcode = '42501';
  end if;
  select owner.user_id into v_owner
    from private.eva_c_level_owner owner
    join public.profiles profile on profile.id = owner.user_id and profile.active
   where owner.singleton and owner.active
   limit 1;
  if v_owner is null
     or not private.eva_is_active_single_owner(v_owner)
     or not private.eva_command_actor_is_clevel(v_owner)
     or not (
       'finance.management.manage' = any(private.eva_effective_capabilities(p_empresa_id, v_owner))
       or '*' = any(private.eva_effective_capabilities(p_empresa_id, v_owner))
     ) then
    raise exception 'legal_identity_owner_finance_authority_required' using errcode = '42501';
  end if;
  select * into v_identity
    from public.eva_finance_tenant_legal_identities
   where empresa_id = p_empresa_id;
  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'actorUserId', v_owner,
    'currentIdentityHash', case when v_identity.empresa_id is null then null
      else encode(extensions.digest(to_jsonb(v_identity)::text, 'sha256'), 'hex') end
  );
end;
$$;

revoke all on function public.eva_finance_owner_attestation_context(uuid)
  from public, anon, authenticated;
grant execute on function public.eva_finance_owner_attestation_context(uuid) to service_role;

create or replace function public.eva_finance_attest_tenant_legal_identity(
  p_empresa_id uuid,
  p_actor_user_id uuid,
  p_cnpj text,
  p_legal_name text,
  p_expected_current_hash text,
  p_idempotency_key text,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid;
  v_identity public.eva_finance_tenant_legal_identities;
  v_command public.eva_commands;
  v_payload jsonb;
  v_before_hash text;
  v_after_hash text;
  v_result jsonb;
  v_command_id uuid := gen_random_uuid();
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'legal_identity_service_role_required' using errcode = '42501';
  end if;

  v_actor := private.eva_resolve_profile_user_id(p_actor_user_id);
  if v_actor is null
     or not private.eva_is_active_single_owner(v_actor)
     or not private.eva_command_actor_is_clevel(v_actor)
     or not (
       'finance.management.manage' = any(private.eva_effective_capabilities(p_empresa_id, v_actor))
       or '*' = any(private.eva_effective_capabilities(p_empresa_id, v_actor))
     ) then
    raise exception 'legal_identity_owner_finance_authority_required' using errcode = '42501';
  end if;
  if not exists (select 1 from public.crm_empresas where id = p_empresa_id and active) then
    raise exception 'legal_identity_company_inactive' using errcode = '42501';
  end if;
  if p_empresa_id is null
     or not private.eva_cnpj_checksum_valid(p_cnpj)
     or nullif(btrim(p_legal_name), '') is null
     or char_length(btrim(p_legal_name)) > 255
     or char_length(btrim(coalesce(p_idempotency_key, ''))) not between 16 and 200
     or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 1000
     or (p_expected_current_hash is not null and p_expected_current_hash !~ '^[0-9a-f]{64}$') then
    raise exception 'legal_identity_invalid_request' using errcode = '22023';
  end if;

  v_payload := jsonb_build_object(
    'actorUserId', v_actor,
    'empresaId', p_empresa_id,
    'cnpj', p_cnpj,
    'legalName', btrim(p_legal_name),
    'source', 'OWNER_ATTESTATION',
    'expectedCurrentHash', p_expected_current_hash,
    'reason', btrim(p_reason),
    'externalReceipt', false,
    'externalEffects', false
  );
  perform pg_advisory_xact_lock(hashtextextended('finance.tenant-legal-identity:' || p_empresa_id::text, 0));
  select * into v_command
    from public.eva_commands
   where empresa_id = p_empresa_id
     and command_type = 'finance.tenant-legal-identity.owner-attest'
     and idempotency_key = btrim(p_idempotency_key)
   for update;
  if found then
    if v_command.payload is distinct from v_payload or v_command.status <> 'EXECUTED' then
      raise exception 'legal_identity_idempotency_conflict' using errcode = '23505';
    end if;
    return v_command.result || jsonb_build_object('replayed', true);
  end if;

  select * into v_identity
    from public.eva_finance_tenant_legal_identities
   where empresa_id = p_empresa_id
   for update;
  if found then
    v_before_hash := encode(extensions.digest(to_jsonb(v_identity)::text, 'sha256'), 'hex');
    if p_expected_current_hash is distinct from v_before_hash then
      raise exception 'legal_identity_version_conflict' using errcode = '23505';
    end if;
  elsif p_expected_current_hash is not null then
    raise exception 'legal_identity_version_conflict' using errcode = '23505';
  end if;

  insert into public.eva_finance_tenant_legal_identities(
    empresa_id, cnpj, legal_name, source, verified_at, verified_by
  ) values (
    p_empresa_id, p_cnpj, btrim(p_legal_name), 'OWNER_ATTESTATION', now(), v_actor
  ) on conflict (empresa_id) do update set
    cnpj = excluded.cnpj,
    legal_name = excluded.legal_name,
    source = excluded.source,
    verified_at = excluded.verified_at,
    verified_by = excluded.verified_by,
    updated_at = now()
  returning * into v_identity;

  v_after_hash := encode(extensions.digest(to_jsonb(v_identity)::text, 'sha256'), 'hex');
  v_result := jsonb_build_object(
    'commandId', v_command_id,
    'empresaId', p_empresa_id,
    'identityHashBefore', v_before_hash,
    'identityHashAfter', v_after_hash,
    'source', 'OWNER_ATTESTATION',
    'externalReceipt', false,
    'externalEffects', false,
    'chargeCreated', false,
    'benefitCreated', false,
    'replayed', false
  );
  insert into public.eva_commands(
    id, empresa_id, command_type, aggregate_type, aggregate_id, idempotency_key,
    payload, status, required_capability, risk_class, external_effect, dry_run,
    reason_code, result, actor_user_id, approved_by, approved_at
  ) values (
    v_command_id, p_empresa_id, 'finance.tenant-legal-identity.owner-attest',
    'finance.tenant_legal_identity', p_empresa_id, btrim(p_idempotency_key),
    v_payload, 'EXECUTED', 'finance.management.manage', 'HIGH', false, false,
    'LEGAL_IDENTITY_OWNER_ATTESTATION', v_result, v_actor, v_actor, now()
  ) returning * into v_command;
  insert into public.eva_event_ledger(
    empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload,
    causation_id, actor_user_id
  ) values (
    p_empresa_id, 'finance.tenant_legal_identity', p_empresa_id,
    'FINANCE_TENANT_LEGAL_IDENTITY_OWNER_ATTESTED', 'LEGAL_IDENTITY_OWNER_ATTESTATION',
    v_result, v_command.id, v_actor
  );
  return v_result;
end;
$$;

revoke all on function public.eva_finance_attest_tenant_legal_identity(uuid,uuid,text,text,text,text,text)
  from public, anon, authenticated;
grant execute on function public.eva_finance_attest_tenant_legal_identity(uuid,uuid,text,text,text,text,text)
  to service_role;

commit;
