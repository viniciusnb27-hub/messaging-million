-- GestorFlow -> EVA no mesmo banco: vidas da telemedicina (pós-pago) das empresas do GestorFlow.
-- Portado do PR 575 (cruzeiro/eva-ponte, 20261020120100_super_gestor_lives.sql) com timestamp novo, depois das migrations do main.
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
-- No banco único o GestorFlow chama estas RPCs direto como service_role (gestor-integration-worker),
-- sem as Edge Functions HMAC super-gestor-*; as tabelas de nonce ficam só como proteção de
-- repetição para uma futura chamada externa e não são usadas pela chamada interna.
--
-- Super Gestor telemedicine lives through EVA (server to server).
--
-- A partner company that resells MobiMedical telemedicine (for example the
-- Luto Cruzeiro do Sul plan) is billed by EVA as a post-paid company contract
-- (20261019140100) and its lives use the post-paid roster of 20261019170000.
-- Until now only the contract buyer could list lives, one CPF at a time, in the
-- patient portal. This migration lets the HMAC-signed
-- super-gestor-telemedicine-lives Edge Function activate and inactivate lives
-- for the partner, alone or in a batch, on the same roster:
--
-- * The audited C-Level owner links a partner (tenant_slug + organization_id)
--   to exactly one accepted post-paid contract. Nothing works without it.
-- * A life with CPF is listed on the existing roster (hash + last two digits,
--   same rules, same capacity) and links itself on portal sign-in through the
--   existing claim. Inactivation removes it exactly like the portal removal:
--   the PA entitlement expires and the finance state turns CANCELADO, which
--   the existing reconciliation carries to LSX.
-- * A dependent without CPF (a child) is registered here, counts toward the
--   contract's lives and gets no clinical access of its own: the roster and the
--   portal sign-in need a CPF. Sending the CPF later for the same life turns it
--   into a roster life.
-- * The partner's own life id is the key. Nothing personal is stored besides
--   the roster's CPF hash and hint; no provider is called, no message is sent,
--   no charge is created and nothing is deleted.
begin;

create table if not exists private.sg_lives_links (
  id uuid primary key default gen_random_uuid(),
  tenant_slug text not null check (tenant_slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  organization_id uuid not null,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  enabled boolean not null default false,
  -- The owner who last approved the link answers for the roster rows the
  -- partner creates or removes (the roster requires a responsible user).
  approved_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_slug, organization_id)
);

create table if not exists private.sg_lives_link_events (
  id uuid primary key default gen_random_uuid(),
  link_id uuid not null references private.sg_lives_links(id) on delete restrict,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  action text not null check (action in ('CREATED', 'UPDATED', 'ENABLED', 'DISABLED')),
  reason text not null check (char_length(btrim(reason)) between 8 and 500),
  previous_contract_id uuid,
  next_contract_id uuid not null,
  enabled boolean not null,
  created_at timestamptz not null default now()
);

-- Own nonce space: the signed path already binds a signature to one endpoint.
create table if not exists private.sg_lives_nonces (
  nonce uuid primary key,
  received_at timestamptz not null default now(),
  signed_at timestamptz not null,
  expires_at timestamptz not null default (now() + interval '24 hours')
);
create index if not exists sg_lives_nonces_expiry_idx on private.sg_lives_nonces (expires_at);

-- One row per partner life (its own id). postpaid_life_id points to the
-- current roster row while the life is active with CPF.
create table if not exists private.sg_lives (
  id uuid primary key default gen_random_uuid(),
  link_id uuid not null references private.sg_lives_links(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  external_life_id text not null check (external_life_id ~ '^[A-Za-z0-9:._-]{1,100}$'),
  role text not null check (role in ('HOLDER', 'DEPENDENT')),
  holder_external_life_id text check (
    holder_external_life_id is null or holder_external_life_id ~ '^[A-Za-z0-9:._-]{1,100}$'),
  status text not null check (status in ('ACTIVE', 'INACTIVE')),
  cpf_sha256 text check (cpf_sha256 is null or cpf_sha256 ~ '^[0-9a-f]{64}$'),
  cpf_hint text check (cpf_hint is null or cpf_hint ~ '^[0-9]{2}$'),
  postpaid_life_id uuid references private.eva_finance_postpaid_lives(id) on delete restrict,
  activated_at timestamptz,
  inactivated_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (link_id, external_life_id),
  check ((role = 'HOLDER') = (holder_external_life_id is null)),
  check ((cpf_sha256 is null) = (cpf_hint is null)),
  check (postpaid_life_id is null or cpf_sha256 is not null),
  check (status = 'INACTIVE' or role = 'DEPENDENT' or cpf_sha256 is not null)
);
create unique index if not exists sg_lives_roster_uq
  on private.sg_lives (postpaid_life_id) where postpaid_life_id is not null and status = 'ACTIVE';

-- Append-only operation log, without CPF.
create table if not exists private.sg_lives_events (
  id uuid primary key default gen_random_uuid(),
  link_id uuid not null references private.sg_lives_links(id) on delete restrict,
  sg_life_id uuid references private.sg_lives(id) on delete restrict,
  external_life_id text not null,
  request_id text,
  action text not null check (action in ('ACTIVATE', 'INACTIVATE')),
  result text not null check (char_length(result) between 2 and 60),
  created_at timestamptz not null default now()
);
create index if not exists sg_lives_events_link_time_idx on private.sg_lives_events (link_id, created_at desc);

alter table private.sg_lives_links enable row level security;
alter table private.sg_lives_link_events enable row level security;
alter table private.sg_lives_nonces enable row level security;
alter table private.sg_lives enable row level security;
alter table private.sg_lives_events enable row level security;
revoke all on private.sg_lives_links, private.sg_lives_link_events, private.sg_lives_nonces,
  private.sg_lives, private.sg_lives_events from public, anon, authenticated, service_role;
drop policy if exists sg_lives_links_no_direct_access on private.sg_lives_links;
create policy sg_lives_links_no_direct_access on private.sg_lives_links for all using (false) with check (false);
drop policy if exists sg_lives_link_events_no_direct_access on private.sg_lives_link_events;
create policy sg_lives_link_events_no_direct_access on private.sg_lives_link_events for all using (false) with check (false);
drop policy if exists sg_lives_nonces_no_direct_access on private.sg_lives_nonces;
create policy sg_lives_nonces_no_direct_access on private.sg_lives_nonces for all using (false) with check (false);
drop policy if exists sg_lives_no_direct_access on private.sg_lives;
create policy sg_lives_no_direct_access on private.sg_lives for all using (false) with check (false);
drop policy if exists sg_lives_events_no_direct_access on private.sg_lives_events;
create policy sg_lives_events_no_direct_access on private.sg_lives_events for all using (false) with check (false);

-- Nothing here is ever deleted; the operation log never changes.
create or replace function private.sg_lives_events_append_only()
returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception 'sg_lives_record_immutable' using errcode = '42501';
end;
$$;
revoke all on function private.sg_lives_events_append_only() from public, anon, authenticated, service_role;
drop trigger if exists sg_lives_events_append_only on private.sg_lives_events;
create trigger sg_lives_events_append_only before update or delete on private.sg_lives_events
  for each row execute function private.sg_lives_events_append_only();
drop trigger if exists sg_lives_no_delete on private.sg_lives;
create trigger sg_lives_no_delete before delete on private.sg_lives
  for each row execute function private.sg_lives_events_append_only();
drop trigger if exists sg_lives_link_events_append_only on private.sg_lives_link_events;
create trigger sg_lives_link_events_append_only before update or delete on private.sg_lives_link_events
  for each row execute function private.sg_lives_events_append_only();

-- Replay guard for the signed endpoint.
create or replace function public.sg_consume_lives_nonce(p_nonce uuid, p_signed_at timestamptz)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  v_inserted uuid;
begin
  if p_nonce is null or p_signed_at is null then
    raise exception 'sg_lives_nonce_invalid' using errcode = '22023';
  end if;
  delete from private.sg_lives_nonces where expires_at < now();
  insert into private.sg_lives_nonces (nonce, signed_at) values (p_nonce, p_signed_at)
  on conflict (nonce) do nothing
  returning nonce into v_inserted;
  return v_inserted is not null;
end;
$$;

-- The linked partner, only while the link is enabled and its empresa active.
create or replace function private.sg_lives_link_for(p_tenant_slug text, p_organization_id uuid)
returns private.sg_lives_links language sql stable security definer set search_path = '' as $$
  select link.* from private.sg_lives_links as link
  join public.crm_empresas as empresa on empresa.id = link.empresa_id and empresa.active
  where link.tenant_slug = p_tenant_slug and link.organization_id = p_organization_id and link.enabled
  limit 1;
$$;
revoke all on function private.sg_lives_link_for(text, uuid) from public, anon, authenticated, service_role;

-- What the partner sees: capacity and its lives (masked CPF, portal link).
create or replace function private.sg_lives_view(p_link_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'contractId', c.id,
    'open', private.eva_finance_postpaid_lives_open(c.id),
    'livesCount', c.lives_count,
    'livesUsed',
      (select count(*) from private.eva_finance_postpaid_lives pl where pl.contract_id = c.id and pl.removed_at is null)
      + (select count(*) from private.sg_lives s where s.contract_id = c.id and s.status = 'ACTIVE' and s.cpf_sha256 is null),
    'lives', coalesce((
      select jsonb_agg(jsonb_build_object(
        'externalLifeId', s.external_life_id,
        'role', s.role,
        'holderExternalLifeId', s.holder_external_life_id,
        'status', s.status,
        'hasCpf', s.cpf_sha256 is not null,
        'cpfMasked', case when s.cpf_hint is null then null else '***.***.***-' || s.cpf_hint end,
        'clinicalAccess', case
          when s.status <> 'ACTIVE' then 'NONE'
          when s.postpaid_life_id is null then 'NO_CPF'
          when pl.claimed_user_id is null then 'WAITING_FIRST_SIGN_IN'
          else 'LINKED' end,
        'activatedAt', s.activated_at,
        'inactivatedAt', s.inactivated_at
      ) order by s.created_at, s.id)
      from private.sg_lives s
      left join private.eva_finance_postpaid_lives pl on pl.id = s.postpaid_life_id
      where s.link_id = l.id), '[]'::jsonb),
    'externalEffects', false)
  from private.sg_lives_links l
  join public.eva_finance_contracts c on c.id = l.contract_id
  where l.id = p_link_id;
$$;
revoke all on function private.sg_lives_view(uuid) from public, anon, authenticated, service_role;

-- Lists one CPF on the roster for the partner (the inner part of
-- eva_patient_postpaid_life_add, without the portal buyer). Returns the
-- roster row id, or raises a coded error.
create or replace function private.sg_lives_roster_add(p_link private.sg_lives_links, p_digits text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  c public.eva_finance_contracts;
  h text := encode(extensions.digest(p_digits, 'sha256'), 'hex');
  v_id uuid;
  used integer;
begin
  select * into c from public.eva_finance_contracts where id = p_link.contract_id;
  select pl.id into v_id from private.eva_finance_postpaid_lives pl
    where pl.contract_id = c.id and pl.cpf_sha256 = h and pl.removed_at is null;
  if v_id is not null then
    if exists (select 1 from private.sg_lives s where s.postpaid_life_id = v_id and s.status = 'ACTIVE') then
      raise exception 'cpf_in_use' using errcode = 'P0001';
    end if;
    return v_id; -- listed earlier in the portal: the partner adopts it.
  end if;
  used := (select count(*) from private.eva_finance_postpaid_lives pl where pl.contract_id = c.id and pl.removed_at is null)
    + (select count(*) from private.sg_lives s where s.contract_id = c.id and s.status = 'ACTIVE' and s.cpf_sha256 is null);
  if used >= c.lives_count then
    raise exception 'lives_full' using errcode = 'P0001';
  end if;
  insert into private.eva_finance_postpaid_lives (empresa_id, product_id, contract_id, cpf_sha256, cpf_hint, added_by_user_id)
  values (c.empresa_id,
    coalesce(c.commercial_snapshot #>> '{offer,sale_product_id}',
      (select o.sale_product_id::text from public.eva_finance_offers o where o.id = c.offer_id))::uuid,
    c.id, h, right(p_digits, 2), p_link.approved_by)
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function private.sg_lives_roster_add(private.sg_lives_links, text) from public, anon, authenticated, service_role;

-- Removes a roster life exactly like eva_patient_postpaid_life_remove.
create or replace function private.sg_lives_roster_remove(p_link private.sg_lives_links, p_life_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  l private.eva_finance_postpaid_lives;
begin
  select * into l from private.eva_finance_postpaid_lives
    where id = p_life_id and contract_id = p_link.contract_id for update;
  if l.id is null or l.removed_at is not null then return; end if;
  update private.eva_finance_postpaid_lives set removed_at = now(), removed_by_user_id = p_link.approved_by where id = l.id;
  update public.eva_clinic_entitlements set status = 'EXPIRED', valid_until = greatest(valid_from, now()), updated_at = now()
    where empresa_id = l.empresa_id and source_ref = 'postpaid-life:' || l.id::text and status = 'ACTIVE';
end;
$$;
revoke all on function private.sg_lives_roster_remove(private.sg_lives_links, uuid) from public, anon, authenticated, service_role;

-- One operation. Returns {externalLifeId, result, status}; refusals raise a
-- coded P0001 that the batch turns into a per-life error.
create or replace function private.sg_lives_apply_one(p_link private.sg_lives_links, p_op jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_ext text := p_op ->> 'external_life_id';
  v_action text := p_op ->> 'action';
  v_role text := coalesce(p_op ->> 'role', 'HOLDER');
  v_holder text := nullif(p_op ->> 'holder_external_life_id', '');
  v_digits text := nullif(regexp_replace(coalesce(p_op ->> 'cpf', ''), '[^0-9]', '', 'g'), '');
  v_hash text;
  s private.sg_lives;
  v_roster uuid;
  v_result text;
begin
  if v_ext is null or v_ext !~ '^[A-Za-z0-9:._-]{1,100}$' or v_action not in ('ACTIVATE', 'INACTIVATE') then
    raise exception 'invalid_operation' using errcode = 'P0001';
  end if;
  select * into s from private.sg_lives where link_id = p_link.id and external_life_id = v_ext for update;

  if v_action = 'INACTIVATE' then
    if s.id is null then raise exception 'life_not_found' using errcode = 'P0001'; end if;
    if s.status = 'INACTIVE' then
      v_result := 'UNCHANGED';
    else
      if s.role = 'HOLDER' and exists (select 1 from private.sg_lives d where d.link_id = p_link.id
          and d.holder_external_life_id = s.external_life_id and d.status = 'ACTIVE') then
        raise exception 'holder_has_active_dependents' using errcode = 'P0001';
      end if;
      if s.postpaid_life_id is not null then perform private.sg_lives_roster_remove(p_link, s.postpaid_life_id); end if;
      update private.sg_lives set status = 'INACTIVE', postpaid_life_id = null, inactivated_at = now(), updated_at = now()
        where id = s.id returning * into s;
      v_result := 'INACTIVATED';
    end if;
    return jsonb_build_object('externalLifeId', v_ext, 'result', v_result, 'status', s.status, 'sgLifeId', s.id);
  end if;

  -- ACTIVATE
  if v_role not in ('HOLDER', 'DEPENDENT') or (v_role = 'HOLDER') <> (v_holder is null)
     or v_holder = v_ext then
    raise exception 'invalid_operation' using errcode = 'P0001';
  end if;
  if v_digits is not null and not coalesce(private.eva_clinic_valid_cpf(v_digits), false) then
    raise exception 'cpf_invalid' using errcode = 'P0001';
  end if;
  if v_digits is null and v_role = 'HOLDER' then
    raise exception 'cpf_required_for_holder' using errcode = 'P0001';
  end if;
  if v_role = 'DEPENDENT' and not exists (select 1 from private.sg_lives h where h.link_id = p_link.id
      and h.external_life_id = v_holder and h.role = 'HOLDER' and h.status = 'ACTIVE') then
    raise exception 'holder_not_active' using errcode = 'P0001';
  end if;
  v_hash := case when v_digits is null then null else encode(extensions.digest(v_digits, 'sha256'), 'hex') end;

  if s.id is not null and s.status = 'ACTIVE' then
    if s.role is distinct from v_role or s.holder_external_life_id is distinct from v_holder then
      raise exception 'life_role_conflict' using errcode = 'P0001';
    end if;
    if s.cpf_sha256 is not distinct from v_hash or (v_hash is null and s.cpf_sha256 is not null) then
      -- Same life again (a later message without the CPF keeps the CPF on file).
      return jsonb_build_object('externalLifeId', v_ext, 'result', 'UNCHANGED', 'status', s.status, 'sgLifeId', s.id);
    end if;
    if s.cpf_sha256 is not null then
      raise exception 'life_cpf_conflict' using errcode = 'P0001';
    end if;
    -- A dependent without CPF now has one: it becomes a roster life. Its
    -- no-CPF slot is released first so the capacity is not counted twice (a
    -- refusal below rolls this back with the rest of the operation).
    update private.sg_lives set cpf_sha256 = v_hash, cpf_hint = right(v_digits, 2), updated_at = now()
      where id = s.id;
    v_roster := private.sg_lives_roster_add(p_link, v_digits);
    update private.sg_lives set postpaid_life_id = v_roster, updated_at = now() where id = s.id returning * into s;
    return jsonb_build_object('externalLifeId', v_ext, 'result', 'CPF_ADDED', 'status', s.status, 'sgLifeId', s.id);
  end if;

  if v_hash is not null then
    v_roster := private.sg_lives_roster_add(p_link, v_digits);
  elsif ((select count(*) from private.eva_finance_postpaid_lives pl where pl.contract_id = p_link.contract_id and pl.removed_at is null)
      + (select count(*) from private.sg_lives x where x.contract_id = p_link.contract_id and x.status = 'ACTIVE' and x.cpf_sha256 is null))
      >= (select c.lives_count from public.eva_finance_contracts c where c.id = p_link.contract_id) then
    raise exception 'lives_full' using errcode = 'P0001';
  end if;

  if s.id is null then
    insert into private.sg_lives (link_id, contract_id, external_life_id, role, holder_external_life_id, status,
      cpf_sha256, cpf_hint, postpaid_life_id, activated_at)
    values (p_link.id, p_link.contract_id, v_ext, v_role, v_holder, 'ACTIVE',
      v_hash, case when v_digits is null then null else right(v_digits, 2) end, v_roster, now())
    returning * into s;
  else
    update private.sg_lives set role = v_role, holder_external_life_id = v_holder, status = 'ACTIVE',
      contract_id = p_link.contract_id, cpf_sha256 = v_hash,
      cpf_hint = case when v_digits is null then null else right(v_digits, 2) end,
      postpaid_life_id = v_roster, activated_at = now(), inactivated_at = null, updated_at = now()
      where id = s.id returning * into s;
  end if;
  return jsonb_build_object('externalLifeId', v_ext,
    'result', case when v_hash is null then 'ACTIVATED_NO_CPF' else 'ACTIVATED' end,
    'status', s.status, 'sgLifeId', s.id);
end;
$$;
revoke all on function private.sg_lives_apply_one(private.sg_lives_links, jsonb) from public, anon, authenticated, service_role;

-- Applies 1 to 100 operations in order, one contract lock. Each life gets its
-- own result: a refused life does not undo the others. Returns null when the
-- partner is not linked.
create or replace function public.sg_apply_telemedicine_lives(
  p_tenant_slug text,
  p_organization_id uuid,
  p_request_id text,
  p_operations jsonb
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_link private.sg_lives_links;
  v_op jsonb;
  v_one jsonb;
  v_code text;
  v_results jsonb := '[]'::jsonb;
  v_ext text;
  v_sg uuid;
begin
  if p_operations is null or jsonb_typeof(p_operations) <> 'array'
     or jsonb_array_length(p_operations) not between 1 and 100
     or (p_request_id is not null and p_request_id !~ '^[A-Za-z0-9:._-]{8,200}$') then
    raise exception 'sg_lives_payload_invalid' using errcode = '22023';
  end if;
  v_link := private.sg_lives_link_for(p_tenant_slug, p_organization_id);
  if v_link.id is null then return null; end if;
  perform 1 from private.sg_lives_links where id = v_link.id for update;
  perform 1 from public.eva_finance_contracts where id = v_link.contract_id for update;
  if not private.eva_finance_postpaid_lives_open(v_link.contract_id) then
    return jsonb_build_object('linked', true, 'open', false, 'code', 'lives_closed', 'externalEffects', false);
  end if;

  for v_op in select value from jsonb_array_elements(p_operations) loop
    v_ext := left(coalesce(v_op ->> 'external_life_id', ''), 100);
    begin
      v_one := private.sg_lives_apply_one(v_link, v_op);
      v_code := null;
    exception
      when sqlstate 'P0001' then
        v_code := sqlerrm;
      when unique_violation then
        v_code := 'cpf_in_use';
    end;
    if v_code is not null then
      v_one := jsonb_build_object('externalLifeId', v_ext, 'result', 'REFUSED', 'code', v_code);
    end if;
    v_sg := nullif(v_one ->> 'sgLifeId', '')::uuid;
    if v_ext ~ '^[A-Za-z0-9:._-]{1,100}$' and v_op ->> 'action' in ('ACTIVATE', 'INACTIVATE') then
      insert into private.sg_lives_events (link_id, sg_life_id, external_life_id, request_id, action, result)
      values (v_link.id, v_sg, v_ext, p_request_id, v_op ->> 'action', coalesce(v_code, v_one ->> 'result'));
    end if;
    v_results := v_results || jsonb_build_array(v_one - 'sgLifeId');
  end loop;

  return jsonb_build_object('linked', true, 'open', true, 'results', v_results,
      'summary', private.sg_lives_view(v_link.id) - 'lives', 'externalEffects', false);
end;
$$;

-- Read-only status for the partner's reconciliation.
create or replace function public.sg_telemedicine_lives_status(p_tenant_slug text, p_organization_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_link private.sg_lives_links := private.sg_lives_link_for(p_tenant_slug, p_organization_id);
begin
  if v_link.id is null then return null; end if;
  return jsonb_build_object('linked', true) || private.sg_lives_view(v_link.id);
end;
$$;

revoke all on function public.sg_consume_lives_nonce(uuid, timestamptz) from public, anon, authenticated;
revoke all on function public.sg_apply_telemedicine_lives(text, uuid, text, jsonb) from public, anon, authenticated;
revoke all on function public.sg_telemedicine_lives_status(text, uuid) from public, anon, authenticated;
grant execute on function public.sg_consume_lives_nonce(uuid, timestamptz) to service_role;
grant execute on function public.sg_apply_telemedicine_lives(text, uuid, text, jsonb) to service_role;
grant execute on function public.sg_telemedicine_lives_status(text, uuid) to service_role;

-- Audited owner-only link: one partner, one accepted post-paid contract.
create or replace function public.admin_set_sg_lives_link(
  p_tenant_slug text,
  p_organization_id uuid,
  p_contract_id uuid,
  p_enabled boolean,
  p_reason text
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_slug text := lower(btrim(coalesce(p_tenant_slug, '')));
  v_reason text := btrim(coalesce(p_reason, ''));
  c public.eva_finance_contracts;
  v_link private.sg_lives_links;
  v_previous uuid;
  v_was boolean;
  v_action text;
begin
  if v_actor is null or not private.eva_is_c_level_owner(v_actor) then
    raise exception 'sg_lives_admin_required' using errcode = '42501';
  end if;
  if v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' or p_organization_id is null or p_contract_id is null or p_enabled is null then
    raise exception 'sg_lives_mapping_invalid' using errcode = '22023';
  end if;
  if char_length(v_reason) not between 8 and 500 then
    raise exception 'sg_lives_mapping_reason_required' using errcode = '22023';
  end if;
  select * into c from public.eva_finance_contracts where id = p_contract_id;
  if c.id is null or c.billing_mode is distinct from 'POSTPAID' then
    raise exception 'sg_lives_contract_not_postpaid' using errcode = '23503';
  end if;
  if p_enabled and not exists (select 1 from public.crm_empresas where id = c.empresa_id and active) then
    raise exception 'sg_lives_eva_empresa_inactive' using errcode = '23503';
  end if;

  select * into v_link from private.sg_lives_links where tenant_slug = v_slug and organization_id = p_organization_id for update;
  if v_link.id is null then
    insert into private.sg_lives_links (tenant_slug, organization_id, empresa_id, contract_id, enabled, approved_by)
    values (v_slug, p_organization_id, c.empresa_id, c.id, p_enabled, v_actor)
    returning * into v_link;
    v_action := 'CREATED';
  else
    if v_link.contract_id is distinct from c.id and exists (
        select 1 from private.sg_lives s where s.link_id = v_link.id and s.status = 'ACTIVE') then
      -- Moving active lives to another contract is a separate, explicit step.
      raise exception 'sg_lives_link_has_active_lives' using errcode = '55000';
    end if;
    v_previous := v_link.contract_id;
    v_was := v_link.enabled;
    update private.sg_lives_links set empresa_id = c.empresa_id, contract_id = c.id, enabled = p_enabled,
      approved_by = v_actor, updated_at = now()
      where id = v_link.id returning * into v_link;
    v_action := case when v_was is distinct from p_enabled then
      case when p_enabled then 'ENABLED' else 'DISABLED' end else 'UPDATED' end;
  end if;
  insert into private.sg_lives_link_events (link_id, actor_user_id, action, reason, previous_contract_id, next_contract_id, enabled)
  values (v_link.id, v_actor, v_action, v_reason, v_previous, v_link.contract_id, v_link.enabled);
  return v_link.id;
end;
$$;
revoke all on function public.admin_set_sg_lives_link(text, uuid, uuid, boolean, text) from public, anon, authenticated;
grant execute on function public.admin_set_sg_lives_link(text, uuid, uuid, boolean, text) to authenticated;

notify pgrst, 'reload schema';
commit;
